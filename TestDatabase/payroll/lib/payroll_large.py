#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Large-scale live authenticated workload verification (opt-in, not CI).

Exercises the seven-node live Payroll Allocation by Region document and the
equivalent standalone nested-SELECT and named-WITH MADQL programs against the
large lab scale (500,000 SQL Server postings, 300,024 MySQL employees,
PostgreSQL A assignments, PostgreSQL B cost centers).  Every exported posting
is stream-verified against the independent deterministic generator; per-node
results are verified by row count and an order-insensitive multiset digest;
identities, timings, bytes, peak RSS, and reviewed exports are recorded.

Large runs are explicit opt-in operations and keep all large generated data
under the ignored lab state directory; only sanitized summaries and small
metadata are written to the evidence directory.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import os
import platform
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_live as live  # noqa: E402
import payroll_oracle as oracle  # noqa: E402
import payroll_recipe as recipe  # noqa: E402
import payroll_samples as samples  # noqa: E402
import payroll_harness as harness_mod  # noqa: E402
import payroll_madql as madql  # noqa: E402
import bindings_template as bindings_template  # noqa: E402

EXPECTED_GRAND_CENTS = 149_998_513_733
EXPECTED_REGION_TOTALS = {
    1: {"postings": 100001, "cents": 29_999_737_194},
    2: {"postings": 100000, "cents": 29_998_845_111},
    3: {"postings": 100000, "cents": 30_000_343_135},
    4: {"postings": 100000, "cents": 29_999_041_152},
    5: {"postings": 99999, "cents": 30_000_547_141},
}
PRODUCT_DEFAULTS = {
    "maxRows": 1_000_000,
    "maxBytes": 128 * 1024 * 1024,
    "maxTempBytes": 512 * 1024 * 1024,
    "timeoutSeconds": 60.0,
}
NODE_EXPECT = {
    "Payroll postings": ("PayrollPostings", oracle.POSTING_COLS),
    "Employee directory": ("EmployeeDirectory", oracle.EMPLOYEE_COLS),
    "Assignments": ("EmployeeAssignment", oracle.ASSIGNMENT_COLS),
    "Cost centers": ("CostCenter", oracle.CENTER_COLS),
    "Staff assignments": ("StaffAssignments", oracle.STAFF_COLS),
    "Regional staff directory": ("RegionalStaffDirectory", oracle.RSD_COLS),
}
EXPECTED_NODE_ROWS = {
    "PayrollPostings": 500_000,
    "EmployeeDirectory": 300_024,
    "EmployeeAssignment": 300_024,
    "CostCenter": 40,
    "StaffAssignments": 300_024,
    "RegionalStaffDirectory": 300_024,
    "PayrollAllocation": 500_000,
}


class LargeError(RuntimeError):
    pass


class VerificationFailure(LargeError):
    pass


def _cli_env() -> dict:
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(live.repo_root() / "CLI" / "Resources" / "Messages.json"))
    return env


def _time_command(command: list[str], env: dict | None = None, timeout: float = 900.0) -> dict:
    time_binary = "/usr/bin/time"
    if os.path.exists(time_binary) and platform.system() == "Darwin":
        wrapper = [time_binary, "-l"] + command
    elif os.path.exists(time_binary) and platform.system() == "Linux":
        wrapper = [time_binary, "-v"] + command
    else:
        wrapper = command
    started = time.monotonic()
    timed_out = False
    try:
        proc = subprocess.run(wrapper, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, env=env, timeout=timeout)
        returncode = proc.returncode
        stdout, stderr = proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as exc:
        timed_out = True
        returncode = None
        stdout = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        stderr = exc.stderr.decode() if isinstance(exc.stderr, bytes) else (exc.stderr or "")
    wall = time.monotonic() - started
    real = None
    rss = None
    for line in stderr.splitlines():
        match = re.search(r"([\d.]+)\s+real\b", line)
        if match:
            real = float(match.group(1))
        match = re.search(r"(\d+)\s+maximum resident set size", line)
        if match:
            rss = int(match.group(1))
        match = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", line)
        if match:
            rss = int(match.group(1)) * 1024
    return {
        "command": [live.sanitize(part) for part in command],
        "exitCode": returncode,
        "timedOut": timed_out,
        "wallSeconds": round(wall, 3),
        "timeRealSeconds": real,
        "peakRssBytes": rss,
        "stdout": live.sanitize(stdout or ""),
        "stderr": live.sanitize(stderr or ""),
        "timeStderr": live.sanitize(stderr or ""),
    }


def _normalize_name(name: str) -> str:
    return re.sub(r"[^a-z0-9]", "", name.lower())


def _canonical_scale2(value: str) -> str:
    match = re.fullmatch(r"(-?(?:0|[1-9]\d*))(?:\.(\d+))?", value)
    if not match:
        raise VerificationFailure(f"not a strict decimal: {value!r}")
    fraction = match.group(2) or ""
    if len(fraction) > 2:
        raise VerificationFailure(f"more than 2 decimal digits: {value!r}")
    return f"{match.group(1)}.{fraction.ljust(2, '0')}"


def _parse_int(value: str) -> int:
    if not re.fullmatch(r"-?(?:0|[1-9]\d*)", value):
        raise VerificationFailure(f"not a strict integer: {value!r}")
    return int(value)


COLUMN_ALIASES = {
    "FullName": ["FullName", "employee_name", "full_name", "EmployeeName"],
    "PayPeriod": ["PayPeriod", "pay_period", "period_code", "PeriodCode"],
    "GrossCents": ["GrossCents", "gross_cents"],
    "GrossAmount": ["GrossAmount", "gross_amount"],
    "CostCenterId": ["CostCenterId", "cost_center_id"],
    "CenterName": ["CenterName", "center_name"],
    "RegionId": ["RegionId", "region_id"],
    "RegionName": ["RegionName", "region_name"],
    "PostingId": ["PostingId", "posting_id"],
    "EmployeeId": ["EmployeeId", "employee_id"],
    "HireDate": ["HireDate", "hire_date"],
}


def _header_index(header: list[str], columns: list[str]) -> list[int]:
    result = []
    normalized_header = [_normalize_name(h) for h in header]
    bare_header = [_normalize_name(h.split(".")[-1]) for h in header]
    for expected in columns:
        targets = {_normalize_name(name) for name in COLUMN_ALIASES.get(expected, [expected])}
        matches = sorted({i for i, (full, bare) in enumerate(zip(normalized_header, bare_header))
                          if full in targets or bare in targets})
        if len(matches) != 1:
            raise VerificationFailure(
                f"cannot map expected column {expected!r} uniquely to header {header!r}")
        result.append(matches[0])
    return result


class MultisetAccumulator:
    def __init__(self, columns: list[str], domain: str):
        self.columns = columns
        self.domain = domain
        seed = hashlib.sha256()
        seed.update(domain.encode("utf-8") + b"\n")
        seed.update(recipe.canonical_json(columns).encode("utf-8") + b"\n")
        self._seed = seed.digest()
        self._total = 0
        self.count = 0

    def add(self, row):
        digest = hashlib.sha256(
            recipe.canonical_json(list(row)).encode("utf-8") + b"\n").digest()
        self._total = (self._total + int.from_bytes(digest, "big")) % (1 << 256)
        self.count += 1

    def hexdigest(self) -> str:
        h = hashlib.sha256()
        h.update(self._seed)
        h.update(self._total.to_bytes(32, "big"))
        h.update(str(self.count).encode("ascii"))
        return h.hexdigest()


