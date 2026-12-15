# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Credential isolation, timing, publication and export-race acceptance harness.

The native tool TestDatabase/payroll/Tools/MADPayrollLabHarness.m runs real
documents through MADOperationRefreshComposed against the live lab servers (and
SQLite fixtures), records the server principal/database/session observed on each
leaf connection, and offers deterministic wait/cancel/publish-failure controls.
This script drives that tool through the acceptance matrix A--G plus CLI export
race checks, verifies every result against the independent oracle, and writes
a non-secret report to the lab state directory.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_live as live  # noqa: E402
import payroll_oracle as oracle  # noqa: E402
import payroll_recipe as recipe  # noqa: E402
import payroll_samples as samples  # noqa: E402


class HarnessError(RuntimeError):
    pass


_BOOL_KEYS = {"success", "cancelled", "pending", "didRefresh", "hasResult",
              "started", "finished", "ok", "identityEnabled"}


def _normalize(obj):
    if isinstance(obj, dict):
        result = {}
        for key, value in obj.items():
            if key in _BOOL_KEYS and isinstance(value, (int, bool)) and not isinstance(value, str):
                result[key] = bool(value)
            else:
                result[key] = _normalize(value)
        return result
    if isinstance(obj, list):
        return [_normalize(item) for item in obj]
    return obj


def _domain(scale: str, label: str) -> str:
    return f"payroll:{recipe.RECIPE_ID}:{scale}:{label}"


def _private_write(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        if isinstance(data, (dict, list)):
            payload = (json.dumps(data, indent="\t", sort_keys=True) + "\n").encode("utf-8")
        else:
            payload = str(data).encode("utf-8")
        os.write(fd, payload)
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)


def _cli_env() -> dict:
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(live.repo_root() / "CLI" / "Resources" / "Messages.json"))
    return env


def _endpoint(connection_string: str) -> tuple[str, int]:
    if not connection_string:
        return ("", 0)
    driver = connection_string.split(")")[0].lstrip("(")
    ports = re.findall(r"(\d+)\]", connection_string)
    return (driver, int(ports[-1]) if ports else 0)