class LargeRunner:
    def __init__(self, state: Path, cli: Path, harness: Path, run_dir: Path,
                 docker: str = "docker"):
        self.state = state.resolve()
        self.cli = cli.resolve()
        self.harness = harness.resolve()
        self.run_dir = run_dir
        self.docker = docker
        self.credentials = live.load_credentials(self.state)
        self.targets = live.build_targets(self.credentials, self.credentials.get("scale"))
        self.expected = json.loads((self.state / "expected-large.json").read_text(encoding="utf-8"))
        self.manifest = json.loads((self.state / "manifest-large.json").read_text(encoding="utf-8"))
        self.seed_record = json.loads((self.state / "seed-large.json").read_text(encoding="utf-8"))
        self.employees: list[recipe.Employee] | None = None
        self.buckets: dict[int, list[int]] | None = None
        self.results: dict = {"checks": [], "cases": {}, "evidence": {}}
        self.events_dir = self.run_dir / "events"
        self.events_dir.mkdir(parents=True, exist_ok=True, mode=0o700)

    # ------------------------------------------------------------- helpers ---

    def check(self, name: str, ok: bool, detail: str = "", case: str | None = None) -> None:
        clean = live.sanitize(str(detail))
        self.results["checks"].append({"name": name, "ok": bool(ok), "detail": clean})
        if case is not None:
            status = self.results["cases"].setdefault(case, {"status": "PASS", "failures": []})
            if not ok:
                status["status"] = "FAIL"
                status["failures"].append({"check": name, "detail": clean})
        if not ok:
            raise VerificationFailure(f"{name}: {clean}")

    def load_generators(self) -> None:
        if self.employees is not None:
            return
        started = time.monotonic()
        self.employees = recipe.full_employees(self.state, docker_bin=self.docker)
        postings = recipe.scale_parameters("large")["postings"]
        buckets: dict[int, list[int]] = {center: [] for center in range(1, recipe.CENTER_COUNT + 1)}
        employee_count = len(self.employees)
        for posting_id in range(1, postings + 1):
            position = (posting_id - 1) % employee_count
            buckets[recipe.center_for_position(position)].append(posting_id)
        self.buckets = buckets
        self.results["evidence"]["generatorLoadSeconds"] = round(time.monotonic() - started, 3)
        self.results["evidence"]["employees"] = employee_count
        self.results["evidence"]["postings"] = postings

    def _iter_expected_allocation_rows(self, order: str = "canonical"):
        assert self.employees is not None and self.buckets is not None
        employees = self.employees
        employee_count = len(employees)
        postings = recipe.scale_parameters("large")["postings"]
        if order == "posting":
            centers = {center_id: (name, region_id, region_name)
                       for center_id, name, region_id, region_name in recipe.center_rows("base")}
            for posting_id in range(1, postings + 1):
                position = (posting_id - 1) % employee_count
                employee = employees[position]
                center_id = recipe.center_for_position(position)
                center_name, region_id, region_name = centers[center_id]
                period = recipe.format_period((posting_id - 1) // employee_count)
                cents = recipe.gross_cents_for_posting(posting_id)
                yield (
                    posting_id,
                    employee.employee_id,
                    period,
                    cents,
                    recipe.cents_to_amount_text(cents),
                    employee.full_name,
                    employee.hire_date,
                    center_id,
                    center_name,
                    region_id,
                    region_name,
                )
            return
        if order != "canonical":
            raise LargeError(f"unknown allocation order {order!r}")
        for region_id in range(1, recipe.REGION_COUNT + 1):
            for center_id in range(1, recipe.CENTER_COUNT + 1):
                if recipe.region_for_center(center_id) != region_id:
                    continue
                center_name = recipe.center_name(center_id)
                region_name = recipe.region_name(region_id)
                for posting_id in self.buckets[center_id]:
                    position = (posting_id - 1) % employee_count
                    employee = employees[position]
                    period = recipe.format_period((posting_id - 1) // employee_count)
                    cents = recipe.gross_cents_for_posting(posting_id)
                    yield (
                        posting_id,
                        employee.employee_id,
                        period,
                        cents,
                        recipe.cents_to_amount_text(cents),
                        employee.full_name,
                        employee.hire_date,
                        center_id,
                        center_name,
                        region_id,
                        region_name,
                    )

    def expected_allocation_stats(self) -> dict:
        self.load_generators()
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        domain = f"payroll:{recipe.RECIPE_ID}:large:flagship-base.PayrollAllocation"
        digest = hashlib.sha256()
        digest.update(domain.encode("utf-8") + b"\n")
        digest.update(recipe.canonical_json(oracle.ALLOCATION_COLS).encode("utf-8") + b"\n")
        count = 0
        grand = 0
        regions: dict[int, dict[str, int]] = {
            region: {"postings": 0, "cents": 0} for region in range(1, 6)
        }
        seen = bytearray(recipe.scale_parameters("large")["postings"] + 1)
        for row in self._iter_expected_allocation_rows():
            digest.update(recipe.canonical_json(list(row)).encode("utf-8") + b"\n")
            count += 1
            seen[row[0]] += 1
            grand += row[3]
            bucket = regions[row[9]]
            bucket["postings"] += 1
            bucket["cents"] += row[3]
        stats = {
            "rowCount": count,
            "digest": digest.hexdigest(),
            "grandTotalCents": grand,
            "regionTotals": regions,
            "uniquePostingIds": sum(1 for value in seen if value == 1),
            "duplicatePostings": sum(1 for value in seen if value > 1),
        }
        self.check("oracle.expectedRows", count == 500_000 and count == entry["rows"],
                   f"rows {count} expected {entry['rows']}")
        self.check("oracle.expectedDigest", stats["digest"] == entry["digest"],
                   f"generated {stats['digest']} expected-large {entry['digest']}")
        self.check("oracle.grandTotal", grand == EXPECTED_GRAND_CENTS,
                   f"observed {grand} expected {EXPECTED_GRAND_CENTS}")
        expected_regions = {key: {"postings": value["postings"], "cents": value["cents"]}
                            for key, value in EXPECTED_REGION_TOTALS.items()}
        self.check("oracle.regionTotals", regions == expected_regions,
                   f"observed {regions} expected {expected_regions}")
        for key, value in expected_regions.items():
            entry_regions = {item["regionId"]: {"postings": item["postings"],
                                                "grossCents": item["grossCents"]}
                             for item in self.expected["flagship"]["summary"]["regionTotals"]}
            self.check(f"oracle.region.{key}",
                       entry_regions.get(key) == {"postings": value["postings"],
                                                  "grossCents": value["cents"]},
                       f"expected-large {entry_regions.get(key)}")
        return stats

    def preflight(self) -> dict:
        self.check("scale.large",
                   self.credentials.get("scale") == "large", str(self.credentials.get("scale")))
        health = self.seed_record
        self.check("seed.employees", health.get("employees") == 300_024, str(health.get("employees")))
        self.check("seed.postings", health.get("postings") == 500_000, str(health.get("postings")))
        self.check("seed.assignments", health.get("assignments") == 300_024,
                   str(health.get("assignments")))
        self.check("seed.centers", health.get("centers") == 40, str(health.get("centers")))
        manifest = self.manifest
        self.check("manifest.employeeDigest",
                   manifest.get("employeeKeyDigest") == recipe.FULL_EMPLOYEE_KEY_DIGEST,
                   str(manifest.get("employeeKeyDigest")))
        self.check("manifest.scale", manifest.get("scale") == "large" and
                   manifest.get("postings") == 500_000 and manifest.get("employees") == 300_024,
                   json.dumps({k: manifest.get(k) for k in ("scale", "postings", "employees")}))
        disk = shutil.disk_usage(str(self.state))
        pre = {
            "host": {
                "platform": platform.platform(),
                "machine": platform.machine(),
                "python": platform.python_version(),
                "cpuCount": os.cpu_count(),
            },
            "diskFreeBytes": disk.free,
            "diskTotalBytes": disk.total,
            "productDefaults": PRODUCT_DEFAULTS,
            "expectedRows": {
                **EXPECTED_NODE_ROWS,
                "leafRowsReceived": 500_000 + 300_024 + 300_024 + 40,
            },
            "budgetChecks": {
                "500kRowsBelowMaxRows": 500_000 <= PRODUCT_DEFAULTS["maxRows"],
                "300kEmployeesBelowMaxRows": 300_024 <= PRODUCT_DEFAULTS["maxRows"],
                "diskHeadroomGt1GB": disk.free > 1024 ** 3,
            },
            "fixtureManifest": {
                "recipe": manifest.get("recipe"),
                "recipeVersion": manifest.get("recipeVersion"),
                "employeeKeyDigest": manifest.get("employeeKeyDigest"),
                "datasetCommit": manifest.get("datasetCommit"),
                "files": {name: {"rows": info.get("rows"), "sha256": info.get("sha256")}
                          for name, info in (manifest.get("files") or {}).items()},
            },
            "servers": self._server_versions(),
        }
        self.check("budget.maxRows", pre["budgetChecks"]["500kRowsBelowMaxRows"]
                   and pre["budgetChecks"]["300kEmployeesBelowMaxRows"], json.dumps(PRODUCT_DEFAULTS))
        self.check("budget.disk", pre["budgetChecks"]["diskHeadroomGt1GB"],
                   f"free {disk.free}")
        self.results["evidence"]["preflight"] = pre
        return pre

    def _server_versions(self) -> dict:
        versions = {}
        try:
            creds = self.credentials
            clients = live.LiveClients(live.Docker(), creds)
            versions["mysql"] = live.sanitize(clients.mysql("SELECT VERSION()", check=False)
                                              .stdout.decode().strip())
            versions["postgresA"] = live.sanitize(clients.psql("SHOW server_version", "postgres", check=False)
                                                  .stdout.decode().strip())
            versions["postgresB"] = live.sanitize(clients.psql_b("SHOW server_version", "postgres", check=False)
                                                  .stdout.decode().strip())
            versions["sqlserver"] = live.sanitize(clients.sqlcmd("SELECT @@VERSION", database="master", check=False)
                                                  .stdout.decode().strip().splitlines()[0:1])
        except Exception as error:  # noqa: BLE001
            versions["error"] = live.sanitize(str(error))
        return versions

    # -------------------------------------------------------- live document ---

    def _live_document_plan(self, doc: Path, variant: str = "base") -> tuple[dict, list[dict]]:
        inspected = subprocess.run(
            [str(self.cli), "inspect", str(doc), "--json"],
            capture_output=True, text=True, env=_cli_env(), timeout=60)
        if inspected.returncode != 0:
            raise LargeError(f"inspect failed: {live.sanitize(inspected.stderr or inspected.stdout)[:300]}")
        payload = json.loads(inspected.stdout)
        queries = payload["document"]["queries"]
        leaves = [query for query in queries if not query.get("isComposing")]
        mapping = samples.LIVE_VARIANTS[variant]
        credentials = {}
        expected = []
        for query in leaves:
            name = query.get("name") or ""
            source_key = samples.LEAF_SOURCE_KEYS.get(name)
            if source_key is None:
                raise LargeError(f"unexpected leaf source {name!r}")
            target = self.targets[mapping[source_key]]
            password = target["password"]
            if password:
                live.SECRETS.add(password)
            query_id = int(query["id"])
            credentials[str(query_id)] = {"username": target["username"], "password": password}
            expected.append({
                "id": query_id, "name": name, "driver": target["driver"],
                "username": target["username"], "database": target["database"],
                "port": int(target["port"]), "role": target["role"],
            })
        return credentials, expected

    def _verify_identities(self, label: str, events: list[dict], alias: str,
                           expected_leaves: list[dict], max_identities: int) -> list[dict]:
        observed = [event for event in events if event.get("event") == "identity"
                    and event.get("alias") == alias]
        self.check(f"{label}.identityCount", len(observed) <= max_identities,
                   f"observed {len(observed)} max {max_identities}")
        identities = []
        for leaf in expected_leaves:
            matches = [event for event in observed if int(event.get("nodeId", -1)) == leaf["id"]]
            self.check(f"{label}.identity.{leaf['name']}", len(matches) == 1,
                       f"observations {len(matches)} for node {leaf['id']}")
            event = matches[0]
            principal = event.get("principal") or ""
            self.check(f"{label}.principal.{leaf['name']}",
                       bool(principal) and (principal == leaf["username"] or
                                            principal.startswith(leaf["username"] + "@")),
                       f"observed {principal!r} expected {leaf['username']!r} "
                       f"error={event.get('identityError')}")
            self.check(f"{label}.database.{leaf['name']}",
                       event.get("database") == leaf["database"],
                       f"observed {event.get('database')!r} expected {leaf['database']!r}")
            self.check(f"{label}.session.{leaf['name']}",
                       bool(event.get("session")), f"observed {event.get('session')!r}")
            connection = event.get("connectionString") or ""
            driver_prefix = {"sqlserver": "TDS", "mysql": "MySQL", "postgres": "PostgreSQL",
                             "sqlite3": "Sqlite 3"}.get(leaf["driver"], leaf["driver"])
            port_match = re.findall(r"(\d+)\]", connection)
            port = int(port_match[-1]) if port_match else 0
            observed_driver = connection.split(")")[0].lstrip("(")
            self.check(f"{label}.endpoint.{leaf['name']}",
                       port == leaf["port"] and observed_driver == driver_prefix,
                       f"observed {observed_driver}:{port} expected {driver_prefix}:{leaf['port']}")
            identities.append({
                "nodeId": leaf["id"], "nodeName": leaf["name"], "driver": leaf["driver"],
                "principal": principal, "database": event.get("database"),
                "session": event.get("session"), "port": leaf["port"],
                "endpoint": connection,
            })
        self.check(f"{label}.distinctSessions",
                   len({item["session"] for item in identities}) == len(identities),
                   str([item["session"] for item in identities]))
        return identities

    def _verify_telemetry(self, label: str, op: dict, expected_leaves: int,
                          expected_rows: int) -> dict:
        telemetry = op.get("publishedTelemetry") or {}
        root_telemetry = (op.get("publicationAfter") or {}).get("rootTelemetry") or {}
        self.check(f"{label}.telemetryPresent", bool(telemetry), "no published telemetry")
        generation = (op.get("publicationAfter") or {}).get("generation")
        self.check(f"{label}.telemetryGeneration",
                   telemetry.get("generation") == generation
                   and root_telemetry.get("generation") == generation,
                   f"telemetry {telemetry.get('generation')} root {root_telemetry.get('generation')} "
                   f"gen {generation}")
        self.check(f"{label}.telemetryFullRefresh", telemetry.get("fullRefresh") is True,
                   str(telemetry.get("fullRefresh")))
        self.check(f"{label}.telemetryLiveDatabases",
                   telemetry.get("liveDatabasesQueried") == expected_leaves
                   and telemetry.get("networkDatabasesQueried") == expected_leaves
                   and telemetry.get("sqliteFilesQueried") == 0,
                   f"live={telemetry.get('liveDatabasesQueried')} "
                   f"network={telemetry.get('networkDatabasesQueried')} "
                   f"sqlite={telemetry.get('sqliteFilesQueried')}")
        self.check(f"{label}.telemetryRowsReceived",
                   telemetry.get("rowsReceived") == expected_rows,
                   f"observed {telemetry.get('rowsReceived')} expected {expected_rows}")
        self.check(f"{label}.telemetryTiming",
                   telemetry.get("timingAvailable") is True
                   and telemetry.get("sourceExecutionSeconds", -1) >= 0
                   and telemetry.get("localCompositionSeconds", -1) >= 0
                   and telemetry.get("totalRefreshSeconds", -1) > 0,
                   json.dumps({k: telemetry.get(k) for k in
                               ("sourceExecutionSeconds", "localCompositionSeconds",
                                "totalRefreshSeconds")}))
        databases = telemetry.get("databases") or []
        self.check(f"{label}.telemetryDatabaseCount", len(databases) == expected_leaves,
                   str(databases))
        self.check(f"{label}.telemetryDatabaseIdentity",
                   all(entry.get("driver") and entry.get("port") and entry.get("database")
                       for entry in databases),
                   str(databases))
        self.check(f"{label}.telemetryNoSecrets",
                   "password" not in json.dumps(telemetry).lower(),
                   "telemetry contains password field")
        return telemetry

    def _query_id_names(self, doc: Path) -> dict[int, str]:
        inspected = subprocess.run(
            [str(self.cli), "inspect", str(doc), "--json"],
            capture_output=True, text=True, env=_cli_env(), timeout=60)
        if inspected.returncode != 0:
            raise LargeError("inspect failed for query map")
        payload = json.loads(inspected.stdout)
        return {int(query["id"]): (query.get("name") or "") for query in payload["document"]["queries"]}

    def _verify_node_row_counts(self, label: str, op: dict, doc: Path) -> None:
        query_names = self._query_id_names(doc)
        after = op.get("publicationAfter") or {}
        self.check(f"{label}.rootRows", after.get("rootRows") == 500_000,
                   str(after.get("rootRows")))
        self.check(f"{label}.nodeCount", after.get("nodeResultCount") == 6,
                   str(after.get("nodeResultCount")))
        observed: dict[str, int] = {}
        generation = after.get("generation")
        for entry in after.get("nodeGenerations") or []:
            name = query_names.get(int(entry["id"]), "")
            observed[name] = entry.get("rows")
            self.check(f"{label}.nodeTelemetry.{name}",
                       entry.get("telemetryGeneration") == generation,
                       f"{entry} root {generation}")
        for name, (expected_key, _columns) in NODE_EXPECT.items():
            self.check(f"{label}.nodeRows.{name}",
                       observed.get(name) == EXPECTED_NODE_ROWS[expected_key],
                       f"observed {observed.get(name)} expected {EXPECTED_NODE_ROWS[expected_key]}")
        self.results["evidence"].setdefault("nodeRows", {})[label] = observed

    def _parse_harness_result(self, paths: dict, stdout: str, stderr: str) -> tuple[dict, list]:
        if not paths["output_path"].exists() or not paths["events_path"].exists():
            raise LargeError(f"harness produced no output: {live.sanitize(stderr)[:400]}")
        output_text = paths["output_path"].read_text(encoding="utf-8")
        events_text = paths["events_path"].read_text(encoding="utf-8")
        for secret in live.SECRETS:
            if secret and len(secret) >= 3 and secret in output_text + events_text + stdout + stderr:
                raise LargeError("secret leaked into large-run harness output")
        output = harness_mod._normalize(json.loads(output_text))
        events = [harness_mod._normalize(json.loads(line))
                  for line in events_text.splitlines() if line.strip()]
        return output, events

    def _write_scenario(self, name: str, documents: dict, operations: list[dict],
                        identity: bool = True, watchdog: int = 600,
                        triggers: list[dict] | None = None,
                        queue_concurrency: int | None = None) -> dict:
        directory = self.events_dir / name
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        events_path = directory / "events.jsonl"
        output_path = directory / "output.json"
        scenario_path = directory / "scenario.json"
        scenario = {
            "runId": f"large-{name}-{os.getpid()}",
            "eventsPath": str(events_path),
            "outputPath": str(output_path),
            "watchdogSeconds": watchdog,
            "identity": identity,
            "documents": documents,
            "operations": operations,
        }
        if triggers:
            scenario["triggers"] = triggers
        if queue_concurrency is not None:
            scenario["queueConcurrency"] = queue_concurrency
        harness_mod._private_write(scenario_path, scenario)
        return {"dir": directory, "scenario_path": scenario_path,
                "events_path": events_path, "output_path": output_path, "name": name}

    # --------------------------------------------------------- CSV verifier ---

    def verify_allocation_csv(self, path: Path, label: str, wrong_control: bool = True,
                              evidence_key: str | None = None,
                              order: str = "canonical") -> dict:
        self.load_generators()
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        domain = f"payroll:{recipe.RECIPE_ID}:large:flagship-base.PayrollAllocation"
        if not path.exists() or path.stat().st_size == 0:
            raise VerificationFailure(f"{label}: export missing or empty: {path}")
        file_bytes = path.stat().st_size
        file_sha = hashlib.sha256(path.read_bytes()).hexdigest()
        observed = self._verify_allocation_csv_file(path, label, entry, domain, order=order)
        stats = {
            "path": str(path),
            "bytes": file_bytes,
            "sha256": file_sha,
            "rowCount": observed["rowCount"],
            "digest": observed["digest"],
            "grandTotalCents": observed["grandTotalCents"],
            "regionTotals": observed["regionTotals"],
            "uniquePostingIds": observed["uniquePostingIds"],
            "duplicatePostings": observed["duplicatePostings"],
            "firstRow": observed["firstRow"],
            "lastRow": observed["lastRow"],
            "exactDecimalCount": observed["exactDecimalCount"],
            "trimmedDecimalCount": observed["trimmedDecimalCount"],
            "trailingZeroSample": observed["trailingZeroSample"],
            "exactDecimal1158Sample": observed["exactDecimal1158Sample"],
            "order": order,
            "wrongRowControl": None,
        }
        if wrong_control:
            stats["wrongRowControl"] = self._run_wrong_row_controls(
                path, label, entry, domain, order=order)
        if evidence_key:
            self.results["evidence"].setdefault("exports", {})[evidence_key] = stats
        return stats

    def _verify_allocation_csv_file(self, path: Path, label: str, entry: dict, domain: str,
                                    order: str = "canonical") -> dict:
        assert self.employees is not None and self.buckets is not None
        digest = hashlib.sha256()
        digest.update(domain.encode("utf-8") + b"\n")
        digest.update(recipe.canonical_json(oracle.ALLOCATION_COLS).encode("utf-8") + b"\n")
        expected_digest = hashlib.sha256()
        expected_digest.update(domain.encode("utf-8") + b"\n")
        expected_digest.update(recipe.canonical_json(oracle.ALLOCATION_COLS).encode("utf-8") + b"\n")
        count = 0
        grand = 0
        regions = {region: {"postings": 0, "cents": 0} for region in range(1, 6)}
        seen = bytearray(500_001)
        duplicates = 0
        first_row = None
        last_row = None
        exact_decimal_count = 0
        trimmed_decimal_count = 0
        trailing_zero_sample = None
        exact_1158_sample = None
        with open(path, "r", encoding="utf-8", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration as error:
                raise VerificationFailure(f"{label}: CSV has no header") from error
            indexes = _header_index(header, oracle.ALLOCATION_COLS)
            expected_iter = self._iter_expected_allocation_rows(order)
            for row_number, raw_row in enumerate(reader, start=1):
                try:
                    expected_row = next(expected_iter)
                except StopIteration as error:
                    raise VerificationFailure(
                        f"{label}: CSV has extra row at line {row_number + 1}") from error
                if len(raw_row) != len(header):
                    raise VerificationFailure(
                        f"{label}: row {row_number} has {len(raw_row)} fields, expected {len(header)}")
                values = []
                for column, index, expected_value in zip(oracle.ALLOCATION_COLS, indexes, expected_row):
                    text = raw_row[index]
                    if column in ("PostingId", "EmployeeId", "GrossCents", "CostCenterId", "RegionId"):
                        value = _parse_int(text)
                        if value != expected_value:
                            raise VerificationFailure(
                                f"{label}: row {row_number} column {column} observed {value!r} "
                                f"expected {expected_value!r}")
                    elif column == "GrossAmount":
                        # Accept the exact canonical plain-decimal text (which may
                        # omit a trailing fraction zero, e.g. 1791.9 for 1791.90)
                        # but reject exponent notation, leading zeros, binary noise
                        # or any more than two fractional digits.  Compare exact
                        # cents after scaling to the two-digit oracle field scale.
                        match = re.fullmatch(r"(-?(?:0|[1-9]\d*))(?:\.(\d+))?", text)
                        if not match:
                            raise VerificationFailure(
                                f"{label}: row {row_number} column {column} is not a plain "
                                f"decimal: {text!r}")
                        if len(match.group(2) or "") > 2:
                            raise VerificationFailure(
                                f"{label}: row {row_number} column {column} has more than 2 "
                                f"decimal digits: {text!r}")
                        value = _canonical_scale2(text)
                        expected_amount = _canonical_scale2(expected_value)
                        if value != expected_amount:
                            raise VerificationFailure(
                                f"{label}: row {row_number} column {column} observed {value!r} "
                                f"expected {expected_amount!r} (raw {text!r})")
                        exact_decimal_count += 1
                        if text != expected_value:
                            trimmed_decimal_count += 1
                        if trailing_zero_sample is None and expected_value.endswith("0"):
                            trailing_zero_sample = {
                                "row": row_number, "PostingId": values[0],
                                "GrossCents": values[3], "rawExport": text,
                                "expectedScale2": expected_value,
                                "exactCents": values[3],
                            }
                        if exact_1158_sample is None and values[3] == 115838:
                            exact_1158_sample = {
                                "row": row_number, "PostingId": values[0],
                                "GrossCents": values[3], "rawExport": text,
                                "expectedScale2": expected_value,
                            }
                    else:
                        value = text
                        if value != expected_value:
                            raise VerificationFailure(
                                f"{label}: row {row_number} column {column} observed {value!r} "
                                f"expected {expected_value!r}")
                    values.append(value)
                if row_number <= 5 or row_number >= 499_996:
                    row_list = [values[0], values[1], values[2], values[3], values[4],
                                values[5], values[6], values[7], values[8], values[9], values[10]]
                    if row_number == 1:
                        first_row = row_list
                    if row_number == 500_000:
                        last_row = row_list
                posting_id = values[0]
                if posting_id < 1 or posting_id > 500_000:
                    raise VerificationFailure(f"{label}: posting id {posting_id} out of range at row {row_number}")
                if seen[posting_id]:
                    duplicates += 1
                else:
                    seen[posting_id] = 1
                if values[3] != expected_row[3]:
                    raise VerificationFailure(f"{label}: cents mismatch at row {row_number}")
                count += 1
                grand += values[3]
                bucket = regions[values[9]]
                bucket["postings"] += 1
                bucket["cents"] += values[3]
                digest.update(recipe.canonical_json(values).encode("utf-8") + b"\n")
                expected_digest.update(recipe.canonical_json(list(expected_row)).encode("utf-8") + b"\n")
            try:
                next(expected_iter)
                raise VerificationFailure(f"{label}: CSV is missing expected rows")
            except StopIteration:
                pass
        try:
            self.check(f"{label}.rowCount", count == entry["rows"] == 500_000,
                       f"observed {count} expected {entry['rows']}")
            if order == "canonical":
                self.check(f"{label}.contentDigest", digest.hexdigest() == entry["digest"],
                           f"observed {digest.hexdigest()} expected {entry['digest']}")
            else:
                self.check(f"{label}.expectedOrderDigest",
                           digest.hexdigest() == expected_digest.hexdigest(),
                           f"observed {digest.hexdigest()} expected {expected_digest.hexdigest()}")
            self.check(f"{label}.uniquePostingIds", sum(1 for v in seen if v == 1) == 500_000
                       and duplicates == 0,
                       f"unique {sum(1 for v in seen if v == 1)} duplicates {duplicates}")
            self.check(f"{label}.grandTotalCents", grand == EXPECTED_GRAND_CENTS,
                       f"observed {grand} expected {EXPECTED_GRAND_CENTS}")
            expected_regions = {key: {"postings": value["postings"], "cents": value["cents"]}
                                for key, value in EXPECTED_REGION_TOTALS.items()}
            self.check(f"{label}.regionTotals", regions == expected_regions,
                       f"observed {regions} expected {expected_regions}")
            self.check(f"{label}.exactDecimalValue",
                       exact_decimal_count == 500_000 and trailing_zero_sample is not None
                       and exact_1158_sample is not None
                       and exact_1158_sample["rawExport"] == "1158.38",
                       f"exact {exact_decimal_count} trimmed {trimmed_decimal_count} "
                       f"trailingZeroSample {trailing_zero_sample} c1158 {exact_1158_sample}")
        except VerificationFailure as error:
            raise VerificationFailure(f"{label}: {error}") from error
        return {
            "rowCount": count, "digest": digest.hexdigest(), "grandTotalCents": grand,
            "regionTotals": regions, "uniquePostingIds": sum(1 for v in seen if v == 1),
            "duplicatePostings": duplicates, "firstRow": first_row, "lastRow": last_row,
            "exactDecimalCount": exact_decimal_count,
            "trimmedDecimalCount": trimmed_decimal_count,
            "trailingZeroSample": trailing_zero_sample,
            "exactDecimal1158Sample": exact_1158_sample,
        }

    def _run_wrong_row_controls(self, source: Path, label: str, entry: dict, domain: str,
                                order: str = "canonical") -> dict:
        controls = {}
        # Value control: change one exported posting's cents by +1.
        target_row = 250_000
        mutated = self.run_dir / f"{label.replace('.', '-')}-wrong-cents.csv"
        try:
            header_out = None
            with open(source, "r", encoding="utf-8", newline="") as src, \
                    open(mutated, "w", encoding="utf-8", newline="") as dst:
                reader = csv.reader(src)
                writer = csv.writer(dst, lineterminator="\n")
                header = next(reader)
                indexes = _header_index(header, oracle.ALLOCATION_COLS)
                cents_index = indexes[oracle.ALLOCATION_COLS.index("GrossCents")]
                writer.writerow(header)
                header_out = header
                for row_number, row in enumerate(reader, start=1):
                    if row_number == target_row:
                        row = list(row)
                        row[cents_index] = str(_parse_int(row[cents_index]) + 1)
                    writer.writerow(row)
            detected = False
            detail = ""
            try:
                self._verify_allocation_csv_file(mutated, f"{label}.control", entry, domain, order=order)
            except VerificationFailure as error:
                detected = f"row {target_row}" in str(error) or "row" in str(error)
                detail = live.sanitize(str(error))[:250]
            controls["wrongCentsRow"] = {"targetRow": target_row, "detected": detected,
                                         "detail": detail}
            self.check(f"{label}.wrongRowControl", detected,
                       f"mutated row {target_row} was not detected: {detail}")
        finally:
            mutated.unlink(missing_ok=True)

        # Order control: swap two adjacent exported rows.
        swapped = self.run_dir / f"{label.replace('.', '-')}-wrong-order.csv"
        try:
            with open(source, "r", encoding="utf-8", newline="") as src, \
                    open(swapped, "w", encoding="utf-8", newline="") as dst:
                reader = csv.reader(src)
                writer = csv.writer(dst, lineterminator="\n")
                header = next(reader)
                writer.writerow(header)
                previous = None
                swap_ids = {10_000, 10_001}
                for row_number, row in enumerate(reader, start=1):
                    if row_number in swap_ids:
                        if previous is not None:
                            writer.writerows([row, previous])
                            previous = None
                        else:
                            previous = row
                    else:
                        if previous is not None:
                            writer.writerow(previous)
                            previous = None
                        writer.writerow(row)
                if previous is not None:
                    writer.writerow(previous)
            detected = False
            detail = ""
            try:
                self._verify_allocation_csv_file(swapped, f"{label}.order-control", entry, domain, order=order)
            except VerificationFailure as error:
                detected = "row" in str(error)
                detail = live.sanitize(str(error))[:250]
            controls["wrongOrderRows"] = {"swappedRows": [10_000, 10_001],
                                          "detected": detected, "detail": detail}
            self.check(f"{label}.wrongOrderControl", detected,
                       f"swapped rows were not detected: {detail}")
        finally:
            swapped.unlink(missing_ok=True)
        return controls

    # ------------------------------------------------------- node streams ---

    def _expected_node_rows(self, key: str):
        assert self.employees is not None
        employees = self.employees
        if key == "PayrollPostings":
            yield from recipe.posting_rows("large", employees, "base")
            return
        if key == "EmployeeDirectory":
            for employee in employees:
                yield (employee.employee_id, employee.first_name, employee.last_name,
                       employee.full_name, employee.gender, employee.hire_date)
            return
        if key == "EmployeeAssignment":
            yield from recipe.assignment_rows("large", employees, "base")
            return
        if key == "CostCenter":
            yield from recipe.center_rows("base")
            return
        centers = {center_id: (name, region_id, region_name)
                   for center_id, name, region_id, region_name in recipe.center_rows("base")}
        if key == "StaffAssignments":
            for position, employee in enumerate(employees):
                center_id = recipe.center_for_position(position)
                yield (employee.employee_id, employee.first_name, employee.last_name,
                       employee.full_name, employee.gender, employee.hire_date, center_id)
            return
        if key == "RegionalStaffDirectory":
            for position, employee in enumerate(employees):
                center_id = recipe.center_for_position(position)
                center_name, region_id, region_name = centers[center_id]
                yield (employee.employee_id, employee.full_name, employee.hire_date,
                       center_id, center_name, region_id, region_name)
            return
        raise LargeError(f"unknown node key {key}")

    def verify_node_stream(self, path: Path, query_name: str, columns: list[str],
                           expected_key: str, label: str) -> dict:
        self.load_generators()
        entry = self.expected["flagship"]["nodes"][expected_key]
        domain = f"payroll:{recipe.RECIPE_ID}:large:node-multiset:{expected_key}"
        file_bytes = path.stat().st_size
        observed = MultisetAccumulator(columns, domain)
        with open(path, "r", encoding="utf-8") as handle:
            header_line = handle.readline()
            if not header_line:
                raise VerificationFailure(f"{label}: empty node stream")
            header = json.loads(header_line)
            header_columns = [item["name"] for item in header.get("columns", [])]
            header_types = [item["type"] for item in header.get("columns", [])]
            self.check(f"{label}.headerColumns", header_columns == columns,
                       f"observed {header_columns} expected {columns}")
            for line_number, line in enumerate(handle, start=2):
                if not line.strip():
                    continue
                values = json.loads(line)
                if len(values) != len(columns):
                    raise VerificationFailure(
                        f"{label}: line {line_number} has {len(values)} values, expected {len(columns)}")
                converted = []
                for value, column_type in zip(values, header_types):
                    if value is None:
                        converted.append(None)
                    elif column_type in ("Integer", "Long", "LongLong", "Int", "Short",
                                         "Int24", "Enum"):
                        if isinstance(value, str) and re.fullmatch(r"-?(?:0|[1-9]\d*)", value):
                            converted.append(int(value))
                        elif isinstance(value, int) and not isinstance(value, bool):
                            converted.append(value)
                        else:
                            raise VerificationFailure(f"{label}: line {line_number} non-integer {value!r}")
                    elif column_type in ("Number", "Numeric", "Decimal"):
                        if not isinstance(value, str) or not re.fullmatch(
                                r"-?(?:0|[1-9]\d*)(?:\.\d{1,2})?", value):
                            raise VerificationFailure(
                                f"{label}: line {line_number} not an exact plain decimal {value!r}")
                        converted.append(_canonical_scale2(value))
                    elif column_type in ("Boolean", "Bit"):
                        if not isinstance(value, bool):
                            raise VerificationFailure(f"{label}: line {line_number} non-boolean {value!r}")
                        converted.append(bool(value))
                    else:
                        if not isinstance(value, str):
                            raise VerificationFailure(f"{label}: line {line_number} non-string {value!r}")
                        converted.append(value)
                observed.add(converted)
        expected_acc = MultisetAccumulator(columns, domain)
        expected_count = 0
        for row in self._expected_node_rows(expected_key):
            expected_acc.add(row)
            expected_count += 1
        self.check(f"{label}.rowCount",
                   observed.count == expected_count == entry["rows"],
                   f"observed {observed.count} expected {expected_count} oracle {entry['rows']}")
        self.check(f"{label}.multisetDigest",
                   observed.hexdigest() == expected_acc.hexdigest(),
                   f"observed {observed.hexdigest()} expected {expected_acc.hexdigest()}")
        return {"path": str(path), "bytes": file_bytes, "rows": observed.count,
                "multisetDigest": observed.hexdigest(),
                "generatorDigest": expected_acc.hexdigest(),
                "oracleOrderDigest": entry["digest"], "columns": columns}

    # ------------------------------------------------------- document runs ---

    def run_document_large(self) -> dict:
        live_doc_source = self.state / "samples" / "live" / samples.FAMILY_FILES["flagship"]
        if not live_doc_source.exists():
            raise LargeError(f"live flagship definition missing: {live_doc_source}")
        doc = self.run_dir / "document-main" / "Payroll Allocation by Region.mad"
        doc.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        shutil.copyfile(live_doc_source, doc)
        credentials, leaves = self._live_document_plan(doc, "base")
        csv_path = self.run_dir / "document-main-export.csv"
        scenario = self._write_scenario(
            "document-main",
            {"doc": {"path": str(doc),
                     "cacheDirectory": str(self.run_dir / "document-main-cache"),
                     "transportMode": "prefer"}},
            [{
                "alias": "document",
                "documentAlias": "doc",
                "credentialsByQueryIdentifier": credentials,
                "stats": False,
                "exports": [{"format": "csv", "path": str(csv_path)}],
            }],
            identity=True, watchdog=600)
        timed = _time_command([str(self.harness), str(scenario["scenario_path"])],
                              env=_cli_env(), timeout=660)
        output, events = self._parse_harness_result(scenario, timed["stdout"], timed["stderr"])
        op = output["operations"]["document"]
        self.check("document.harnessExit", timed["exitCode"] == 0 and not timed["timedOut"],
                   f"exit {timed['exitCode']} timedOut {timed['timedOut']} "
                   f"{live.sanitize(timed['stderr'])[:300]}")
        self.check("document.refreshSuccess", op.get("success") is True,
                   json.dumps(op.get("errors")))
        identities = self._verify_identities("document", events, "document", leaves, 4)
        self._verify_node_row_counts("document", op, doc)
        telemetry = self._verify_telemetry("document", op, 4,
                                           500_000 + 300_024 + 300_024 + 40)
        exports = op.get("exports") or []
        self.check("document.exportSucceeded",
                   len(exports) == 1 and exports[0].get("success") is True
                   and Path(exports[0]["path"]).exists(),
                   json.dumps(exports))
        csv_stats = self.verify_allocation_csv(csv_path, "document.export", wrong_control=True,
                                               evidence_key="document", order="posting")
        self.check("document.exportBytes",
                   csv_stats["bytes"] == Path(csv_path).stat().st_size,
                   f"{csv_stats['bytes']}")
        self.results["evidence"]["document"] = {
            "status": "PASS",
            "timings": {
                "wallSeconds": timed["wallSeconds"],
                "timeRealSeconds": timed["timeRealSeconds"],
                "peakRssBytes": timed["peakRssBytes"],
                "telemetrySourceExecutionSeconds": telemetry.get("sourceExecutionSeconds"),
                "telemetryLocalCompositionSeconds": telemetry.get("localCompositionSeconds"),
                "telemetryTotalRefreshSeconds": telemetry.get("totalRefreshSeconds"),
            },
            "identities": [{"nodeId": i["nodeId"], "nodeName": i["nodeName"],
                            "driver": i["driver"], "principal": i["principal"],
                            "database": i["database"], "session": i["session"],
                            "port": i["port"]} for i in identities],
            "generation": (op.get("publicationAfter") or {}).get("generation"),
            "rootRows": (op.get("publicationAfter") or {}).get("rootRows"),
            "nodeResultCount": (op.get("publicationAfter") or {}).get("nodeResultCount"),
            "telemetry": {k: telemetry.get(k) for k in
                          ("fullRefresh", "liveDatabasesQueried", "networkDatabasesQueried",
                           "sqliteFilesQueried", "rowsReceived", "timingAvailable",
                           "sourceExecutionSeconds", "localCompositionSeconds",
                           "totalRefreshSeconds")},
            "export": csv_stats,
        }
        self.results["cases"]["documentLiveLarge"] = {"status": "PASS", "failures": []}
        self._run_document_node_streams(live_doc_source)
        return self.results["evidence"]["document"]

    def _run_document_node_streams(self, live_doc_source: Path) -> None:
        doc = self.run_dir / "document-nodes" / "Payroll Allocation by Region.mad"
        doc.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        shutil.copyfile(live_doc_source, doc)
        credentials, leaves = self._live_document_plan(doc, "base")
        stream_requests = []
        paths: dict[str, Path] = {}
        for query_name, (expected_key, columns) in NODE_EXPECT.items():
            path = self.run_dir / "node-streams" / f"{expected_key}.ndjson"
            path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            stream_requests.append({"query": query_name, "columns": columns, "path": str(path)})
            paths[query_name] = path
        scenario = self._write_scenario(
            "document-nodes",
            {"doc": {"path": str(doc),
                     "cacheDirectory": str(self.run_dir / "document-nodes-cache"),
                     "transportMode": "prefer"}},
            [{
                "alias": "document",
                "documentAlias": "doc",
                "credentialsByQueryIdentifier": credentials,
                "stats": False,
                "streamNodeRows": stream_requests,
            }],
            identity=True, watchdog=600)
        timed = _time_command([str(self.harness), str(scenario["scenario_path"])],
                              env=_cli_env(), timeout=660)
        output, events = self._parse_harness_result(scenario, timed["stdout"], timed["stderr"])
        op = output["operations"]["document"]
        self.check("documentNodes.harnessExit", timed["exitCode"] == 0 and not timed["timedOut"],
                   f"exit {timed['exitCode']} timedOut {timed['timedOut']} "
                   f"{live.sanitize(timed['stderr'])[:300]}")
        self.check("documentNodes.refreshSuccess", op.get("success") is True,
                   json.dumps(op.get("errors")))
        identities = self._verify_identities("documentNodes", events, "document", leaves, 4)
        self._verify_node_row_counts("documentNodes", op, doc)
        telemetry = self._verify_telemetry("documentNodes", op, 4,
                                           500_000 + 300_024 + 300_024 + 40)
        streamed = op.get("streamNodeRows") or {}
        node_evidence = {}
        for query_name, (expected_key, columns) in NODE_EXPECT.items():
            record = streamed.get(query_name) or {}
            self.check(f"documentNodes.stream.{expected_key}.ok",
                       record.get("success") is True and paths[query_name].exists(),
                       json.dumps(record))
            stats = self.verify_node_stream(paths[query_name], query_name, columns,
                                            expected_key, f"documentNodes.{expected_key}")
            stats["generation"] = record.get("generation")
            stats["expectedNodeRows"] = EXPECTED_NODE_ROWS[expected_key]
            node_evidence[expected_key] = stats
            paths[query_name].unlink(missing_ok=True)
        self.results["evidence"]["documentNodeStreams"] = {
            "status": "PASS",
            "wallSeconds": timed["wallSeconds"],
            "timeRealSeconds": timed["timeRealSeconds"],
            "peakRssBytes": timed["peakRssBytes"],
            "telemetry": {k: telemetry.get(k) for k in
                          ("sourceExecutionSeconds", "localCompositionSeconds",
                           "totalRefreshSeconds", "rowsReceived")},
            "identitiesCount": len(identities),
            "nodes": node_evidence,
        }
        self.results["cases"]["documentLiveLargeNodeStreams"] = {"status": "PASS", "failures": []}

    # ---------------------------------------------------------- MADQL runs ---

    def _verify_madql_identities(self, label: str, events: list[dict], alias: str,
                                 expected_targets: list[tuple[str, dict]]) -> dict:
        observed = [event for event in events if event.get("event") == "identity"
                    and event.get("alias") == alias]
        live_events = [event for event in observed
                       if (event.get("driver") or "") in ("MySQL", "PostgreSQL", "SQLServer")]
        internal = [event for event in observed if event not in live_events]
        self.check(f"{label}.liveFetchCount", len(live_events) == len(expected_targets),
                   f"observed {len(live_events)} expected {len(expected_targets)}")
        matched = []
        principals = []
        sessions = []
        for event in live_events:
            connection = event.get("connectionString") or ""
            ports = re.findall(r"(\d+)\]", connection)
            port = int(ports[-1]) if ports else 0
            principal = (event.get("principal") or "").split("@")[0]
            database = event.get("database")
            candidate = None
            for source, target in expected_targets:
                if (port == int(target["port"]) and database == target["database"]
                        and principal == target["username"]):
                    candidate = source
                    break
            self.check(f"{label}.identityMatch.{len(matched)}", candidate is not None,
                       f"unexpected identity driver={event.get('driver')} principal={principal} "
                       f"database={database} port={port}")
            matched.append({"source": candidate, "principal": event.get("principal"),
                            "database": database, "session": event.get("session"),
                            "driver": event.get("driver"), "port": port,
                            "connectionString": connection})
            principals.append(principal)
            sessions.append(event.get("session"))
        self.check(f"{label}.sourceCoverage",
                   {item["source"] for item in matched} == {source for source, _ in expected_targets},
                   str([item["source"] for item in matched]))
        session_keys = {(item["driver"], item["port"], item["database"],
                         item["session"]) for item in matched}
        self.check(f"{label}.distinctSessions",
                   len(session_keys) == len(matched),
                   str([(item["database"], item["session"]) for item in matched]))
        return {"liveIdentities": matched,
                "internalSqliteExecutes": len(internal)}

    def run_madql_program(self, program_name: str, context) -> dict:
        program = Path(__file__).resolve().parent.parent / "madql" / program_name
        if not program.exists():
            raise LargeError(f"MADQL program missing: {program}")
        out_csv = self.run_dir / "madql" / f"{program.stem}.csv"
        out_csv.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        expected_targets = [(source, context.targets[source])
                            for source in ("payroll", "employees", "assignments", "centers")]
        def args_for(out_path: Path, extra: list[str] | None = None) -> list[str]:
            args = [
                "run", str(program),
                "--bindings", str(context.bindings_path),
                "--credential-map", str(context.map_path),
                "--credential-dir", str(context.secrets_dir),
                "--format", "csv", "--out", str(out_path),
            ]
            return args + (extra or [])
        attempt = self._run_madql_attempt(program_name, "default", args_for(out_csv), out_csv,
                                          expected_targets)
        if attempt["exitCode"] == 0 and out_csv.exists():
            csv_stats = self.verify_allocation_csv(out_csv, f"madql.{program.stem}",
                                                   wrong_control=True,
                                                   evidence_key=f"madql-{program.stem}")
            attempt["status"] = "PASS"
            attempt["export"] = csv_stats
            return attempt
        # Product-default limit refusal: record explicitly, then optionally run one
        # diagnostic attempt with operator-supplied higher budgets, clearly labelled.
        text = (attempt.get("stderr", "") + "\n" + attempt.get("stdout", "")).lower()
        limit_related = any(token in text for token in
                            ("e_limit", "budget_exceeded", "limit", "timeout", "temporary-storage",
                             "maximum rows", "maximum bytes", "cancelled"))
        attempt["status"] = "BLOCKED" if limit_related else "FAIL"
        explicit_flags = [
            "--timeout-ms", "600000",
            "--max-rows", "2000000",
            "--max-bytes", str(1024 * 1024 * 1024),
            "--max-temp-bytes", str(2 * 1024 * 1024 * 1024),
        ]
        explicit_out = self.run_dir / "madql" / f"{program.stem}-explicit.csv"
        diagnostic = self._run_madql_attempt(program_name, "explicit-budgets",
                                             args_for(explicit_out, explicit_flags),
                                             explicit_out,
                                             expected_targets)
        if diagnostic["exitCode"] == 0 and Path(diagnostic["csvPath"]).exists():
            csv_stats = self.verify_allocation_csv(
                Path(diagnostic["csvPath"]), f"madql.{program.stem}.explicit",
                wrong_control=True,
                evidence_key=f"madql-{program.stem}-explicit")
            diagnostic["status"] = "DIAGNOSTIC_EXPLICIT_BUDGET_PASS"
            diagnostic["export"] = csv_stats
        else:
            diagnostic["status"] = "BLOCKED" if limit_related else "FAIL"
        attempt["explicitBudgetDiagnostic"] = diagnostic
        return attempt

    def _run_madql_attempt(self, program_name: str, mode: str, args: list[str],
                           out_csv: Path, expected_targets) -> dict:
        out_csv.unlink(missing_ok=True)
        scenario = self._write_scenario(
            f"madql-{program_name.replace('.', '-')}-{mode}",
            {},
            [{
                "alias": "madql",
                "kind": "cli",
                "cliArguments": args,
                "cliEnvironment": {
                    "MAD_CLI_MESSAGES": str(live.repo_root() / "CLI" / "Resources" / "Messages.json")},
            }],
            identity=True, watchdog=660)
        timed = _time_command([str(self.harness), str(scenario["scenario_path"])],
                              env=_cli_env(), timeout=720)
        result = {
            "program": program_name,
            "mode": mode,
            "productDefault": mode == "default",
            "explicitFlags": args[len(args) - 8:] if mode != "default" else [],
            "command": [part.replace(str(self.state), "<state>") for part in args],
            "wallSeconds": timed["wallSeconds"],
            "timeRealSeconds": timed["timeRealSeconds"],
            "peakRssBytes": timed["peakRssBytes"],
            "harnessExitCode": timed["exitCode"],
            "harnessTimedOut": timed["timedOut"],
            "csvPath": str(out_csv),
            "csvBytes": out_csv.stat().st_size if out_csv.exists() else 0,
            "stdout": live.sanitize(timed["stdout"])[:1200],
            "stderr": live.sanitize(timed["stderr"])[:1200],
        }
        try:
            output, events = self._parse_harness_result(scenario, timed["stdout"], timed["stderr"])
            op = output["operations"]["madql"]
            result["execution"] = {
                "success": op.get("success"),
                "cliExitCode": op.get("cliExitCode"),
                "errors": op.get("errors"),
                "finished": op.get("finished"),
                "finishObserverCount": op.get("finishObserverCount"),
            }
            result["exitCode"] = op.get("cliExitCode")
            if result["exitCode"] == 0:
                result["identities"] = self._verify_madql_identities(
                    f"madql.{program_name}.{mode}", events, "madql", expected_targets)
            else:
                observed = [event for event in events if event.get("event") == "identity"
                            and event.get("alias") == "madql"]
                result["identitiesBeforeFailure"] = len(observed)
        except Exception as error:  # noqa: BLE001
            if timed["exitCode"] != 0:
                result["exitCode"] = timed["exitCode"]
            else:
                raise
            result.setdefault("parseError", live.sanitize(str(error)))
        if result.get("exitCode") != 0:
            # Extract the CLI error line for evidence.
            error_lines = [line for line in (result.get("stderr") or "").splitlines()
                           if line.strip()]
            result["errorSummary"] = error_lines[-4:]
        return result

    def run_madql_large(self) -> dict:
        self.check("madql.cliExecutable", self.cli.exists(), str(self.cli))
        context = madql.provision_live_context(
            self.state, self.cli, "base", self.run_dir / "madql-context")
        for target in context.targets.values():
            password = target.get("password")
            if password:
                live.SECRETS.add(password)
        programs = {}
        for program_name in ("flagship-nested.madql", "flagship-with.madql"):
            started = time.monotonic()
            program_result = self.run_madql_program(program_name, context)
            program_result["totalVerificationSeconds"] = round(time.monotonic() - started, 3)
            programs[program_name] = program_result
            if program_result["status"] == "PASS":
                self.results["cases"][f"madql.{program_name}"] = {"status": "PASS", "failures": []}
            elif program_result["status"] == "BLOCKED":
                self.results["cases"][f"madql.{program_name}"] = {
                    "status": "BLOCKED", "failures": ["product-default budget/limit refusal"]}
            else:
                self.results["cases"][f"madql.{program_name}"] = {
                    "status": "FAIL", "failures": program_result.get("errorSummary", [])}
        self.results["evidence"]["madql"] = programs
        return programs

    # ------------------------------------------------------- large overlap ---

    def run_live_overlap_large(self) -> dict:
        runner = harness_mod.HarnessRunner(self.state, "large", str(self.cli), self.harness)
        try:
            runner.checks = []
            large_doc = runner.copy_live_doc("large-overlap-large", "flagship", "base")
            large_creds, large_leaves = runner.live_query_plan(large_doc, "base")
            target_small = self.targets["alt_centers"]
            small_source = {
                "driver": target_small["driver"], "host": target_small["host"],
                "port": int(target_small["port"]), "database": target_small["database"],
                "username": target_small["username"], "password": target_small["password"],
            }
            small_doc = runner.build_single_document(
                "large-overlap-small", small_source, "CostCenter",
                ["CostCenterId", "CenterName", "RegionId", "RegionName"],
                "Small Centers.mad", title="Small cost centers")
            small_creds, small_leaves = runner.live_single_query_plan(small_doc, target_small)
            cases = {}
            for order in ("A", "B"):
                if order == "B":
                    large_doc_b = runner.copy_live_doc("large-overlap-large-b", "flagship", "base")
                    large_creds_b, large_leaves_b = runner.live_query_plan(large_doc_b, "base")
                    small_doc_b = runner.build_single_document(
                        "large-overlap-small-b", small_source, "CostCenter",
                        ["CostCenterId", "CenterName", "RegionId", "RegionName"],
                        "Small Centers.mad", title="Small cost centers")
                    small_creds_b, small_leaves_b = runner.live_single_query_plan(small_doc_b, target_small)
                    doc_large, creds_large, leaves_large = large_doc_b, large_creds_b, large_leaves_b
                    doc_small, creds_small, leaves_small = small_doc_b, small_creds_b, small_leaves_b
                else:
                    doc_large, creds_large, leaves_large = large_doc, large_creds, large_leaves
                    doc_small, creds_small, leaves_small = small_doc, small_creds, small_leaves
                small_rows = doc_small.parent / f"rows-{order}.json"
                if order == "A":
                    large_hold = [{"point": "publish-before-commit",
                                   "releaseOnEvent": {"event": "operation-end", "alias": "small"}}]
                    small_hold = [{"point": "execute",
                                   "releaseOnEvent": {"event": "execute-start", "alias": "large",
                                                      "nodeName": "Payroll postings"}}]
                else:
                    large_hold = []
                    small_hold = [
                        {"point": "execute",
                         "releaseOnEvent": {"event": "execute-start", "alias": "large",
                                            "nodeName": "Payroll postings"}},
                        {"point": "publish-before-commit",
                         "releaseOnEvent": {"event": "operation-end", "alias": "large"}},
                    ]
                operations = [
                    {"alias": "large", "documentAlias": "largeDoc",
                     "credentialsByQueryIdentifier": creds_large, "stats": False,
                     "holds": large_hold},
                    {"alias": "small", "documentAlias": "smallDoc",
                     "credentialsByQueryIdentifier": creds_small,
                     "rowsPath": str(small_rows), "holds": small_hold},
                ]
                result = runner.run_scenario(
                    f"large-overlap-{order}",
                    {
                        "largeDoc": {"path": str(doc_large),
                                     "cacheDirectory": str(doc_large.parent / f"cache-{order}"),
                                     "transportMode": "prefer"},
                        "smallDoc": {"path": str(doc_small),
                                     "cacheDirectory": str(doc_small.parent / f"cache-{order}"),
                                     "transportMode": "prefer"},
                    },
                    operations, identity=True, watchdog=600, queue_concurrency=2)
                ops = result["output"]["operations"]
                events = result["events"]
                large_op = ops["large"]
                small_op = ops["small"]
                self.check(f"overlap.{order}.largeSuccess", large_op.get("success") is True,
                           json.dumps(large_op.get("errors")), case="largeLiveOverlap")
                self.check(f"overlap.{order}.smallSuccess", small_op.get("success") is True,
                           json.dumps(small_op.get("errors")), case="largeLiveOverlap")
                self.check(f"overlap.{order}.largeRows",
                           (large_op.get("publicationAfter") or {}).get("rootRows") == 500_000
                           and (large_op.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                           str(large_op.get("publicationAfter")), case="largeLiveOverlap")
                observed_rows = sorted(entry.get("rows") for entry in
                                       (large_op.get("publicationAfter") or {}).get("nodeGenerations") or [])
                self.check(f"overlap.{order}.largeNodeRows",
                           observed_rows == [40, 300_024, 300_024, 300_024, 300_024, 500_000],
                           str(observed_rows), case="largeLiveOverlap")
                payload_small = json.loads(small_rows.read_text(encoding="utf-8"))
                runner.verify_flexible_rows(
                    f"overlap.{order}.smallRows", payload_small,
                    self.expected["flagship"]["nodes"]["CostCenter"],
                    f"payroll:{recipe.RECIPE_ID}:large:flagship-base.CostCenter",
                    oracle.CENTER_COLS, "center")
                identities_large = self._verify_identities(
                    f"overlap.{order}.large", events, "large", leaves_large, 4)
                identities_small_runner = runner.assert_identities(
                    f"overlap.{order}.small", events, "small", leaves_small, max_identities=1)
                self.check(f"overlap.{order}.distinctPrincipals",
                           identities_small_runner[0]["principal"].split("@")[0]
                           not in {item["principal"].split("@")[0] for item in identities_large},
                           f"small {identities_small_runner[0]['principal']} "
                           f"large {[item['principal'] for item in identities_large]}",
                           case="largeLiveOverlap")
                large_payroll_start = [e for e in events if e.get("event") == "execute-start"
                                       and e.get("alias") == "large"
                                       and e.get("nodeName") == "Payroll postings"]
                large_fetch_return = [e for e in events if e.get("event") == "leaf-fetch-return"
                                      and e.get("alias") == "large"
                                      and e.get("nodeName") == "Payroll postings"]
                small_start = [e for e in events if e.get("event") == "execute-start"
                               and e.get("alias") == "small"]
                small_fetch_return = [e for e in events if e.get("event") == "execute-fetch-return"
                                      and e.get("alias") == "small"]
                large_end = [e for e in events if e.get("event") == "operation-end"
                             and e.get("alias") == "large"]
                small_end = [e for e in events if e.get("event") == "operation-end"
                             and e.get("alias") == "small"]
                self.check(f"overlap.{order}.eventsPresent",
                           len(large_payroll_start) == 1 and len(large_fetch_return) == 1
                           and len(small_start) == 1 and len(small_fetch_return) == 1
                           and len(large_end) == 1 and len(small_end) == 1,
                           "overlap events missing", case="largeLiveOverlap")
                if order == "A":
                    self.check("overlap.A.smallFinishedDuringLargeFetch",
                               events.index(large_payroll_start[0]) < events.index(small_start[0])
                               < events.index(small_fetch_return[0])
                               < events.index(small_end[0]) < events.index(large_fetch_return[0])
                               and events.index(small_end[0]) < events.index(large_end[0]),
                               "small did not complete during the large fetch",
                               case="largeLiveOverlap")
                else:
                    self.check("overlap.B.largeFinishedFirstWithSmallDelayed",
                               events.index(large_payroll_start[0]) < events.index(small_start[0])
                               < events.index(small_fetch_return[0])
                               < events.index(large_fetch_return[0])
                               < events.index(large_end[0]) < events.index(small_end[0]),
                               "large did not finish first while small waited at commit",
                               case="largeLiveOverlap")
                self.check(f"overlap.{order}.distinctDocuments",
                           (large_op.get("publicationAfter") or {}).get("generation")
                           != (small_op.get("publicationAfter") or {}).get("generation"),
                           "documents shared a generation", case="largeLiveOverlap")
                cases[order] = {
                    "status": "PASS",
                    "timings": {
                        "largePayrollStart": large_payroll_start[0]["ts"],
                        "largeFetchReturn": large_fetch_return[0]["ts"],
                        "smallStart": small_start[0]["ts"],
                        "smallFetchReturn": small_fetch_return[0]["ts"],
                        "smallEnd": small_end[0]["ts"],
                        "largeEnd": large_end[0]["ts"],
                        "largeDurationSeconds": (large_op.get("publicationAfter") or {}).get(
                            "rootTelemetry", {}).get("totalRefreshSeconds"),
                    },
                    "largeGeneration": (large_op.get("publicationAfter") or {}).get("generation"),
                    "smallGeneration": (small_op.get("publicationAfter") or {}).get("generation"),
                    "largeIdentities": [{"nodeName": i["nodeName"], "principal": i["principal"],
                                         "database": i["database"], "session": i["session"]}
                                        for i in identities_large],
                    "smallIdentity": identities_small_runner[0],
                    "largeTelemetryRowsReceived":
                        (large_op.get("publishedTelemetry") or {}).get("rowsReceived"),
                }
            self.results["evidence"]["largeLiveOverlap"] = cases
            return cases
        finally:
            runner.close()

    # --------------------------------------------------------------- driver ---

    def run(self, skip_document: bool = False, skip_madql: bool = False,
            skip_overlap: bool = False) -> dict:
        started = time.monotonic()
        self.preflight()
        self.load_generators()
        self.results["evidence"]["oracleAllocation"] = self.expected_allocation_stats()
        if not skip_document:
            self.run_document_large()
        if not skip_madql:
            self.run_madql_large()
        if not skip_overlap:
            self.run_live_overlap_large()
        self.results["ok"] = all(item["ok"] for item in self.results["checks"])
        self.results["durationSeconds"] = round(time.monotonic() - started, 3)
        self.results["verifiedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        self.results["command"] = {
            "state": str(self.state),
            "cli": str(self.cli),
            "harness": str(self.harness),
        }
        return self.results


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Large-scale live payroll lab verification")
    parser.add_argument("command", choices=["run"], nargs="?", default="run")
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--cli", default=str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad"))
    parser.add_argument("--harness",
                        default=str(live.repo_root() / "TestDatabase" / "payroll" / "build" /
                                    "mad-payroll-lab-harness"))
    parser.add_argument("--docker", default=os.environ.get("MAD_PAYROLL_DOCKER", "docker"))
    parser.add_argument("--out", default=None)
    parser.add_argument("--skip-document", action="store_true")
    parser.add_argument("--skip-madql", action="store_true")
    parser.add_argument("--skip-overlap", action="store_true")
    args = parser.parse_args(argv)
    state = Path(args.state).resolve()
    run_dir = state / "tmp" / f"large-{os.getpid()}-{int(time.time() * 1000)}"
    run_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(run_dir, 0o700)
    runner = LargeRunner(state, Path(args.cli), Path(args.harness), run_dir, docker=args.docker)
    exit_code = 0
    try:
        report = runner.run(skip_document=args.skip_document, skip_madql=args.skip_madql,
                            skip_overlap=args.skip_overlap)
    except Exception as error:  # noqa: BLE001
        report = runner.results
        report["ok"] = False
        report["error"] = live.sanitize(f"{type(error).__name__}: {error}")
        exit_code = 1
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
        if run_dir.exists():
            print(f"warning: could not remove large run directory {run_dir}", file=sys.stderr)
    out_path = Path(args.out).resolve() if args.out else state / "large-report.json"
    text = json.dumps(report, indent="\t", sort_keys=False) + "\n"
    for secret in list(live.SECRETS):
        if secret and len(secret) >= 3:
            text = text.replace(secret, "***")
    for prefix, replacement in (
        (str(state), "<state>"),
        (str(live.repo_root()), "<repo>"),
        (str(Path.home()), "<home>"),
        (str(run_dir), "<run>"),
    ):
        if prefix:
            text = text.replace(prefix, replacement)
    report = json.loads(text)
    out_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    out_path.write_text(json.dumps(report, indent="\t", sort_keys=False) + "\n", encoding="utf-8")
    os.chmod(out_path, 0o600)
    summary = {
        "ok": report.get("ok"),
        "checks": len(report.get("checks", [])),
        "failures": [c for c in report.get("checks", []) if not c.get("ok")],
        "cases": report.get("cases"),
        "report": str(out_path),
    }
    print(json.dumps(summary, indent="\t"))
    return exit_code if report.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