class HarnessRunner:
    def __init__(self, state_dir: Path, scale: str, cli: str, harness: Path):
        self.state = state_dir.resolve()
        self.scale = scale
        self.cli = cli
        self.harness = harness
        self.temp_root = self.state / "tmp" / f"harness-{os.getpid()}-{int(time.time() * 1000)}"
        self.temp_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(self.temp_root, 0o700)
        self.checks: list[dict] = []
        self.evidence: dict = {}
        self.expected = json.loads((self.state / f"expected-{scale}.json").read_text(encoding="utf-8"))
        self.credentials = live.load_credentials(self.state)
        state_scale = self.credentials.get("scale")
        if state_scale not in (None, scale):
            raise HarnessError(f"live lab state is seeded for {state_scale}, not {scale}")
        self.targets = live.build_targets(self.credentials, state_scale)
        endpoints = self.credentials.get("endpoints", {})
        self.mysql_port = int((endpoints.get("mysql") or {}).get("port", 13306))
        self.tds_port = int((endpoints.get("sqlserver") or {}).get("port", 1433))
        self.pg_a_port = int((endpoints.get("postgresA") or {}).get("port", 5432))
        self.pg_b_port = int((endpoints.get("postgresB") or {}).get("port", 15432))
        self.flagship_rows = self.expected["flagship"]["nodes"]["PayrollAllocation"]["rows"]
        self.flagship_grand = self.expected["flagship"]["summary"]["grandTotalCents"]
        self._run_counter = 0

    def close(self) -> None:
        if self.temp_root.exists():
            shutil.rmtree(self.temp_root)
        if self.temp_root.exists():
            raise HarnessError(f"could not remove private temporary directory {self.temp_root}")

    # ------------------------------------------------------------- assertions ---

    def check(self, name: str, ok: bool, detail: str = "") -> None:
        self.checks.append({"name": name, "ok": bool(ok), "detail": self.sanitize(detail)})
        if not ok:
            raise HarnessError(f"{name}: {detail}")

    def sanitize(self, text: str) -> str:
        return live.sanitize(str(text))

    def assert_no_secrets(self, text: str, label: str) -> None:
        for secret in list(live.SECRETS):
            if secret and len(secret) >= 3 and secret in text:
                raise HarnessError(f"secret leaked into harness output for {label}")

    # --------------------------------------------------------------- fixtures ---

    def unique_dir(self, name: str) -> Path:
        self._run_counter += 1
        path = self.temp_root / f"{self._run_counter:02d}-{name}"
        path.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(path, 0o700)
        return path

    def copy_sqlite_doc(self, name: str, family: str = "flagship") -> Path:
        source_dir = self.state / "samples" / "sqlite"
        source_doc = source_dir / samples.FAMILY_FILES[family]
        if not source_doc.exists():
            raise HarnessError(f"SQLite sample missing: {source_doc}; run payroll-lab samples")
        destination = self.unique_dir(name)
        for entry in source_dir.iterdir():
            if entry.is_file():
                shutil.copyfile(entry, destination / entry.name)
        return destination / source_doc.name

    def live_doc_path(self, family: str, variant: str = "base") -> Path:
        if variant == "base":
            return self.state / "samples" / "live" / samples.FAMILY_FILES[family]
        base = samples.FAMILY_FILES[family]
        return self.state / "samples" / "live-variants" / variant / (base[:-4] + f" ({variant}).mad")

    def copy_live_doc(self, name: str, family: str, variant: str = "base") -> Path:
        source_doc = self.live_doc_path(family, variant)
        if not source_doc.exists():
            raise HarnessError(f"live sample missing: {source_doc}; run payroll-lab samples")
        destination = self.unique_dir(name)
        target = destination / source_doc.name
        shutil.copyfile(source_doc, target)
        return target

    def run_cli_capture(self, args: list[str], timeout: int = 120) -> tuple[int, str, str]:
        proc = subprocess.run([self.cli] + args, capture_output=True, text=True,
                              env=_cli_env(), timeout=timeout)
        return proc.returncode, live.sanitize(proc.stdout), live.sanitize(proc.stderr)

    def inspect_leaves(self, doc: Path) -> list[dict]:
        code, out, err = self.run_cli_capture(["inspect", str(doc), "--json"])
        if code != 0:
            raise HarnessError(f"inspect failed for {doc.name}: {live.sanitize(out + err)[:300]}")
        payload = json.loads(out)
        return [q for q in payload["document"]["queries"] if not q.get("isComposing")]

    def live_query_plan(self, doc: Path, variant: str) -> tuple[dict, list[dict]]:
        targets = live.build_targets(self.credentials, self.credentials.get("scale"))
        mapping = samples.LIVE_VARIANTS[variant]
        credentials = {}
        expected = []
        for query in self.inspect_leaves(doc):
            name = query.get("name") or ""
            source_key = samples.LEAF_SOURCE_KEYS.get(name)
            if source_key is None:
                raise HarnessError(f"unknown source {name!r} in {doc.name}")
            target_name = mapping.get(source_key)
            if target_name is None:
                raise HarnessError(f"variant {variant} has no target for {source_key!r}")
            target = targets[target_name]
            password = target["password"]
            if password:
                live.SECRETS.add(password)
            query_id = int(query["id"])
            credentials[str(query_id)] = {"username": target["username"], "password": password}
            expected.append({
                "id": query_id, "name": name, "driver": target["driver"],
                "username": target["username"], "password": password,
                "database": target["database"], "port": int(target["port"]),
                "role": target["role"],
            })
        return credentials, expected

    def run_scenario(self, name: str, documents: dict, operations: list[dict],
                     identity: bool = True, watchdog: int = 180) -> dict:
        directory = self.unique_dir(f"run-{name}")
        events_path = directory / "events.jsonl"
        output_path = directory / "output.json"
        scenario_path = directory / "scenario.json"
        scenario = {
            "runId": f"{name}-{os.getpid()}",
            "eventsPath": str(events_path),
            "outputPath": str(output_path),
            "watchdogSeconds": watchdog,
            "identity": identity,
            "documents": documents,
            "operations": operations,
        }
        _private_write(scenario_path, scenario)
        try:
            proc = subprocess.run([str(self.harness), str(scenario_path)],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  text=True, timeout=watchdog + 30)
        except subprocess.TimeoutExpired:
            raise HarnessError(f"harness scenario {name} timed out")
        if proc.returncode != 0:
            raise HarnessError(f"harness scenario {name} exited {proc.returncode}: "
                               f"{live.sanitize((proc.stderr or proc.stdout or '')[:500])}")
        if not output_path.exists() or not events_path.exists():
            raise HarnessError(f"harness scenario {name} produced no output")
        output_text = output_path.read_text(encoding="utf-8")
        events_text = events_path.read_text(encoding="utf-8")
        self.assert_no_secrets(output_text + events_text, name)
        output = _normalize(json.loads(output_text))
        events = [_normalize(json.loads(line)) for line in events_text.splitlines() if line.strip()]
        return {"output": output, "events": events, "dir": directory,
                "events_path": events_path, "output_path": output_path}

    # -------------------------------------------------------------- utilities ---

    def verify_rows(self, label: str, payload: dict, expected_entry: dict,
                    domain: str, columns: list[str], sort_kind: str) -> tuple[list, list]:
        self.check(f"{label}.rowCount", payload.get("rowCount") == expected_entry["rows"],
                   f"observed {payload.get('rowCount')} expected {expected_entry['rows']}")
        try:
            projected = samples._project_rows(payload, columns)
        except Exception as exc:  # noqa: BLE001
            raise HarnessError(f"{label}: {exc}")
        ordered = samples._sort_projected(projected, columns, sort_kind)
        digest = samples._entry_digest(columns, ordered, domain)
        self.check(f"{label}.contentDigest", digest == expected_entry["digest"],
                   f"observed {digest} expected {expected_entry['digest']}")
        return projected, ordered

    def identity_events(self, events: list[dict], alias: str | None = None) -> list[dict]:
        result = []
        for event in events:
            if event.get("event") != "identity":
                continue
            if alias is not None and event.get("alias") != alias:
                continue
            result.append(event)
        return result

    def assert_identities(self, label: str, events: list[dict], alias: str,
                          expected_leaves: list[dict], max_identities: int | None = None) -> list[dict]:
        observed = self.identity_events(events, alias)
        self.check(f"{label}.identityCount",
                   max_identities is None or len(observed) <= max_identities,
                   f"observed {len(observed)} identity observations")
        identities = []
        for leaf in expected_leaves:
            matches = [e for e in observed if int(e.get("nodeId", -1)) == leaf["id"]]
            self.check(f"{label}.identity.{leaf['name']}",
                       len(matches) == 1,
                       f"observations for node {leaf['id']}: {len(matches)}")
            event = matches[0]
            principal = event.get("principal") or ""
            self.check(f"{label}.principal.{leaf['name']}",
                       bool(principal) and (principal == leaf["username"] or
                                            principal.startswith(leaf["username"] + "@")),
                       f"observed {principal!r} expected {leaf['username']!r} error={event.get('identityError')}")
            self.check(f"{label}.database.{leaf['name']}",
                       event.get("database") == leaf["database"],
                       f"observed {event.get('database')!r} expected {leaf['database']!r}")
            self.check(f"{label}.session.{leaf['name']}",
                       bool(event.get("session")),
                       f"observed {event.get('session')!r}")
            endpoint = _endpoint(event.get("connectionString") or "")
            driver_prefix = {"sqlserver": "TDS", "mysql": "MySQL", "postgres": "PostgreSQL",
                             "sqlite3": "Sqlite 3"}.get(leaf["driver"], leaf["driver"])
            self.check(f"{label}.endpoint.{leaf['name']}",
                       endpoint[1] == leaf["port"] and endpoint[0] == driver_prefix,
                       f"observed {endpoint} expected {driver_prefix}:{leaf['port']}")
            identities.append({
                "nodeId": leaf["id"], "nodeName": leaf["name"], "driver": leaf["driver"],
                "principal": principal, "database": event.get("database"),
                "session": event.get("session"), "port": leaf["port"],
                "endpoint": event.get("connectionString") or "",
            })
        self.check(f"{label}.sessionsDistinct",
                   len({i["session"] for i in identities}) == len(identities),
                   f"sessions {[i['session'] for i in identities]}")
        return identities

    def summary_identities(self, identities: list[dict]) -> list[dict]:
        return [{k: i[k] for k in ("nodeId", "nodeName", "driver", "principal",
                                   "database", "session", "port")} for i in identities]

    def _find_event(self, events: list[dict], event_type: str, **criteria) -> list[dict]:
        found = []
        for event in events:
            if event.get("event") != event_type:
                continue
            if all(event.get(k) == v for k, v in criteria.items()):
                found.append(event)
        return found

    # ----------------------------------------------------------------- matrix ---

    def scenario_a_identity(self) -> dict:
        doc = self.copy_live_doc("A-flagship", "flagship", "base")
        creds, leaves = self.live_query_plan(doc, "base")
        rows_path = doc.parent / "rows.json"
        result = self.run_scenario(
            "A-identity",
            {"doc": {"path": str(doc), "cacheDirectory": str(doc.parent / "cache"),
                     "transportMode": "prefer"}},
            [{"alias": "A", "documentAlias": "doc", "credentialsByQueryIdentifier": creds,
              "rowsPath": str(rows_path)}])
        op = result["output"]["operations"]["A"]
        self.check("A.success", op.get("success") is True, json.dumps(op.get("errors")))
        executed = op.get("executedNodeNames") or []
        expected_order = ["Cost centers", "Assignments", "Employee directory",
                          "Staff assignments", "Regional staff directory",
                          "Payroll postings", "Payroll allocation"]
        self.check("A.executedNodes", sorted(executed) == sorted(expected_order) and len(executed) == 7,
                   f"observed {executed}")
        self.check("A.rootLast", executed[-1:] == ["Payroll allocation"], f"observed {executed}")
        self.check("A.noDuplicateNodes", len(set(executed)) == len(executed), "duplicate node execution")
        identities = self.assert_identities("A", result["events"], "A", leaves, max_identities=4)
        payload = json.loads(rows_path.read_text(encoding="utf-8"))
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        projected, _ = self.verify_rows("A.rows", payload, entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                                        oracle.ALLOCATION_COLS, "allocation")
        region_totals = {}
        for row in projected:
            summary = region_totals.setdefault(row[9], {"postings": 0, "cents": 0})
            summary["postings"] += 1
            summary["cents"] += row[3]
        expected_totals = {r["regionId"]: {"postings": r["postings"], "cents": r["grossCents"]}
                           for r in self.expected["flagship"]["summary"]["regionTotals"]}
        self.check("A.regionTotals", region_totals == expected_totals,
                   f"observed {region_totals} expected {expected_totals}")
        before = op.get("publicationBefore") or {}
        after = op.get("publicationAfter") or {}
        self.check("A.freshPublication", before.get("hasResult") is False and after.get("hasResult") is True,
                   f"before {before} after {after}")
        self.check("A.generationPresent", isinstance(after.get("generation"), str) and bool(after.get("generation")),
                   f"generation {after.get('generation')}")
        self.check("A.nodeResults", after.get("nodeResultCount") == 6 and not after.get("pending"),
                   f"after {after}")
        self.check("A.distinctPrincipals", len({i["principal"].split("@")[0] for i in identities}) == 4,
                   f"principals {[i['principal'] for i in identities]}")
        self.evidence["A"] = {"identities": self.summary_identities(identities),
                              "generation": after.get("generation"),
                              "durationSeconds": result["output"].get("durationSeconds")}
        return result

    def scenario_b_timing_reversal(self) -> dict:
        live_doc = self.copy_live_doc("B-live", "flagship", "base")
        sqlite_doc = self.copy_sqlite_doc("B-sqlite", "flagship")
        creds, leaves = self.live_query_plan(live_doc, "base")
        live_rows = live_doc.parent / "rows.json"
        sqlite_rows = sqlite_doc.parent / "rows.json"
        result = self.run_scenario(
            "B-timing",
            {
                "live": {"path": str(live_doc), "cacheDirectory": str(live_doc.parent / "cache"),
                         "transportMode": "prefer"},
                "sqlite": {"path": str(sqlite_doc), "cacheDirectory": str(sqlite_doc.parent / "cache")},
            },
            [
                {"alias": "A", "documentAlias": "live", "credentialsByQueryIdentifier": creds,
                 "rowsPath": str(live_rows),
                 "hold": {"point": "execute", "source": "Payroll postings", "releaseAfter": "B"}},
                {"alias": "B", "documentAlias": "sqlite", "rowsPath": str(sqlite_rows)},
            ])
        op_a = result["output"]["operations"]["A"]
        op_b = result["output"]["operations"]["B"]
        self.check("B.liveSuccess", op_a.get("success") is True, json.dumps(op_a.get("errors")))
        self.check("B.lookupSuccess", op_b.get("success") is True, json.dumps(op_b.get("errors")))
        events = result["events"]
        gate_enter = self._find_event(events, "gate-enter", alias="A", point="execute")
        gate_exit = self._find_event(events, "gate-exit", alias="A", point="execute")
        b_end = self._find_event(events, "operation-end", alias="B")
        b_start = self._find_event(events, "operation-start", alias="B")
        a_exec = [e for e in events if e.get("event") == "execute-start" and e.get("alias") == "A"
                  and e.get("nodeName") == "Payroll postings"]
        self.check("B.gateObserved", len(gate_enter) == 1 and len(gate_exit) == 1 and len(b_end) == 1,
                   f"gate_enter={len(gate_enter)} gate_exit={len(gate_exit)} b_end={len(b_end)}")
        self.check("B.lookupFinishedWhileHeld",
                   b_start[0]["ts"] < gate_enter[0]["ts"]
                   and b_end[0]["ts"] <= gate_exit[0]["ts"] + 0.001
                   and events.index(b_end[0]) < events.index(gate_exit[0]),
                   f"B start {b_start[0]['ts']:.6f} end {b_end[0]['ts']:.6f} "
                   f"gate {gate_enter[0]['ts']:.6f}..{gate_exit[0]['ts']:.6f}")
        self.check("B.payrollFetchAfterLookup",
                   len(a_exec) == 1 and a_exec[0]["ts"] >= gate_exit[0]["ts"]
                   and events.index(a_exec[0]) > events.index(gate_exit[0]),
                   f"payroll execute-start {a_exec[0]['ts'] if a_exec else None} B end {b_end[0]['ts']:.6f}")
        self.assert_identities("B", events, "A", leaves, max_identities=4)
        payload = json.loads(live_rows.read_text(encoding="utf-8"))
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        self.verify_rows("B.liveRows", payload, entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")
        lookup = json.loads(sqlite_rows.read_text(encoding="utf-8"))
        self.verify_rows("B.lookupRows", lookup, entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")
        self.evidence["B"] = {
            "gateEnterTs": gate_enter[0]["ts"], "gateExitTs": gate_exit[0]["ts"],
            "lookupStartTs": b_start[0]["ts"], "lookupEndTs": b_end[0]["ts"],
            "payrollFetchStartTs": a_exec[0]["ts"] if a_exec else None,
            "liveDuration": op_a.get("publicationAfter", {}).get("rootRows"),
        }
        return result

    def scenario_c_overlap(self) -> dict:
        live_doc = self.copy_live_doc("C-flagship", "flagship", "base")
        budget_doc = self.copy_live_doc("C-budget", "budget", "base")
        creds_a, leaves_a = self.live_query_plan(live_doc, "base")
        creds_b, leaves_b = self.live_query_plan(budget_doc, "base")
        rows_a_path = live_doc.parent / "rows.json"
        rows_b_path = budget_doc.parent / "rows.json"
        result = self.run_scenario(
            "C-overlap",
            {
                "docA": {"path": str(live_doc), "cacheDirectory": str(live_doc.parent / "cache"),
                         "transportMode": "prefer"},
                "docB": {"path": str(budget_doc), "cacheDirectory": str(budget_doc.parent / "cache"),
                         "transportMode": "prefer"},
            },
            [
                {"alias": "A", "documentAlias": "docA", "credentialsByQueryIdentifier": creds_a,
                 "rowsPath": str(rows_a_path),
                 "hold": {"point": "execute", "source": "Payroll postings", "releaseAfter": "B"}},
                {"alias": "B", "documentAlias": "docB", "credentialsByQueryIdentifier": creds_b,
                 "rowsPath": str(rows_b_path)},
            ])
        op_a = result["output"]["operations"]["A"]
        op_b = result["output"]["operations"]["B"]
        self.check("C.flagshipSuccess", op_a.get("success") is True, json.dumps(op_a.get("errors")))
        self.check("C.budgetSuccess", op_b.get("success") is True, json.dumps(op_b.get("errors")))
        events = result["events"]
        gate_enter = self._find_event(events, "gate-enter", alias="A", point="execute")
        gate_exit = self._find_event(events, "gate-exit", alias="A", point="execute")
        b_end = self._find_event(events, "operation-end", alias="B")
        b_start = self._find_event(events, "operation-start", alias="B")
        self.check("C.overlapOrder",
                   len(gate_enter) == len(gate_exit) == len(b_end) == len(b_start) == 1
                   and b_start[0]["ts"] < gate_exit[0]["ts"]
                   and b_end[0]["ts"] < gate_exit[0]["ts"]
                   and events.index(gate_enter[0]) < events.index(b_end[0])
                   and events.index(gate_enter[0]) < events.index(gate_exit[0]),
                   "budget refresh did not overlap the flagship hold")
        identities_a = self.assert_identities("C.A", events, "A", leaves_a, max_identities=4)
        identities_b = self.assert_identities("C.B", events, "B", leaves_b, max_identities=6)
        payload_a = json.loads(rows_a_path.read_text(encoding="utf-8"))
        payload_b = json.loads(rows_b_path.read_text(encoding="utf-8"))
        self.verify_rows("C.flagshipRows", payload_a,
                         self.expected["flagship"]["nodes"]["PayrollAllocation"],
                         _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")
        self.verify_rows("C.budgetRows", payload_b,
                         self.expected["budgetReview"]["detail"],
                         _domain(self.scale, "budget-review.detail"),
                         oracle.BUDGET_DETAIL_COLS, "budget_detail")
        # Same endpoint, two users / databases observed on the budget document.
        by_endpoint = {}
        for identity in identities_a + identities_b:
            key = _endpoint(identity["endpoint"])
            bucket = by_endpoint.setdefault(key, {"principals": set(), "databases": set(), "aliases": set()})
            bucket["principals"].add(identity["principal"].split("@")[0])
            bucket["databases"].add(identity["database"])
        mysql_key = ("MySQL", self.mysql_port)
        pg_b_key = ("PostgreSQL", self.pg_b_port)
        self.check("C.mysqlSameEndpointTwoUsers",
                   mysql_key in by_endpoint and len(by_endpoint[mysql_key]["principals"]) >= 2,
                   f"mysql endpoints {by_endpoint.get(mysql_key)}")
        self.check("C.pgBSameEndpointTwoUsers",
                   pg_b_key in by_endpoint and len(by_endpoint[pg_b_key]["principals"]) >= 2,
                   f"pgB endpoints {by_endpoint.get(pg_b_key)}")
        self.check("C.distinctGenerations",
                   (op_a.get("publicationAfter") or {}).get("generation")
                   != (op_b.get("publicationAfter") or {}).get("generation"),
                   "documents shared a generation token")
        self.evidence["C"] = {
            "flagshipIdentities": self.summary_identities(identities_a),
            "budgetIdentities": self.summary_identities(identities_b),
            "overlap": {"gateEnterTs": gate_enter[0]["ts"], "gateExitTs": gate_exit[0]["ts"],
                        "budgetEndTs": b_end[0]["ts"]},
        }
        return result

    def scenario_d_swapped_bindings(self) -> dict:
        positive_doc = self.copy_live_doc("D-swapped-positive", "flagship", "swapped_bindings")
        positive_creds, positive_leaves = self.live_query_plan(positive_doc, "swapped_bindings")
        positive_rows = positive_doc.parent / "rows.json"
        result = self.run_scenario(
            "D-swapped",
            {"doc": {"path": str(positive_doc), "cacheDirectory": str(positive_doc.parent / "cache"),
                     "transportMode": "prefer"}},
            [{"alias": "positive", "documentAlias": "doc",
              "credentialsByQueryIdentifier": positive_creds, "rowsPath": str(positive_rows)}])
        op = result["output"]["operations"]["positive"]
        self.check("D.positiveSuccess", op.get("success") is True, json.dumps(op.get("errors")))
        identities = self.assert_identities("D.positive", result["events"], "positive",
                                            positive_leaves, max_identities=4)
        payload = json.loads(positive_rows.read_text(encoding="utf-8"))
        entry = self.expected["variants"]["swapped_bindings"]["nodes"]["PayrollAllocation"]
        base_entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        projected, _ = self.verify_rows("D.positiveRows", payload, entry,
                                        _domain(self.scale, "flagship-swapped_bindings.PayrollAllocation"),
                                        oracle.ALLOCATION_COLS, "allocation")
        self.check("D.equalRowCount", payload.get("rowCount") == base_entry["rows"] == self.flagship_rows,
                   f"rowCount {payload.get('rowCount')}")
        self.check("D.expectedDiffersFromBase",
                   entry["digest"] != base_entry["digest"]
                   and self.expected["variants"]["swapped_bindings"]["summary"]["grandTotalCents"]
                   == base_entry["summary"]["grandTotalCents"],
                   "swapped fixture should keep row count/total but change allocation")
        swapped_regions = {}
        for row in projected:
            bucket = swapped_regions.setdefault(row[9], {"postings": 0, "cents": 0})
            bucket["postings"] += 1
            bucket["cents"] += row[3]
        base_regions = {r["regionId"]: {"postings": r["postings"], "cents": r["grossCents"]}
                        for r in self.expected["flagship"]["summary"]["regionTotals"]}
        self.check("D.regionAllocationChanged", swapped_regions != base_regions,
                   f"regions {swapped_regions}")
        by_name = {i["nodeName"]: i for i in identities}
        self.check("D.sameUsernameTwoSecrets",
                   by_name["Assignments"]["principal"].split("@")[0] == "mad_collision_ro"
                   and by_name["Cost centers"]["principal"].split("@")[0] == "mad_collision_ro"
                   and by_name["Assignments"]["port"] == self.pg_b_port
                   and by_name["Cost centers"]["port"] == self.pg_a_port
                   and by_name["Assignments"]["session"] != by_name["Cost centers"]["session"],
                   f"assignments={by_name['Assignments']} centers={by_name['Cost centers']}")

        # Positive control on credential binding: swap the two same-username secrets.
        negative_doc = self.copy_live_doc("D-swapped-negative", "flagship", "swapped_bindings")
        negative_creds, negative_leaves = self.live_query_plan(negative_doc, "swapped_bindings")
        by_leaf_name = {leaf["name"]: leaf for leaf in negative_leaves}
        assign_leaf = by_leaf_name["Assignments"]
        center_leaf = by_leaf_name["Cost centers"]
        self.check("D.sameUsernameForControl",
                   assign_leaf["username"] == center_leaf["username"] == "mad_collision_ro",
                   f"users {assign_leaf['username']} {center_leaf['username']}")
        swapped_creds = {k: dict(v) for k, v in negative_creds.items()}
        swapped_creds[str(assign_leaf["id"])]["password"] = center_leaf["password"]
        swapped_creds[str(center_leaf["id"])]["password"] = assign_leaf["password"]
        negative_rows = negative_doc.parent / "rows.json"
        negative = self.run_scenario(
            "D-negative",
            {"doc": {"path": str(negative_doc), "cacheDirectory": str(negative_doc.parent / "cache"),
                     "transportMode": "prefer"}},
            [{"alias": "negative", "documentAlias": "doc",
              "credentialsByQueryIdentifier": swapped_creds, "rowsPath": str(negative_rows)}])
        neg_op = negative["output"]["operations"]["negative"]
        self.check("D.swappedSecretFails", neg_op.get("success") is False,
                   "swapped same-username secret unexpectedly authenticated")
        neg_errors = neg_op.get("errors") or []
        self.check("D.swappedSecretNamesSource", len(neg_errors) >= 1, "no error recorded")
        source_names = {e.get("sourceName") for e in neg_errors}
        source_ids = {e.get("sourceQueryId") for e in neg_errors}
        self.check("D.swappedSecretSourceMatches",
                   bool(source_names & {"Assignments", "Cost centers"})
                   and bool(source_ids & {assign_leaf["id"], center_leaf["id"]})
                   and all(e.get("sourceName") in {"Assignments", "Cost centers"} for e in neg_errors),
                   f"source names {source_names} ids {source_ids}")
        auth_text = json.dumps(neg_errors).lower()
        self.check("D.swappedSecretIsAuthFailure",
                   any(token in auth_text for token in
                       ("password authentication failed", "authentication failed",
                        "login failed", "access denied", "28000", "18456")),
                   f"errors were not authentication failures: {auth_text[:200]}")
        before = neg_op.get("publicationBefore") or {}
        after = neg_op.get("publicationAfter") or {}
        self.check("D.failedAuthNoPublication",
                   before.get("hasResult") is False and after.get("hasResult") is False
                   and after.get("nodeResultCount") == 0 and not negative_rows.exists(),
                   f"after {after}")
        self.evidence["D"] = {
            "positiveIdentities": self.summary_identities(identities),
            "positiveGrandCents": self.expected["variants"]["swapped_bindings"]["summary"]["grandTotalCents"],
            "baseGrandCents": base_entry["summary"]["grandTotalCents"],
            "regionTotalsChanged": swapped_regions,
            "negativeErrorSources": sorted(str(s) for s in source_names if s),
        }
        return result

    def scenario_e_same_endpoint_dbs(self) -> dict:
        base_doc = self.copy_live_doc("E-base", "flagship", "base")
        collision_doc = self.copy_live_doc("E-collision", "flagship", "collision_b")
        creds_base, leaves_base = self.live_query_plan(base_doc, "base")
        creds_collision, leaves_collision = self.live_query_plan(collision_doc, "collision_b")
        rows_base = base_doc.parent / "rows.json"
        rows_collision = collision_doc.parent / "rows.json"
        result = self.run_scenario(
            "E-same-endpoint",
            {
                "base": {"path": str(base_doc), "cacheDirectory": str(base_doc.parent / "cache"),
                         "transportMode": "prefer"},
                "collision": {"path": str(collision_doc),
                              "cacheDirectory": str(collision_doc.parent / "cache"),
                              "transportMode": "prefer"},
            },
            [
                {"alias": "base", "documentAlias": "base",
                 "credentialsByQueryIdentifier": creds_base, "rowsPath": str(rows_base)},
                {"alias": "collision", "documentAlias": "collision",
                 "credentialsByQueryIdentifier": creds_collision, "rowsPath": str(rows_collision)},
            ])
        op_base = result["output"]["operations"]["base"]
        op_collision = result["output"]["operations"]["collision"]
        self.check("E.baseSuccess", op_base.get("success") is True, json.dumps(op_base.get("errors")))
        self.check("E.collisionSuccess", op_collision.get("success") is True,
                   json.dumps(op_collision.get("errors")))
        identities_base = self.assert_identities("E.base", result["events"], "base", leaves_base, 4)
        identities_collision = self.assert_identities("E.collision", result["events"], "collision",
                                                      leaves_collision, 4)
        self.verify_rows("E.baseRows", json.loads(rows_base.read_text(encoding="utf-8")),
                         self.expected["flagship"]["nodes"]["PayrollAllocation"],
                         _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")
        self.verify_rows("E.collisionRows", json.loads(rows_collision.read_text(encoding="utf-8")),
                         self.expected["variants"]["collision_b"]["nodes"]["PayrollAllocation"],
                         _domain(self.scale, "flagship-collision_b.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")
        endpoints = {}
        for identity in identities_base + identities_collision:
            key = _endpoint(identity["endpoint"])
            bucket = endpoints.setdefault(key, {"principals": set(), "databases": set()})
            bucket["principals"].add(identity["principal"].split("@")[0])
            bucket["databases"].add(identity["database"])
        for key, min_users, min_dbs in [
            (("MySQL", self.mysql_port), 2, 2),
            (("TDS", self.tds_port), 2, 2),
            (("PostgreSQL", self.pg_b_port), 2, 2),
        ]:
            bucket = endpoints.get(key, {"principals": set(), "databases": set()})
            self.check(f"E.endpoint{key[0]}{key[1]}",
                       len(bucket["principals"]) >= min_users and len(bucket["databases"]) >= min_dbs,
                       f"observed {sorted(bucket['principals'])} databases {sorted(bucket['databases'])}")
        self.evidence["E"] = {
            "baseIdentities": self.summary_identities(identities_base),
            "collisionIdentities": self.summary_identities(identities_collision),
            "endpoints": {f"{k[0]}:{k[1]}": {"principals": sorted(v["principals"]),
                                             "databases": sorted(v["databases"])}
                          for k, v in endpoints.items()},
        }
        return result

    def scenario_f_cancel_retry(self) -> dict:
        doc = self.copy_live_doc("F-flagship", "flagship", "base")
        creds, leaves = self.live_query_plan(doc, "base")
        by_name = {leaf["name"]: leaf for leaf in leaves}
        assign_id = str(by_name["Assignments"]["id"])
        missing_creds = {k: dict(v) for k, v in creds.items() if k != assign_id}
        wrong_password = "Lab-Invalid-Password-7x!"
        live.SECRETS.add(wrong_password)
        wrong_creds = {k: dict(v) for k, v in creds.items()}
        wrong_creds[assign_id]["password"] = wrong_password
        rows_first = doc.parent / "rows-first.json"
        rows_retry = doc.parent / "rows-retry.json"
        rows_final = doc.parent / "rows-final.json"
        documents = {
            "doc": {"path": str(doc), "cacheDirectory": str(doc.parent / "cache"),
                    "transportMode": "prefer"},
        }
        # A separate SQLite copy whose postings view computes a large recursive
        # CTE before returning any row, so an in-flight cancel interrupts the
        # source fetch instead of racing a query that already finished.
        slow_doc = self.copy_sqlite_doc("F-slow", "flagship")
        import sqlite3
        slow_postings = slow_doc.parent / "payroll-postings.sqlite3"
        slow_conn = sqlite3.connect(str(slow_postings))
        try:
            with slow_conn:
                slow_conn.execute("ALTER TABLE PayrollPostings RENAME TO _PayrollPostingsBase")
                slow_conn.execute(
                    "CREATE VIEW PayrollPostings AS "
                    "SELECT p.PostingId, p.EmployeeId, p.PayPeriod, p.GrossCents, p.GrossAmount "
                    "FROM _PayrollPostingsBase p "
                    "JOIN (WITH RECURSIVE c(z) AS (SELECT 1 UNION ALL SELECT z+1 FROM c WHERE z < 5000000) "
                    "SELECT count(*) AS z FROM c) s ON s.z > 0")
        finally:
            slow_conn.close()
        slow_rows_first = slow_doc.parent / "rows-slow-first.json"
        slow_rows_retry = slow_doc.parent / "rows-slow-retry.json"
        documents["slow"] = {"path": str(slow_doc),
                             "cacheDirectory": str(slow_doc.parent / "cache")}
        # A separate copy for the publish failure control, so the two sequences
        # never interleave.
        publish_doc = self.copy_live_doc("F-publish", "flagship", "base")
        creds_pub, leaves_pub = self.live_query_plan(publish_doc, "base")
        documents["publish"] = {"path": str(publish_doc),
                                "cacheDirectory": str(publish_doc.parent / "cache"),
                                "transportMode": "prefer"}
        del leaves_pub
        operations = [
            {"alias": "first", "documentAlias": "doc", "credentialsByQueryIdentifier": creds,
             "rowsPath": str(rows_first)},
            {"alias": "late_cancel", "documentAlias": "doc", "credentialsByQueryIdentifier": creds,
             "after": "first",
             "hold": {"point": "credential", "cancelWhileHeld": True, "holdMilliseconds": 80}},
            {"alias": "missing", "documentAlias": "doc",
             "credentialsByQueryIdentifier": missing_creds, "after": "late_cancel"},
            {"alias": "wrong", "documentAlias": "doc",
             "credentialsByQueryIdentifier": wrong_creds, "after": "missing"},
            {"alias": "retry", "documentAlias": "doc", "credentialsByQueryIdentifier": creds,
             "after": "wrong", "rowsPath": str(rows_retry)},
            {"alias": "slow_first", "documentAlias": "slow", "after": "retry",
             "rowsPath": str(slow_rows_first)},
            {"alias": "mid_fetch_cancel", "documentAlias": "slow",
             "after": "slow_first",
             "hold": {"point": "execute", "source": "Payroll postings",
                      "cancelDuringExecuteMilliseconds": 150}},
            {"alias": "slow_retry", "documentAlias": "slow", "after": "mid_fetch_cancel",
             "rowsPath": str(slow_rows_retry)},
            {"alias": "retry_after_cancel", "documentAlias": "doc",
             "credentialsByQueryIdentifier": creds, "after": "slow_retry",
             "rowsPath": str(rows_final)},
            {"alias": "pub_first", "documentAlias": "publish",
             "credentialsByQueryIdentifier": creds_pub},
            {"alias": "pub_fail", "documentAlias": "publish",
             "credentialsByQueryIdentifier": creds_pub, "after": "pub_first",
             "failPublish": True},
            {"alias": "pub_retry", "documentAlias": "publish",
             "credentialsByQueryIdentifier": creds_pub, "after": "pub_fail"},
        ]
        result = self.run_scenario("F-cancel-retry", documents, operations)
        ops = result["output"]["operations"]
        events = result["events"]
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]

        first = ops["first"]
        self.check("F.firstSuccess", first.get("success") is True, json.dumps(first.get("errors")))
        g1 = (first.get("publicationAfter") or {}).get("generation")
        self.check("F.firstPublished", isinstance(g1, str) and bool(g1)
                   and (first.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   f"after {first.get('publicationAfter')}")
        self.verify_rows("F.firstRows", json.loads(rows_first.read_text(encoding="utf-8")),
                         entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

        late = ops["late_cancel"]
        self.check("F.lateCancelled", late.get("cancelled") is True and late.get("success") is False,
                   f"cancelled={late.get('cancelled')} success={late.get('success')}")
        self.check("F.lateNoFetch", not self.identity_events(events, "late_cancel"),
                   "cancelled credential wait still connected to a source")
        self.check("F.latePreviousPreserved",
                   (late.get("publicationBefore") or {}).get("generation") == g1
                   and (late.get("publicationAfter") or {}).get("generation") == g1
                   and (late.get("publicationAfter") or {}).get("nodeResultCount") == 6
                   and not (late.get("publicationAfter") or {}).get("pending"),
                   f"after {late.get('publicationAfter')}")
        self.check("F.lateRootNotRun",
                   "Payroll allocation" not in (late.get("executedNodeNames") or []),
                   f"executed {late.get('executedNodeNames')}")

        missing = ops["missing"]
        self.check("F.missingFailed", missing.get("success") is False, "missing credential succeeded")
        miss_errors = missing.get("errors") or []
        self.check("F.missingSourceNamed",
                   len(miss_errors) >= 1
                   and miss_errors[0].get("sourceName") == "Assignments"
                   and miss_errors[0].get("sourceQueryId") == by_name["Assignments"]["id"],
                   f"errors {miss_errors[:1]}")
        self.check("F.missingPreviousPreserved",
                   (missing.get("publicationBefore") or {}).get("generation") == g1
                   and (missing.get("publicationAfter") or {}).get("generation") == g1
                   and (missing.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   f"after {missing.get('publicationAfter')}")

        wrong = ops["wrong"]
        self.check("F.wrongFailed", wrong.get("success") is False, "wrong password succeeded")
        wrong_errors = wrong.get("errors") or []
        self.check("F.wrongSourceNamed",
                   len(wrong_errors) >= 1
                   and wrong_errors[0].get("sourceName") == "Assignments"
                   and wrong_errors[0].get("sourceQueryId") == by_name["Assignments"]["id"],
                   f"errors {wrong_errors[:1]}")
        wrong_auth_text = json.dumps(wrong_errors).lower()
        self.check("F.wrongIsAuthFailure",
                   any(token in wrong_auth_text for token in
                       ("password authentication failed", "authentication failed",
                        "login failed", "access denied", "28000", "18456")),
                   f"wrong password did not report an authentication failure: {wrong_auth_text[:200]}")
        self.check("F.wrongPreviousPreserved",
                   (wrong.get("publicationBefore") or {}).get("generation") == g1
                   and (wrong.get("publicationAfter") or {}).get("generation") == g1
                   and (wrong.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   f"after {wrong.get('publicationAfter')}")

        retry = ops["retry"]
        self.check("F.retrySuccess", retry.get("success") is True, json.dumps(retry.get("errors")))
        g2 = (retry.get("publicationAfter") or {}).get("generation")
        self.check("F.retryNewGeneration", isinstance(g2, str) and g2 and g2 != g1,
                   f"g1 {g1} g2 {g2}")
        self.verify_rows("F.retryRows", json.loads(rows_retry.read_text(encoding="utf-8")),
                         entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

        slow_first = ops["slow_first"]
        self.check("F.slowFirstSuccess", slow_first.get("success") is True,
                   json.dumps(slow_first.get("errors")))
        g_slow = (slow_first.get("publicationAfter") or {}).get("generation")
        self.check("F.slowFirstPublished",
                   isinstance(g_slow, str) and bool(g_slow)
                   and (slow_first.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   f"after {slow_first.get('publicationAfter')}")
        self.verify_rows("F.slowFirstRows",
                         json.loads(slow_rows_first.read_text(encoding="utf-8")),
                         entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

        mid = ops["mid_fetch_cancel"]
        self.check("F.midFetchCancelled", mid.get("cancelled") is True and mid.get("success") is False,
                   f"cancelled={mid.get('cancelled')} success={mid.get('success')}")
        mid_starts = [e for e in events if e.get("event") == "execute-start"
                      and e.get("alias") == "mid_fetch_cancel"
                      and e.get("nodeName") == "Payroll postings"]
        mid_cancels = [e for e in events if e.get("event") == "cancel-called"
                       and e.get("alias") == "mid_fetch_cancel"]
        mid_ends = [e for e in events if e.get("event") == "execute-end"
                    and e.get("alias") == "mid_fetch_cancel"
                    and e.get("nodeName") == "Payroll postings"]
        interrupted_in_flight = False
        interrupt_latency = None
        if len(mid_starts) == 1 and len(mid_cancels) == 1 and len(mid_ends) == 1:
            start, cancel_ev, end = mid_starts[0], mid_cancels[0], mid_ends[0]
            error_text = str(end.get("errorDescription", "")).lower()
            interrupted_in_flight = (
                events.index(start) < events.index(cancel_ev) < events.index(end)
                and end.get("success") is False
                and any(token in error_text for token in ("interrupt", "cancel")))
            interrupt_latency = round(end["ts"] - cancel_ev["ts"], 3)
        self.check("F.midFetchInterruptedInFlight",
                   interrupted_in_flight and interrupt_latency is not None
                   and interrupt_latency < 2.0,
                   f"starts={len(mid_starts)} cancels={len(mid_cancels)} ends={len(mid_ends)} "
                   f"latency={interrupt_latency} end={mid_ends[:1]}")
        self.check("F.midFetchPreviousPreserved",
                   (mid.get("publicationBefore") or {}).get("generation") == g_slow
                   and (mid.get("publicationAfter") or {}).get("generation") == g_slow
                   and (mid.get("publicationAfter") or {}).get("nodeResultCount") == 6
                   and not (mid.get("publicationAfter") or {}).get("pending"),
                   f"after {mid.get('publicationAfter')}")
        self.check("F.midFetchRootNotPublished",
                   "Payroll allocation" not in (mid.get("executedNodeNames") or []),
                   f"executed {mid.get('executedNodeNames')}")

        slow_retry = ops["slow_retry"]
        self.check("F.slowRetrySuccess", slow_retry.get("success") is True,
                   json.dumps(slow_retry.get("errors")))
        g_slow_retry = (slow_retry.get("publicationAfter") or {}).get("generation")
        self.check("F.slowRetryNewGeneration",
                   isinstance(g_slow_retry, str) and g_slow_retry and g_slow_retry != g_slow,
                   f"before {g_slow} after {g_slow_retry}")
        self.verify_rows("F.slowRetryRows",
                         json.loads(slow_rows_retry.read_text(encoding="utf-8")),
                         entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

        final = ops["retry_after_cancel"]
        self.check("F.finalRetrySuccess", final.get("success") is True,
                   json.dumps(final.get("errors")))
        g3 = (final.get("publicationAfter") or {}).get("generation")
        self.check("F.finalNewGeneration", isinstance(g3, str) and g3 and g3 != g2,
                   f"g2 {g2} g3 {g3}")
        self.verify_rows("F.finalRows", json.loads(rows_final.read_text(encoding="utf-8")),
                         entry, _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

        pub_first = ops["pub_first"]
        gp1 = (pub_first.get("publicationAfter") or {}).get("generation")
        self.check("F.pubFirstSuccess", pub_first.get("success") is True
                   and isinstance(gp1, str) and bool(gp1), json.dumps(pub_first.get("errors")))
        pub_fail = ops["pub_fail"]
        self.check("F.publishFailureReported", pub_fail.get("success") is False
                   and bool(pub_fail.get("errors")), json.dumps(pub_fail.get("errors")))
        self.check("F.publishFailurePreviousPreserved",
                   (pub_fail.get("publicationBefore") or {}).get("generation") == gp1
                   and (pub_fail.get("publicationAfter") or {}).get("generation") == gp1
                   and (pub_fail.get("publicationAfter") or {}).get("nodeResultCount") == 6
                   and not (pub_fail.get("publicationAfter") or {}).get("pending"),
                   f"after {pub_fail.get('publicationAfter')}")
        self.check("F.publishFailureObserved",
                   len(self._find_event(events, "publish-fail-injected", alias="pub_fail")) == 1,
                   "publish failure injection was not reached")
        pub_retry = ops["pub_retry"]
        gp2 = (pub_retry.get("publicationAfter") or {}).get("generation")
        self.check("F.pubRetryNewGeneration", pub_retry.get("success") is True
                   and isinstance(gp2, str) and gp2 and gp2 != gp1,
                   f"gp1 {gp1} gp2 {gp2}")
        self.evidence["F"] = {
            "generations": {"first": g1, "retry": g2, "final": g3,
                            "publishFirst": gp1, "publishRetry": gp2},
            "lateCancelExecuted": late.get("executedNodeNames"),
            "missingErrorSource": (miss_errors[0].get("sourceName") if miss_errors else None),
            "wrongErrorSource": (wrong_errors[0].get("sourceName") if wrong_errors else None),
            "wrongErrorDescription": (wrong_errors[0].get("description") if wrong_errors else None),
            "midCancelledExecuted": mid.get("executedNodeNames"),
            "midInterruptLatencySeconds": interrupt_latency,
        }
        return result

    # ------------------------------------------------------------- export race ---

    def scenario_g_export_race(self) -> dict:
        doc = self.copy_sqlite_doc("G-race", "flagship")
        doc_dir = doc.parent
        env = _cli_env()
        proc = subprocess.run([self.cli, "refresh", str(doc), "--json"],
                              capture_output=True, text=True, env=env, timeout=60)
        self.check("G.g1RefreshExit", proc.returncode == 0,
                   live.sanitize(proc.stderr or proc.stdout)[:300])
        g1_info = json.loads(proc.stdout)
        self.check("G.g1Published", g1_info.get("ok") is True and g1_info.get("published") is True,
                   json.dumps(g1_info.get("error", {})))
        g1 = (g1_info.get("available") or {}).get("generation")
        self.check("G.g1Token", isinstance(g1, str) and bool(g1), f"g1 {g1}")

        # Make G2 distinguishable (+1000 cents on posting 1) and slow enough to
        # overlap deterministically with exports: replace the postings table by
        # a view whose join materializes a bounded recursive CTE first.
        import sqlite3
        postings_path = doc_dir / "payroll-postings.sqlite3"
        connection = sqlite3.connect(str(postings_path))
        try:
            with connection:
                connection.execute("ALTER TABLE PayrollPostings RENAME TO _PayrollPostingsBase")
                connection.execute(
                    "UPDATE _PayrollPostingsBase SET GrossCents = GrossCents + 1000, "
                    "GrossAmount = CAST(GrossCents + 1000 AS REAL) / 100.0 WHERE PostingId = 1")
                connection.execute(
                    "CREATE VIEW PayrollPostings AS "
                    "SELECT p.PostingId, p.EmployeeId, p.PayPeriod, p.GrossCents, p.GrossAmount "
                    "FROM _PayrollPostingsBase p "
                    "JOIN (WITH RECURSIVE c(z) AS (SELECT 1 UNION ALL SELECT z+1 FROM c WHERE z < 30000000) "
                    "SELECT count(*) AS z FROM c) s ON s.z > 0")
        finally:
            connection.close()
        expected_g1 = self.expected["flagship"]
        g1_grand = expected_g1["summary"]["grandTotalCents"]
        g2_grand = g1_grand + 1000

        g2_proc = subprocess.Popen([self.cli, "refresh", str(doc), "--json"],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, env=env)
        try:
            # The slow source view keeps G2 in its source statement while we read G1.
            time.sleep(0.15)
            self.check("G.g2BuildingWhenReadStarts", g2_proc.poll() is None,
                       "G2 refresh finished before the export race began")

            race_dir = self.unique_dir("G-race-export")
            csv_path = race_dir / "g1.csv"
            export_csv = subprocess.run(
                [self.cli, "export", str(doc), "--format", "csv",
                 "--generation", g1, "--out", str(csv_path)],
                capture_output=True, text=True, env=env, timeout=60)
            self.check("G.csvWhileG2BuildingExit", export_csv.returncode == 0,
                       live.sanitize(export_csv.stderr or export_csv.stdout)[:300])
            self.check("G.csvExists", csv_path.exists() and csv_path.stat().st_size > 0,
                       "pinned CSV was not written")
            csv_text = csv_path.read_text(encoding="utf-8")
            reader = list(csv.reader(io.StringIO(csv_text)))
            self.check("G.csvRowCount", len(reader) == self.flagship_rows + 1,
                       f"observed {len(reader) - 1} rows")
            desc = subprocess.run([self.cli, "describe", str(doc), "--json"],
                                  capture_output=True, text=True, env=env, timeout=60)
            desc_payload = json.loads(desc.stdout)
            header = reader[0]
            header_index = {h: i for i, h in enumerate(header)}
            columns = [c for c in desc_payload["columns"] if c["key"] in header]
            csv_rows = []
            for row in reader[1:]:
                values = []
                for column in columns:
                    text = row[header_index[column["key"]]]
                    if text == "":
                        values.append(None)
                    elif column["type"] == "Integer":
                        values.append(int(text))
                    else:
                        values.append(text)
                csv_rows.append(values)
            csv_payload = {"columns": columns, "rows": csv_rows, "rowCount": len(csv_rows)}
            self.verify_rows("G.g1Csv", csv_payload,
                             expected_g1["nodes"]["PayrollAllocation"],
                             _domain(self.scale, "flagship-base.PayrollAllocation"),
                             oracle.ALLOCATION_COLS, "allocation")
            gross_idx = next(i for i, column in enumerate(columns) if column["key"] == "gross_cents")
            csv_sum = sum(int(row[gross_idx]) for row in csv_rows)
            self.check("G.g1CsvTotal", csv_sum == g1_grand,
                       f"observed {csv_sum} expected {g1_grand}")

            report_path = race_dir / "g1-report.json"
            export_report = subprocess.run(
                [self.cli, "export", str(doc), "--format", "json-report",
                 "--generation", g1, "--out", str(report_path)],
                capture_output=True, text=True, env=env, timeout=60)
            self.check("G.reportWhileG2BuildingExit", export_report.returncode == 0,
                       live.sanitize(export_report.stderr or export_report.stdout)[:300])
            report_text = report_path.read_text(encoding="utf-8")
            self.check("G.reportShowsG1", str(g1_grand) in report_text and str(g2_grand) not in report_text,
                       "pinned report did not show G1 total")
            unpinned = subprocess.run([self.cli, "result", str(doc), "--format", "json"],
                                      capture_output=True, text=True, env=env, timeout=60)
            self.check("G.cachedStillG1", unpinned.returncode == 0,
                       live.sanitize(unpinned.stderr or unpinned.stdout)[:300])
            unpinned_payload = json.loads(unpinned.stdout)
            unpinned_cols = [c["key"] for c in unpinned_payload["columns"]]
            unpinned_sum = sum(int(row[unpinned_cols.index("gross_cents")])
                               for row in unpinned_payload["rows"])
            self.check("G.cachedG1Total",
                       unpinned_payload.get("rowCount") == self.flagship_rows and unpinned_sum == g1_grand,
                       f"cached result while G2 built returned rows "
                       f"{unpinned_payload.get('rowCount')} sum {unpinned_sum} expected {g1_grand}")
            pdf_path = race_dir / "g1.pdf"
            export_pdf = subprocess.run(
                [self.cli, "export", str(doc), "--format", "pdf",
                 "--generation", g1, "--out", str(pdf_path)],
                capture_output=True, text=True, env=env, timeout=60)
            self.check("G.pdfWhileG2BuildingExit", export_pdf.returncode == 0,
                       live.sanitize(export_pdf.stderr or export_pdf.stdout)[:300])
            self.check("G.pdfWhileG2BuildingWritten",
                       pdf_path.exists() and pdf_path.stat().st_size > 10000
                       and pdf_path.read_bytes().count(b"/Type /Page") >= 1,
                       "pinned PDF export was not a valid paged report")
            self.check("G.g2StillBuildingAfterExports", g2_proc.poll() is None,
                       "G2 finished before the pinned exports completed; race window too short")
        finally:
            try:
                g2_stdout, g2_stderr = g2_proc.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                g2_proc.kill()
                g2_stdout, g2_stderr = g2_proc.communicate()
        self.check("G.g2Exit", g2_proc.returncode == 0,
                   live.sanitize((g2_stderr or g2_stdout or '')[:300]))
        g2_info = json.loads(g2_stdout)
        self.check("G.g2Published", g2_info.get("ok") is True and g2_info.get("published") is True,
                   json.dumps(g2_info.get("error", {})))
        g2 = (g2_info.get("available") or {}).get("generation")
        self.check("G.g2NewGeneration", isinstance(g2, str) and bool(g2) and g2 != g1,
                   f"g1 {g1} g2 {g2}")
        after_result = subprocess.run(
            [self.cli, "result", str(doc), "--format", "json"],
            capture_output=True, text=True, env=env, timeout=60)
        self.check("G.currentAfterG2Exit", after_result.returncode == 0,
                   live.sanitize(after_result.stderr or after_result.stdout)[:300])
        current = json.loads(after_result.stdout)
        cols = [c["key"] for c in current["columns"]]
        current_sum = sum(int(row[cols.index("gross_cents")]) for row in current["rows"])
        self.check("G.currentShowsG2",
                   current.get("rowCount") == self.flagship_rows and current_sum == g2_grand,
                   f"rows {current.get('rowCount')} sum {current_sum} expected {g2_grand}")
        pinned_after = subprocess.run(
            [self.cli, "result", str(doc), "--generation", g1, "--format", "json"],
            capture_output=True, text=True, env=env, timeout=60)
        if pinned_after.returncode == 0:
            pinned_payload = json.loads(pinned_after.stdout)
            pinned_cols = [c["key"] for c in pinned_payload["columns"]]
            pinned_sum = sum(int(row[pinned_cols.index("gross_cents")])
                             for row in pinned_payload["rows"])
            self.check("G.pinnedG1StillG1", pinned_sum == g1_grand,
                       f"pinned read returned {pinned_sum} expected {g1_grand}")
            pinned_evidence = "retained with exact G1 content"
        else:
            combined = pinned_after.stdout + "\n" + pinned_after.stderr
            code = None
            for candidate in ("E_GENERATION", "E_STALE"):
                if candidate in combined:
                    code = candidate
                    break
            self.check("G.pinnedG1ExplicitOrRetained",
                       code is not None,
                       f"pinned read failed without an explicit generation error: "
                       f"{live.sanitize(combined)[:200]}")
            pinned_evidence = f"explicit {code}"
        self.evidence["G"] = {
            "g1": g1, "g2": g2, "g1GrandCents": g1_grand, "g2GrandCents": g2_grand,
            "g1CsvRows": len(csv_rows), "g1ReportShowsG1": True,
            "g2OverlappedExports": True, "pinnedG1AfterG2": pinned_evidence,
        }
        return True

    # ------------------------------------------------------------------ runner ---

    def run(self, only: str | None = None) -> dict:
        scenario_keys = ["A", "B", "C", "D", "E", "F", "G"]
        if only is not None and only.upper() not in scenario_keys:
            raise HarnessError(f"unknown scenario {only!r}; choose one of {', '.join(scenario_keys)}")
        scenarios = [
            ("A", self.scenario_a_identity),
            ("B", self.scenario_b_timing_reversal),
            ("C", self.scenario_c_overlap),
            ("D", self.scenario_d_swapped_bindings),
            ("E", self.scenario_e_same_endpoint_dbs),
            ("F", self.scenario_f_cancel_retry),
            ("G", self.scenario_g_export_race),
        ]
        status = {}
        for key, function in scenarios:
            if only and key.lower() != only.lower():
                continue
            start = time.time()
            try:
                function()
                status[key] = "PASS"
            except HarnessError as exc:
                status[key] = "FAIL"
                self.checks.append({"name": f"{key}.scenario", "ok": False,
                                    "detail": self.sanitize(str(exc))})
            except Exception as exc:  # noqa: BLE001
                status[key] = "ERROR"
                self.checks.append({"name": f"{key}.scenario", "ok": False,
                                    "detail": self.sanitize(f"{type(exc).__name__}: {exc}")})
            print(f"[harness] {key}: {status[key]} ({time.time() - start:.2f}s)", flush=True)
        report = {
            "ok": all(value == "PASS" for value in status.values()),
            "scale": self.scale,
            "scenarios": status,
            "checks": self.checks,
            "evidence": self.evidence,
            "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        return report


def run_harness(state_dir: Path, scale: str, cli: str, docker: str, only: str | None = None) -> dict:
    del docker
    harness = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-lab-harness"
    if not harness.exists():
        raise HarnessError(f"native harness missing: {harness}; run TestDatabase/payroll/build-tools.sh harness")
    if not cli:
        cli = str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad")
    credentials_path = state_dir / "credentials.json"
    if not credentials_path.exists():
        raise HarnessError("live lab state is missing; run payroll-lab.sh up and seed first")
    runner = HarnessRunner(state_dir, scale, cli, harness)
    try:
        report = runner.run(only=only)
    finally:
        runner.close()
    if not report["ok"]:
        failures = [c for c in report["checks"] if not c["ok"]]
        # Persist the failure report before returning so the caller can inspect it.
        (state_dir / f"harness-report-{scale}.json").write_text(
            json.dumps(report, indent="\t") + "\n", encoding="utf-8")
        raise HarnessError("harness failed: " + (failures[0]["name"] if failures else "unknown")
                           + ": " + (failures[0]["detail"] if failures else ""))
    (state_dir / f"harness-report-{scale}.json").write_text(
        json.dumps(report, indent="\t") + "\n", encoding="utf-8")
    return report


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Payroll lab credential/timing/publication harness")
    parser.add_argument("command", choices=["run"])
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--scale", choices=sorted(recipe.SCALES), default="small")
    parser.add_argument("--docker", default="docker")
    parser.add_argument("--cli", default=str(live.repo_root() / "Mac" / "build" / "mad-cli" / "mad"))
    parser.add_argument("--only", default=None, help="run one scenario letter (A-G)")
    args = parser.parse_args(argv)
    state_dir = Path(args.state).resolve()
    try:
        report = run_harness(state_dir, args.scale, args.cli, args.docker, only=args.only)
    except HarnessError as error:
        print(f"error: {live.sanitize(str(error))}", file=sys.stderr)
        return 1
    summary = {
        "ok": report["ok"],
        "scale": report["scale"],
        "scenarios": report["scenarios"],
        "checks": len(report["checks"]),
        "report": str(state_dir / f"harness-report-{args.scale}.json"),
    }
    print(json.dumps(summary, indent="\t"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
