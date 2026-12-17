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


class HarnessError(RuntimeError):
    pass


_BOOL_KEYS = {"success", "cancelled", "pending", "didRefresh", "hasResult",
              "started", "finished", "ok", "identityEnabled", "cancelledBeforeCommit",
              "lateCancellationIgnored", "timingAvailable", "fullRefresh",
              "alreadyCancelled", "hasNodeResults"}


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


def validate_k_late_gate_events(events: list[dict]) -> tuple[bool, str]:
    """Validate the K late-credential gate ordering, identity and release reason.

    Returns (ok, detail) without raising so negative controls can exercise the
    detector.  The event log order must match monotonic timestamps; the release
    event for B must appear in the log before A's gate-exit.
    """
    def find(event_type: str, **criteria) -> list[dict]:
        return [e for e in events if e.get("event") == event_type
                and all(e.get(k) == v for k, v in criteria.items())]

    enters = find("gate-enter", alias="a_late", point="credential")
    exits = find("gate-exit", alias="a_late", point="credential")
    b_starts = find("operation-start", alias="b_new")
    b_ends = find("operation-end", alias="b_new")
    a_starts = find("operation-start", alias="a_late")
    a_ends = find("operation-end", alias="a_late")
    counts = {"gate-enter": len(enters), "gate-exit": len(exits),
              "b-start": len(b_starts), "b-end": len(b_ends),
              "a-start": len(a_starts), "a-end": len(a_ends)}
    if any(value != 1 for value in counts.values()):
        return False, f"duplicate or missing lifecycle events: {counts}"
    enter, exit_ = enters[0], exits[0]
    b_start, b_end = b_starts[0], b_ends[0]
    a_start, a_end = a_starts[0], a_ends[0]
    try:
        a_start_idx = events.index(a_start)
        enter_idx = events.index(enter)
        b_start_idx = events.index(b_start)
        b_end_idx = events.index(b_end)
        exit_idx = events.index(exit_)
        a_end_idx = events.index(a_end)
    except ValueError as exc:
        return False, f"event identity lookup failed: {exc}"
    if not (a_start_idx < enter_idx < b_start_idx < b_end_idx < exit_idx < a_end_idx):
        return False, (f"file order aStart={a_start_idx} enter={enter_idx} bStart={b_start_idx} "
                       f"bEnd={b_end_idx} exit={exit_idx} aEnd={a_end_idx} "
                       f"(expected a_late start < enter < b_new start < b_new end < exit < a_late end)")
    gate_id = enter.get("gateId")
    if not isinstance(gate_id, str) or not gate_id.strip() or gate_id != exit_.get("gateId"):
        return False, f"missing or mismatched gateId enter={gate_id!r} exit={exit_.get('gateId')!r}"
    if exit_.get("timedOut") is not False:
        return False, f"timedOut={exit_.get('timedOut')!r} expected false"
    reason = exit_.get("releaseReason")
    if reason != "releaseOnEvent":
        return False, f"releaseReason={reason!r} expected 'releaseOnEvent'"
    if exit_.get("releaseEvent") != "operation-end" or exit_.get("releaseEventAlias") != "b_new":
        return False, (f"release event={exit_.get('releaseEvent')!r}/"
                       f"{exit_.get('releaseEventAlias')!r} expected operation-end/b_new")
    if exit_.get("cancelIssued") is not True:
        return False, f"cancelIssued={exit_.get('cancelIssued')!r} expected true"
    try:
        t_enter = float(enter["ts"])
        t_b_end = float(b_end["ts"])
        t_exit = float(exit_["ts"])
        t_release = float(exit_["releaseEventTs"])
        elapsed_ms = float(exit_["elapsedMs"])
    except (KeyError, TypeError, ValueError) as exc:
        return False, f"missing or non-numeric monotonic timing: {exc}"
    if not (t_enter <= t_b_end <= t_exit):
        return False, f"non-monotonic timestamps enter={t_enter} bEnd={t_b_end} exit={t_exit}"
    if abs(t_release - t_b_end) > 1e-6:
        return False, f"releaseEventTs={t_release} does not match b_new operation-end ts={t_b_end}"
    delta_ms = (t_exit - t_enter) * 1000.0
    if elapsed_ms < 0 or elapsed_ms > delta_ms + 5.0:
        return False, f"elapsedMs={elapsed_ms:.3f} inconsistent with monotonic delta={delta_ms:.3f}"
    return True, (f"gate {enter.get('gateId')}: enter[{enter_idx}] ts={t_enter:.6f} < "
                  f"b_new-end[{b_end_idx}] ts={t_b_end:.6f} < exit[{exit_idx}] ts={t_exit:.6f}, "
                  f"reason={reason}, elapsedMs={elapsed_ms:.3f}")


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
                     identity: bool = True, watchdog: int = 180,
                     triggers: list[dict] | None = None,
                     queue_concurrency: int | None = None) -> dict:
        files = self.write_scenario_files(name, documents, operations, identity=identity,
                                          watchdog=watchdog, triggers=triggers,
                                          queue_concurrency=queue_concurrency)
        try:
            proc = subprocess.run([str(self.harness), str(files["scenario_path"])],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  text=True, timeout=watchdog + 30)
        except subprocess.TimeoutExpired:
            raise HarnessError(f"harness scenario {name} timed out")
        if proc.returncode != 0:
            raise HarnessError(f"harness scenario {name} exited {proc.returncode}: "
                               f"{live.sanitize((proc.stderr or proc.stdout or '')[:500])}")
        if not files["output_path"].exists() or not files["events_path"].exists():
            raise HarnessError(f"harness scenario {name} produced no output")
        files["stdout"] = proc.stdout or ""
        files["stderr"] = proc.stderr or ""
        return self.parse_scenario_output(
            files,
            files["output_path"].read_text(encoding="utf-8"),
            files["events_path"].read_text(encoding="utf-8"))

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
        # A backend session id is local to its server (two PostgreSQL
        # containers can both report pid 52); compare sessions within the same
        # endpoint/database, not across unrelated servers.
        session_keys = {(i["driver"], i["port"], i["database"], i["session"]) for i in identities}
        self.check(f"{label}.sessionsDistinct",
                   len(session_keys) == len(identities),
                   f"sessions {[(i['database'], i['session']) for i in identities]}")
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

    def _sample_maker(self) -> Path:
        maker = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-sample-maker"
        if not maker.exists():
            raise HarnessError(f"native sample maker missing: {maker}; run build-tools.sh maker")
        return maker

    def build_single_document(self, name: str, source: dict, table: str, fields: list[str],
                              output_name: str, title: str | None = None) -> Path:
        directory = self.unique_dir(name)
        source = dict(source)
        if source.get("driver") == "sqlite3" and source.get("file"):
            source_file = Path(source["file"])
            local_file = directory / source_file.name
            if source_file.resolve() != local_file.resolve():
                shutil.copyfile(source_file, local_file)
            source["file"] = str(local_file)
        config_path = directory / "single-config.json"
        config = {
            "mode": "sqlite" if source.get("driver") == "sqlite3" else "live",
            "variant": "base", "scale": self.scale, "outputName": output_name,
            "source": source, "table": table, "fields": fields,
            "title": title or table, "subtitle": "Payroll lab single-query document",
            "queryName": title or table,
        }
        _private_write(config_path, config)
        try:
            proc = subprocess.run(
                [str(self._sample_maker()), str(directory), str(config_path), "single", "base"],
                capture_output=True, text=True, timeout=120)
        finally:
            config_path.unlink(missing_ok=True)
        if proc.returncode != 0:
            raise HarnessError(f"single document maker failed for {name}: "
                               f"{live.sanitize((proc.stderr or proc.stdout or '')[:500])}")
        doc = directory / output_name
        if not doc.exists():
            raise HarnessError(f"single document maker wrote no document: {doc}")
        return doc

    def build_ordinary_postings_doc(self, name: str, slow_view: bool = False,
                                    sleep_iterations: int = 5000000) -> Path:
        source_sqlite = self.state / "sqlite" / self.scale / "base" / "postings.sqlite3"
        if not source_sqlite.exists():
            source_sqlite = self.state / "samples" / "sqlite" / "payroll-postings.sqlite3"
        if not source_sqlite.exists():
            raise HarnessError(f"postings SQLite fixture missing: {source_sqlite}")
        doc = self.build_single_document(
            name,
            {"driver": "sqlite3", "file": str(source_sqlite)},
            "PayrollPostings",
            ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"],
            "Ordinary Postings.mad", title="Ordinary payroll postings")
        if slow_view:
            postings = doc.parent / source_sqlite.name
            conn = sqlite3.connect(str(postings))
            try:
                with conn:
                    conn.execute("ALTER TABLE PayrollPostings RENAME TO _PayrollPostingsBase")
                    iterations = int(sleep_iterations)
                    conn.execute(
                        "CREATE VIEW PayrollPostings AS "
                        "SELECT p.PostingId, p.EmployeeId, p.PayPeriod, p.GrossCents, p.GrossAmount "
                        "FROM _PayrollPostingsBase p "
                        f"JOIN (WITH RECURSIVE c(z) AS (SELECT 1 UNION ALL SELECT z+1 FROM c WHERE z < {iterations}) "
                        "SELECT count(*) AS z FROM c) s ON s.z > 0")
            finally:
                conn.close()
        return doc

    def _project_flexible(self, payload: dict, expected_columns: list[str]) -> list[tuple]:
        columns = payload.get("columns") or []
        names = [c.get("name") or "" for c in columns]
        if all(name in names for name in expected_columns):
            return [tuple(row) for row in []] if False else samples._project_rows(payload, expected_columns)
        index = []
        for expected in expected_columns:
            matches = []
            for i, column in enumerate(columns):
                name = (column.get("name") or "").replace('"', "")
                key = (column.get("key") or "").replace('"', "")
                if (name == expected or name.endswith("." + expected)
                        or name.split(".")[-1] == expected
                        or key == expected or key.endswith("." + expected)
                        or key.split(".")[-1] == expected):
                    matches.append(i)
            matches = sorted(set(matches))
            if len(matches) != 1:
                raise HarnessError(
                    f"cannot resolve expected column {expected!r} uniquely in {names!r} / "
                    f"{[c.get('key') for c in columns]!r}")
            index.append(matches[0])
        projected = []
        for raw in payload.get("rows") or []:
            values = []
            for col_index in index:
                column = columns[col_index]
                value = raw[col_index]
                kind = column.get("type")
                if value is None:
                    values.append(None)
                elif kind == "Integer":
                    if not isinstance(value, int) or isinstance(value, bool):
                        raise HarnessError(f"column {column.get('name')} is not an Integer: {value!r}")
                    values.append(value)
                elif kind in ("Number", "Numeric", "Decimal"):
                    if not isinstance(value, str):
                        raise HarnessError(f"column {column.get('name')} is not a decimal string: {value!r}")
                    match = re.fullmatch(r"(-?(?:0|[1-9]\d*))(?:\.(\d+))?", value)
                    if not match:
                        raise HarnessError(f"column {column.get('name')} is not a decimal: {value!r}")
                    fraction = match.group(2) or ""
                    if len(fraction) > 2:
                        raise HarnessError(
                            f"column {column.get('name')} has more than 2 decimal digits: {value!r}")
                    values.append(f"{match.group(1)}.{fraction.ljust(2, '0')}")
                else:
                    if not isinstance(value, str):
                        raise HarnessError(f"column {column.get('name')} is not a string: {value!r}")
                    values.append(value)
            projected.append(tuple(values))
        return projected

    @staticmethod
    def _sort_rows(rows: list[tuple], kind: str) -> list[tuple]:
        def optional(value):
            return (1, 0) if value is None else (0, value)
        if kind in ("allocation", "control", "budget_detail", "control_report"):
            return samples._sort_projected(rows, [], kind)
        if kind == "posting":
            return sorted(rows, key=lambda row: (row[0], row[1]))
        if kind == "employee":
            return sorted(rows, key=lambda row: row[0])
        if kind == "assignment":
            return sorted(rows, key=lambda row: (row[0], row[1]))
        if kind == "center":
            return sorted(rows, key=lambda row: row[0])
        if kind == "staff":
            return sorted(rows, key=lambda row: (row[0], optional(row[6])))
        if kind == "rsd":
            return sorted(rows, key=lambda row: (row[0], optional(row[3])))
        raise HarnessError(f"unknown sort kind {kind}")

    def verify_flexible_rows(self, label: str, payload: dict, expected_entry: dict,
                             domain: str, columns: list[str], sort_kind: str) -> list[tuple]:
        self.check(f"{label}.rowCount", payload.get("rowCount") == expected_entry["rows"],
                   f"observed {payload.get('rowCount')} expected {expected_entry['rows']}")
        projected = self._project_flexible(payload, columns)
        if sort_kind in ("allocation", "control", "budget_detail", "control_report"):
            ordered = samples._sort_projected(projected, columns, sort_kind)
        else:
            ordered = self._sort_rows(projected, sort_kind)
        digest = samples._entry_digest(columns, ordered, domain)
        self.check(f"{label}.contentDigest", digest == expected_entry["digest"],
                   f"observed {digest} expected {expected_entry['digest']}")
        return projected

    def write_scenario_files(self, name: str, documents: dict, operations: list[dict],
                             identity: bool = True, watchdog: int = 180,
                             triggers: list[dict] | None = None,
                             queue_concurrency: int | None = None) -> dict:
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
        if triggers:
            scenario["triggers"] = triggers
        if queue_concurrency is not None:
            scenario["queueConcurrency"] = queue_concurrency
        _private_write(scenario_path, scenario)
        return {"dir": directory, "scenario_path": scenario_path,
                "events_path": events_path, "output_path": output_path,
                "name": name, "watchdog": watchdog}

    def parse_scenario_output(self, files: dict, output_text: str, events_text: str) -> dict:
        self.assert_no_secrets(output_text + events_text, files["name"])
        output = _normalize(json.loads(output_text))
        events = [_normalize(json.loads(line)) for line in events_text.splitlines() if line.strip()]
        result = {"output": output, "events": events, "dir": files["dir"],
                  "events_path": files["events_path"], "output_path": files["output_path"]}
        for key in ("stdout", "stderr"):
            if key in files:
                result[key] = live.sanitize(files[key])
        return result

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
             "hold": {"point": "credential", "cancelWhileHeld": True}},
            {"alias": "missing", "documentAlias": "doc",
             "credentialsByQueryIdentifier": missing_creds, "after": "late_cancel"},
            {"alias": "wrong", "documentAlias": "doc",
             "credentialsByQueryIdentifier": wrong_creds, "after": "missing"},
            {"alias": "retry", "documentAlias": "doc", "credentialsByQueryIdentifier": creds,
             "after": "wrong", "rowsPath": str(rows_retry)},
            {"alias": "slow_first", "documentAlias": "slow", "after": "retry",
             "rowsPath": str(slow_rows_first)},
            {"alias": "mid_fetch_cancel", "documentAlias": "slow",
             "after": "slow_first"},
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
        result = self.run_scenario(
            "F-cancel-retry", documents, operations,
            triggers=[{
                "id": "mid-fetch-cancel",
                "when": {"event": "execute-start", "alias": "mid_fetch_cancel",
                         "nodeName": "Payroll postings"},
                "action": "cancel", "target": "mid_fetch_cancel",
            }])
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

    # ----------------------------------------------------- live overlap and slow views ---

    def _pg_clients(self) -> live.LiveClients:
        return live.LiveClients(live.Docker(), self.credentials)

    def create_pg_slow_view(self, target_name: str, view_name: str,
                            sleep_seconds: float) -> dict:
        target = self.targets[target_name]
        database = target["database"]
        if not live.IDENTIFIER_RE.match(database) or not live.IDENTIFIER_RE.match(view_name):
            raise HarnessError("unsafe lab slow-view identifiers")
        role = target["username"]
        if not live.IDENTIFIER_RE.match(role):
            raise HarnessError("unsafe lab slow-view role")
        clients = self._pg_clients()
        server = "B" if int(target["port"]) == self.pg_b_port else "A"
        runner = clients.psql_b if server == "B" else clients.psql
        runner(f'DROP VIEW IF EXISTS public."{view_name}";', database)
        runner(
            f'CREATE VIEW public."{view_name}" AS '
            f'SELECT c."CostCenterId", c."CenterName", c."RegionId", c."RegionName" '
            f'FROM public."CostCenter" c '
            f'CROSS JOIN (SELECT pg_sleep({float(sleep_seconds):.3f})) AS delay_row;',
            database)
        runner(f'GRANT SELECT ON public."{view_name}" TO "{role}";', database)
        return {"server": server, "database": database, "view": view_name,
                "role": role, "sleepSeconds": sleep_seconds}

    def drop_pg_slow_view(self, info: dict | None) -> None:
        if not info:
            return
        target = self.targets["alt_centers"]
        clients = self._pg_clients()
        runner = clients.psql_b if info.get("server") == "B" else clients.psql
        runner(f'DROP VIEW IF EXISTS public."{info["view"]}";', info["database"], check=False)

    def build_single_live_centers_doc(self, name: str, target_name: str, view_name: str,
                                      sleep_seconds: float) -> tuple[Path, dict]:
        info = self.create_pg_slow_view(target_name, view_name, sleep_seconds)
        target = self.targets[target_name]
        source = {
            "driver": target["driver"], "host": target["host"], "port": int(target["port"]),
            "database": target["database"], "username": target["username"],
            "password": target["password"],
        }
        doc = self.build_single_document(
            name, source, view_name,
            ["CostCenterId", "CenterName", "RegionId", "RegionName"],
            "Slow Centers.mad", title="Slow cost centers")
        return doc, info

    def live_single_query_plan(self, doc: Path, target: dict) -> tuple[dict, list[dict]]:
        leaves = self.inspect_leaves(doc)
        if len(leaves) != 1:
            raise HarnessError(f"single live document {doc.name} has {len(leaves)} leaves")
        query = leaves[0]
        query_id = int(query["id"])
        name = query.get("name") or "Cost centers"
        password = target["password"]
        if password:
            live.SECRETS.add(password)
        credentials = {str(query_id): {"username": target["username"], "password": password}}
        expected = [{
            "id": 0, "queryId": query_id, "name": name, "driver": target["driver"],
            "username": target["username"], "password": password,
            "database": target["database"], "port": int(target["port"]),
            "role": target["role"],
        }]
        return credentials, expected

    def _verify_centers_rows(self, label: str, rows_path: Path) -> None:
        payload = json.loads(rows_path.read_text(encoding="utf-8"))
        entry = self.expected["flagship"]["nodes"]["CostCenter"]
        self.verify_flexible_rows(label, payload, entry,
                                  _domain(self.scale, "flagship-base.CostCenter"),
                                  oracle.CENTER_COLS, "center")

    def scenario_j_live_overlap(self) -> dict:
        exports = self.unique_dir("J-live-overlap-exports")
        slow_info = None
        try:
            slow_doc, slow_info = self.build_single_live_centers_doc(
                "J-slow", "alt_centers", "mad_payroll_slow_centers", 2.0)
            target_slow = self.targets["alt_centers"]
            slow_creds, slow_leaves = self.live_single_query_plan(slow_doc, target_slow)

            # Order A: flagship finishes first while the slow live fetch is in flight.
            fast_a = self.copy_live_doc("J-fastA", "flagship", "base")
            fast_a_creds, fast_a_leaves = self.live_query_plan(fast_a, "base")
            slow_rows_a = slow_doc.parent / "rows-a.json"
            fast_rows_a = fast_a.parent / "rows-a.json"
            ops_a = [
                {"alias": "slow", "documentAlias": "slowDoc",
                 "credentialsByQueryIdentifier": slow_creds,
                 "rowsPath": str(slow_rows_a),
                 "exports": [{"format": "csv", "path": str(exports / "order-a-slow.csv")}],
                 "hold": {"point": "execute-end",
                          "releaseOnEvent": {"event": "operation-end", "alias": "fast"}}},
                {"alias": "fast", "documentAlias": "fastDoc",
                 "credentialsByQueryIdentifier": fast_a_creds,
                 "rowsPath": str(fast_rows_a),
                 "exports": [{"format": "csv", "path": str(exports / "order-a-fast.csv")}],
                 "hold": {"point": "execute",
                          "releaseOnEvent": {"event": "execute-start", "alias": "slow"}}},
            ]
            result_a = self.run_scenario(
                "J-live-overlap-A",
                {
                    "slowDoc": {"path": str(slow_doc),
                                "cacheDirectory": str(slow_doc.parent / "cacheA"),
                                "transportMode": "prefer"},
                    "fastDoc": {"path": str(fast_a),
                                "cacheDirectory": str(fast_a.parent / "cacheA"),
                                "transportMode": "prefer"},
                },
                ops_a, identity=True, watchdog=180, queue_concurrency=2)
            ops_out_a = result_a["output"]["operations"]
            events_a = result_a["events"]
            slow_a = ops_out_a["slow"]
            fast_a_out = ops_out_a["fast"]
            self.check("J.A.slowSuccess", slow_a.get("success") is True,
                       json.dumps(slow_a.get("errors")))
            self.check("J.A.fastSuccess", fast_a_out.get("success") is True,
                       json.dumps(fast_a_out.get("errors")))
            self._verify_centers_rows("J.A.slowRows", slow_rows_a)
            self._verify_flagship_rows("J.A.fastRows", fast_rows_a)
            identities_a_fast = self.assert_identities(
                "J.A.fast", events_a, "fast", fast_a_leaves, max_identities=4)
            identities_a_slow = self.assert_identities(
                "J.A.slow", events_a, "slow", slow_leaves, max_identities=1)
            self.check("J.A.distinctSlowPrincipal",
                       identities_a_slow[0]["principal"].split("@")[0]
                       not in {i["principal"].split("@")[0] for i in identities_a_fast},
                       f"slow {identities_a_slow[0]} fast {identities_a_fast}")
            self.check("J.A.noCrossIdentity",
                       all(e.get("alias") == "slow" for e in self.identity_events(events_a, "slow"))
                       and all(e.get("alias") == "fast" for e in self.identity_events(events_a, "fast"))
                       and len(self.identity_events(events_a, "slow")) == 1
                       and len(self.identity_events(events_a, "fast")) == 4,
                       "identity attribution leaked between documents")
            slow_exec_a = self._find_event(events_a, "execute-start", alias="slow")
            fast_exec_a = self._find_event(events_a, "execute-start", alias="fast")
            fast_gate_enter_a = self._find_event(events_a, "gate-enter", alias="fast",
                                                 point="execute")
            fast_gate_exit_a = self._find_event(events_a, "gate-exit", alias="fast",
                                                point="execute")
            fast_end_a = self._find_event(events_a, "operation-end", alias="fast")
            slow_fetch_a = self._find_event(events_a, "execute-fetch-return", alias="slow")
            slow_end_a = self._find_event(events_a, "operation-end", alias="slow")
            self.check("J.A.overlapEventsPresent",
                       len(slow_exec_a) == 1 and len(fast_exec_a) >= 1
                       and len(fast_gate_enter_a) == 1 and len(fast_gate_exit_a) == 1
                       and len(fast_end_a) == 1 and len(slow_fetch_a) == 1
                       and len(slow_end_a) == 1,
                       "overlap events missing")
            if slow_exec_a and fast_exec_a and fast_gate_exit_a and fast_end_a and slow_fetch_a:
                self.check("J.A.fastStartedDuringSlowFetch",
                           events_a.index(slow_exec_a[0]) < events_a.index(fast_gate_exit_a[0])
                           < events_a.index(fast_exec_a[0]),
                           "fast did not wait for the slow fetch to start")
                self.check("J.A.fastFinishedWhileSlowFetchInFlight",
                           events_a.index(fast_end_a[0]) < events_a.index(slow_fetch_a[0])
                           and fast_end_a[0]["ts"] < slow_fetch_a[0]["ts"],
                           f"fast end {fast_end_a[0]['ts']} slow fetch return {slow_fetch_a[0]['ts']}")
                self.check("J.A.slowFinishedAfterFast",
                           events_a.index(fast_end_a[0]) < events_a.index(slow_end_a[0]),
                           "completion order was not fast then slow")
                self.evidence.setdefault("J", {})["orderA"] = {
                    "slowExecuteStart": slow_exec_a[0]["ts"],
                    "fastExecuteStart": fast_exec_a[0]["ts"],
                    "fastGateEnter": fast_gate_enter_a[0]["ts"],
                    "fastGateExit": fast_gate_exit_a[0]["ts"],
                    "fastOperationEnd": fast_end_a[0]["ts"],
                    "slowFetchReturn": slow_fetch_a[0]["ts"],
                    "slowOperationEnd": slow_end_a[0]["ts"],
                    "slowIdentity": self.summary_identities(identities_a_slow),
                    "fastIdentities": self.summary_identities(identities_a_fast),
                    "fastGeneration": (fast_a_out.get("publicationAfter") or {}).get("generation"),
                    "slowGeneration": (slow_a.get("publicationAfter") or {}).get("generation"),
                }
                self._verify_configured_exports(
                    "J.A.slow", slow_a,
                    self.expected["flagship"]["nodes"]["CostCenter"]["rows"])
                self._verify_configured_exports(
                    "J.A.fast", fast_a_out, self.flagship_rows,
                    expected_grand=self.flagship_grand)
            self.check("J.A.distinctDocuments",
                   (slow_a.get("publicationAfter") or {}).get("generation")
                   != (fast_a_out.get("publicationAfter") or {}).get("generation")
                   and (slow_a.get("publicationAfter") or {}).get("nodeResultCount") == 0
                   and (fast_a_out.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   "document publications were not distinct")

            # Order B: slow finishes first; fast fetches during the slow fetch then waits
            # at its publication commitment boundary until the slow operation ends.
            fast_b = self.copy_live_doc("J-fastB", "flagship", "base")
            fast_b_creds, fast_b_leaves = self.live_query_plan(fast_b, "base")
            slow_rows_b = slow_doc.parent / "rows-b.json"
            fast_rows_b = fast_b.parent / "rows-b.json"
            ops_b = [
                {"alias": "slow", "documentAlias": "slowDoc",
                 "credentialsByQueryIdentifier": slow_creds,
                 "rowsPath": str(slow_rows_b),
                 "exports": [{"format": "csv", "path": str(exports / "order-b-slow.csv")}]},
                {"alias": "fast", "documentAlias": "fastDoc",
                 "credentialsByQueryIdentifier": fast_b_creds,
                 "rowsPath": str(fast_rows_b),
                 "exports": [{"format": "csv", "path": str(exports / "order-b-fast.csv")}],
                 "holds": [
                     {"point": "execute",
                      "releaseOnEvent": {"event": "execute-start", "alias": "slow"}},
                     {"point": "publish-before-commit",
                      "releaseOnEvent": {"event": "operation-end", "alias": "slow"}},
                 ]},
            ]
            result_b = self.run_scenario(
                "J-live-overlap-B",
                {
                    "slowDoc": {"path": str(slow_doc),
                                "cacheDirectory": str(slow_doc.parent / "cacheB"),
                                "transportMode": "prefer"},
                    "fastDoc": {"path": str(fast_b),
                                "cacheDirectory": str(fast_b.parent / "cacheB"),
                                "transportMode": "prefer"},
                },
                ops_b, identity=True, watchdog=180, queue_concurrency=2)
            ops_out_b = result_b["output"]["operations"]
            events_b = result_b["events"]
            slow_b = ops_out_b["slow"]
            fast_b_out = ops_out_b["fast"]
            self.check("J.B.slowSuccess", slow_b.get("success") is True,
                       json.dumps(slow_b.get("errors")))
            self.check("J.B.fastSuccess", fast_b_out.get("success") is True,
                       json.dumps(fast_b_out.get("errors")))
            self._verify_centers_rows("J.B.slowRows", slow_rows_b)
            self._verify_flagship_rows("J.B.fastRows", fast_rows_b)
            identities_b_fast = self.assert_identities(
                "J.B.fast", events_b, "fast", fast_b_leaves, max_identities=4)
            identities_b_slow = self.assert_identities(
                "J.B.slow", events_b, "slow", slow_leaves, max_identities=1)
            slow_exec_b = self._find_event(events_b, "execute-start", alias="slow")
            fast_exec_b = self._find_event(events_b, "execute-start", alias="fast")
            slow_fetch_b = self._find_event(events_b, "execute-fetch-return", alias="slow")
            slow_end_b = self._find_event(events_b, "operation-end", alias="slow")
            fast_gate_enter_b = self._find_event(events_b, "gate-enter", alias="fast",
                                                 point="publish-before-commit")
            fast_gate_exit_b = self._find_event(events_b, "gate-exit", alias="fast",
                                                point="publish-before-commit")
            fast_end_b = self._find_event(events_b, "operation-end", alias="fast")
            fast_last_fetch_b = [e for e in events_b if e.get("event") == "leaf-fetch-return"
                                 and e.get("alias") == "fast"]
            self.check("J.B.eventsPresent",
                       len(slow_exec_b) == 1 and len(fast_exec_b) >= 1
                       and len(slow_fetch_b) == 1 and len(slow_end_b) == 1
                       and len(fast_gate_enter_b) == 1 and len(fast_gate_exit_b) == 1
                       and len(fast_end_b) == 1 and len(fast_last_fetch_b) == 4,
                       "order-B overlap events missing")
            if slow_exec_b and fast_exec_b and slow_fetch_b and slow_end_b and fast_gate_enter_b and fast_end_b:
                self.check("J.B.actualOverlap",
                           events_b.index(slow_exec_b[0]) < events_b.index(fast_exec_b[0])
                           and events_b.index(fast_gate_enter_b[0]) < events_b.index(slow_fetch_b[0])
                           and events_b.index(fast_exec_b[0]) < events_b.index(slow_fetch_b[0]),
                           "fast live fetch did not overlap the slow live fetch")
                self.check("J.B.slowFinishedBeforeFast",
                           events_b.index(slow_end_b[0]) < events_b.index(fast_gate_exit_b[0])
                           < events_b.index(fast_end_b[0])
                           and slow_end_b[0]["ts"] < fast_end_b[0]["ts"],
                           "completion order was not slow then fast")
                self.evidence["J"]["orderB"] = {
                    "slowExecuteStart": slow_exec_b[0]["ts"],
                    "fastExecuteStart": fast_exec_b[0]["ts"],
                    "fastPublishGateEnter": fast_gate_enter_b[0]["ts"],
                    "fastPublishGateExit": fast_gate_exit_b[0]["ts"],
                    "slowFetchReturn": slow_fetch_b[0]["ts"],
                    "slowOperationEnd": slow_end_b[0]["ts"],
                    "fastOperationEnd": fast_end_b[0]["ts"],
                    "slowIdentity": self.summary_identities(identities_b_slow),
                    "fastIdentities": self.summary_identities(identities_b_fast),
                    "fastGeneration": (fast_b_out.get("publicationAfter") or {}).get("generation"),
                    "slowGeneration": (slow_b.get("publicationAfter") or {}).get("generation"),
                }
                self._verify_configured_exports(
                    "J.B.slow", slow_b,
                    self.expected["flagship"]["nodes"]["CostCenter"]["rows"])
                self._verify_configured_exports(
                    "J.B.fast", fast_b_out, self.flagship_rows,
                    expected_grand=self.flagship_grand)
            self.check("J.B.distinctDocuments",
                       (slow_b.get("publicationAfter") or {}).get("generation")
                       != (fast_b_out.get("publicationAfter") or {}).get("generation"),
                       "documents shared a generation token")
            self.evidence["J"]["slowView"] = slow_info
            self.evidence["J"]["cleanup"] = "slow view dropped after scenarios"
        finally:
            self.drop_pg_slow_view(slow_info)
        return {"ok": True}

    # --------------------------------------------------- publication races ---

    NODE_EXPECT = {
        "Payroll postings": ("PayrollPostings", "POSTING_COLS", "posting"),
        "Employee directory": ("EmployeeDirectory", "EMPLOYEE_COLS", "employee"),
        "Assignments": ("EmployeeAssignment", "ASSIGNMENT_COLS", "assignment"),
        "Cost centers": ("CostCenter", "CENTER_COLS", "center"),
        "Staff assignments": ("StaffAssignments", "STAFF_COLS", "staff"),
        "Regional staff directory": ("RegionalStaffDirectory", "RSD_COLS", "rsd"),
        "Fiscal periods": ("FiscalPeriods", None, "employee"),
    }

    def _cache_map(self, snapshot: dict) -> dict:
        return {entry["name"]: entry["bytes"] for entry in (snapshot or {}).get("files", [])}

    def _assert_cache_unchanged(self, label: str, before: dict, after: dict) -> None:
        before_map = self._cache_map(before)
        after_map = self._cache_map(after)
        self.check(f"{label}.cacheUnchanged", before_map == after_map,
                   f"added {sorted(set(after_map) - set(before_map))} "
                   f"removed {sorted(set(before_map) - set(after_map))}")

    def _verify_node_dumps(self, label: str, op: dict, domain_base: str) -> None:
        node_rows = op.get("nodeRows") or {}
        node_results = {entry["id"]: entry for entry in
                        (op.get("publicationAfter") or {}).get("nodeGenerations", [])}
        root_generation = (op.get("publicationAfter") or {}).get("generation")
        for name, (expected_key, columns_attr, sort_kind) in self.NODE_EXPECT.items():
            if name not in node_rows or columns_attr is None:
                continue
            entry = node_rows[name]
            path = Path(entry["path"])
            self.check(f"{label}.nodeDump.{name}.exists", path.exists(), str(path))
            payload = json.loads(path.read_text(encoding="utf-8"))
            expected_entry = self.expected["flagship"]["nodes"][expected_key]
            columns = getattr(oracle, columns_attr)
            domain = _domain(self.scale, f"flagship-base.{expected_key}")
            self.verify_flexible_rows(f"{label}.nodeDump.{name}", payload, expected_entry,
                                      domain, columns, sort_kind)
            node_id = int(entry["id"])
            snapshot = node_results.get(node_id)
            self.check(f"{label}.nodeDump.{name}.matchesNodeResult",
                       snapshot is not None and snapshot["rows"] == expected_entry["rows"]
                       and snapshot["generation"] == entry.get("generation"),
                       f"node snapshot {snapshot} dump {entry}")
            if snapshot is not None and root_generation:
                self.check(f"{label}.nodeTelemetry.{name}",
                           snapshot.get("telemetryGeneration") == root_generation,
                           f"telemetry generation {snapshot.get('telemetryGeneration')} "
                           f"root {root_generation}")

    def _verify_configured_exports(self, label: str, op: dict, expected_rows: int,
                                   expected_grand: int | None = None) -> None:
        exports = op.get("exports") or []
        if not exports:
            return
        for entry in exports:
            self.check(f"{label}.export.{entry.get('format')}.{Path(entry['path']).name}.ok",
                       entry.get("success") is True and Path(entry["path"]).exists(),
                       str(entry))
            path = Path(entry["path"])
            if entry.get("format") == "csv" and path.exists():
                rows = list(csv.reader(io.StringIO(path.read_text(encoding="utf-8"))))
                self.check(f"{label}.export.{path.name}.rows",
                           len(rows) - 1 == expected_rows,
                           f"observed {len(rows) - 1} expected {expected_rows}")
                if expected_grand is not None:
                    header = rows[0]
                    gross_index = None
                    for i, column in enumerate(header):
                        normalized = re.sub(r"[^a-z0-9]", "", column.lower())
                        if normalized in ("grosscents", "gross_cents".replace("_", "")):
                            gross_index = i
                            break
                    if gross_index is not None:
                        total = sum(int(row[gross_index]) for row in rows[1:] if row[gross_index] != "")
                        self.check(f"{label}.export.{path.name}.total", total == expected_grand,
                                   f"observed {total} expected {expected_grand}")

    def _verify_flagship_rows(self, label: str, rows_path: Path) -> None:
        payload = json.loads(rows_path.read_text(encoding="utf-8"))
        entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        self.verify_rows(label, payload, entry,
                         _domain(self.scale, "flagship-base.PayrollAllocation"),
                         oracle.ALLOCATION_COLS, "allocation")

    def _verify_ordinary_rows(self, label: str, rows_path: Path) -> None:
        payload = json.loads(rows_path.read_text(encoding="utf-8"))
        entry = self.expected["flagship"]["nodes"]["PayrollPostings"]
        self.verify_flexible_rows(label, payload, entry,
                                  _domain(self.scale, "flagship-base.PayrollPostings"),
                                  oracle.POSTING_COLS, "posting")

    def _assert_cancel_before_commit(self, label: str, op: dict, events: list[dict],
                                     prev_op: dict, composed: bool) -> None:
        self.check(f"{label}.notSuccess", op.get("success") is False,
                   json.dumps(op.get("errors")))
        self.check(f"{label}.cancelled", op.get("cancelled") is True, str(op.get("cancelled")))
        self.check(f"{label}.cancelledBeforeCommit", op.get("cancelledBeforeCommit") is True,
                   str(op.get("cancelledBeforeCommit")))
        self.check(f"{label}.lateIgnoredFalse", op.get("lateCancellationIgnored") is False,
                   str(op.get("lateCancellationIgnored")))
        errors = op.get("errors") or []
        self.check(f"{label}.oneCancellationError",
                   len(errors) == 1 and op.get("cancellationErrorCount") == 1
                   and errors[0].get("domain") == "com.everydayapps.operation.refresh"
                   and errors[0].get("code") == 6
                   and errors[0].get("errorCode") == "E_CANCELLED",
                   json.dumps(errors))
        self.check(f"{label}.observerOnce", op.get("finishObserverCount") == 1,
                   str(op.get("finishObserverCount")))
        alias = op.get("alias")
        ends = self._find_event(events, "operation-end", alias=alias)
        observers = self._find_event(events, "operation-finish-observer", alias=alias)
        cancels = self._find_event(events, "cancel-called", alias=alias)
        self.check(f"{label}.eventsOnce",
                   len(ends) == 1 and len(observers) == 1 and len(cancels) == 1,
                   f"ends={len(ends)} observers={len(observers)} cancels={len(cancels)}")
        if ends and observers and cancels:
            self.check(f"{label}.cleanupBeforeObserverAndEnd",
                       events.index(observers[0]) < events.index(ends[0])
                       and events.index(cancels[0]) < events.index(ends[0]),
                       "cleanup/cancel ordering")
            observer_files = {entry["name"]: entry["bytes"]
                              for entry in observers[0].get("cacheFiles", [])}
            self.check(f"{label}.observerCacheClean",
                       observer_files == self._cache_map(prev_op.get("cacheAfter") or {}),
                       f"observer files {sorted(observer_files)} prev "
                       f"{sorted(self._cache_map(prev_op.get('cacheAfter') or {}))}")
        self._assert_cache_unchanged(label, op.get("cacheBefore") or {},
                                     op.get("cacheAfter") or {})
        before = op.get("publicationBefore") or {}
        after = op.get("publicationAfter") or {}
        prev_after = prev_op.get("publicationAfter") or {}
        self.check(f"{label}.previousPreserved",
                   after.get("generation") == prev_after.get("generation") == before.get("generation")
                   and after.get("nodeResultCount") == before.get("nodeResultCount")
                   and after.get("nodeGenerations") == before.get("nodeGenerations")
                   and after.get("pending") is False,
                   f"before {before} after {after}")
        if composed:
            self.check(f"{label}.composedNodesPreserved",
                       after.get("nodeResultCount") == 6, f"after {after}")

    def _assert_publication_success(self, label: str, op: dict, events: list[dict],
                                    prev_gen: str, rows_path: Path,
                                    node_dump_required: bool, composed: bool,
                                    late_ignored: bool = False,
                                    row_verifier=None) -> None:
        self.check(f"{label}.success", op.get("success") is True,
                   json.dumps(op.get("errors")))
        self.check(f"{label}.notCancelled", op.get("cancelled") is False,
                   str(op.get("cancelled")))
        self.check(f"{label}.lateIgnored",
                   op.get("lateCancellationIgnored") is late_ignored,
                   str(op.get("lateCancellationIgnored")))
        self.check(f"{label}.noErrors", not (op.get("errors") or []),
                   json.dumps(op.get("errors")))
        if late_ignored:
            self.check(f"{label}.cancelRequestedOnce", op.get("cancelCalls") == 1,
                       str(op.get("cancelCalls")))
        else:
            self.check(f"{label}.noCancelRequest", op.get("cancelCalls") == 0,
                       str(op.get("cancelCalls")))
        self.check(f"{label}.observerOnce", op.get("finishObserverCount") == 1,
                   str(op.get("finishObserverCount")))
        alias = op.get("alias")
        ends = self._find_event(events, "operation-end", alias=alias)
        observers = self._find_event(events, "operation-finish-observer", alias=alias)
        cancels = self._find_event(events, "cancel-called", alias=alias)
        self.check(f"{label}.eventsOnce",
                   len(ends) == 1 and len(observers) == 1
                   and len(cancels) == (1 if late_ignored else 0),
                   f"ends={len(ends)} observers={len(observers)} cancels={len(cancels)}")
        if late_ignored and cancels:
            commits = self._find_event(events, "publish-commit-enter", alias=alias)
            self.check(f"{label}.cancelAfterCommitDecision",
                       bool(commits) and events.index(commits[0]) < events.index(cancels[0]),
                       "cancel did not arrive after the commit boundary was entered")
        after = op.get("publicationAfter") or {}
        generation = after.get("generation")
        self.check(f"{label}.newGeneration",
                   isinstance(generation, str) and bool(generation) and generation != prev_gen,
                   f"prev {prev_gen} after {generation}")
        self.check(f"{label}.noPending", after.get("pending") is False, str(after))
        if row_verifier is not None:
            row_verifier(f"{label}.rows", rows_path)
        else:
            self._verify_flagship_rows(f"{label}.rows", rows_path)
        if composed:
            self.check(f"{label}.nodeCount", after.get("nodeResultCount") == 6, str(after))
            for entry in after.get("nodeGenerations") or []:
                self.check(f"{label}.nodeTelemetry.{entry['id']}",
                           entry.get("telemetryGeneration") == generation,
                           f"{entry} root {generation}")
            if node_dump_required:
                self._verify_node_dumps(label, op, _domain(self.scale, "flagship-base"))
            entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
            self._verify_configured_exports(label, op, entry["rows"],
                                            expected_grand=self.flagship_grand)

    def _assert_publication_failure(self, label: str, op: dict, prev_op: dict,
                                    events: list[dict], injected_event: str) -> None:
        self.check(f"{label}.failed", op.get("success") is False,
                   json.dumps(op.get("errors")))
        self.check(f"{label}.notCancelled", op.get("cancelled") is False,
                   str(op.get("cancelled")))
        errors = op.get("errors") or []
        self.check(f"{label}.errorReported", len(errors) >= 1, json.dumps(errors))
        self.check(f"{label}.observerOnce", op.get("finishObserverCount") == 1,
                   str(op.get("finishObserverCount")))
        self.check(f"{label}.injectedObserved",
                   len(self._find_event(events, injected_event, alias=op.get("alias"))) == 1,
                   "failure control was not reached")
        self._assert_cache_unchanged(label, op.get("cacheBefore") or {},
                                     op.get("cacheAfter") or {})
        before = op.get("publicationBefore") or {}
        after = op.get("publicationAfter") or {}
        prev_after = prev_op.get("publicationAfter") or {}
        self.check(f"{label}.previousPreserved",
                   after.get("generation") == prev_after.get("generation") == before.get("generation")
                   and after.get("nodeResultCount") == before.get("nodeResultCount")
                   and after.get("nodeGenerations") == before.get("nodeGenerations")
                   and after.get("pending") is False,
                   f"before {before} after {after}")

    def scenario_h_composed_race(self) -> dict:
        doc = self.copy_sqlite_doc("H-composed", "flagship")
        nodes_retry = self.unique_dir("H-composed-nodes-retry")
        nodes_inside = self.unique_dir("H-composed-nodes-inside")
        exports = self.unique_dir("H-composed-exports")
        rows_g1 = doc.parent / "rows-g1.json"
        rows_retry1 = doc.parent / "rows-retry1.json"
        rows_inside = doc.parent / "rows-inside.json"
        rows_retry2 = doc.parent / "rows-retry2.json"
        rows_retry3 = doc.parent / "rows-retry3.json"
        node_names = ["Payroll postings", "Employee directory", "Assignments", "Cost centers",
                      "Staff assignments", "Regional staff directory"]
        operations = [
            {"alias": "g1", "documentAlias": "doc", "rowsPath": str(rows_g1)},
            {"alias": "cancel_before", "documentAlias": "doc", "after": "g1", "stats": False,
             "hold": {"point": "publish-before-commit", "cancelWhileHeld": True}},
            {"alias": "retry1", "documentAlias": "doc", "after": "cancel_before",
             "rowsPath": str(rows_retry1), "nodeRowsDir": str(nodes_retry),
             "dumpNodeNames": node_names,
             "exports": [
                 {"format": "csv", "path": str(exports / "retry1-root.csv")},
                 {"format": "csv", "query": "Regional staff directory",
                  "path": str(exports / "retry1-child.csv")},
             ]},
            {"alias": "cancel_inside", "documentAlias": "doc", "after": "retry1",
             "hold": {"point": "publish-commit-inside", "cancelWhileHeld": True},
             "rowsPath": str(rows_inside), "nodeRowsDir": str(nodes_inside),
             "dumpNodeNames": node_names,
             "exports": [
                 {"format": "csv", "path": str(exports / "inside-root.csv")},
             ]},
            {"alias": "fail_pub", "documentAlias": "doc", "after": "cancel_inside",
             "failPublish": True},
            {"alias": "fail_commit", "documentAlias": "doc", "after": "fail_pub",
             "failCommit": True},
            {"alias": "retry2", "documentAlias": "doc", "after": "fail_commit",
             "rowsPath": str(rows_retry2)},
            {"alias": "early_cancel", "documentAlias": "doc", "after": "retry2",
             "stats": False},
            {"alias": "retry3", "documentAlias": "doc", "after": "early_cancel",
             "rowsPath": str(rows_retry3)},
        ]
        triggers = [{
            "id": "early-leaf-cancel",
            "when": {"event": "execute-start", "alias": "early_cancel",
                     "nodeName": "Assignments"},
            "action": "cancel", "target": "early_cancel",
        }]
        result = self.run_scenario(
            "H-composed-race",
            {"doc": {"path": str(doc), "cacheDirectory": str(doc.parent / "cache")}},
            operations, identity=False, watchdog=180, triggers=triggers)
        ops = result["output"]["operations"]
        events = result["events"]
        g1 = ops["g1"]
        self.check("H.g1Success", g1.get("success") is True, json.dumps(g1.get("errors")))
        g1_gen = (g1.get("publicationAfter") or {}).get("generation")
        self.check("H.g1Published", isinstance(g1_gen, str) and bool(g1_gen)
                   and (g1.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   str(g1.get("publicationAfter")))
        self._verify_flagship_rows("H.g1Rows", rows_g1)

        cancel_before = ops["cancel_before"]
        self._assert_cancel_before_commit("H.cancelBefore", cancel_before, events, g1, True)

        retry1 = ops["retry1"]
        retry1_gen = (retry1.get("publicationAfter") or {}).get("generation")
        self._assert_publication_success("H.retry1", retry1, events, g1_gen,
                                         rows_retry1, node_dump_required=True,
                                         composed=True, late_ignored=False)
        self.check("H.retry1NewNodes",
                   all(entry["generation"] != (node["generation"])
                       for entry, node in zip(
                           sorted((retry1.get("publicationAfter") or {}).get("nodeGenerations") or [],
                                  key=lambda e: e["id"]),
                           sorted((g1.get("publicationAfter") or {}).get("nodeGenerations") or [],
                                  key=lambda e: e["id"]))),
                   "node generations were not replaced")

        cancel_inside = ops["cancel_inside"]
        self._assert_publication_success("H.cancelInside", cancel_inside, events, retry1_gen,
                                         rows_inside, node_dump_required=True,
                                         composed=True, late_ignored=True)
        self.check("H.cancelInsideNodeTelemetry",
                   all(entry.get("telemetryGeneration")
                       == (cancel_inside.get("publicationAfter") or {}).get("generation")
                       for entry in (cancel_inside.get("publicationAfter") or {}).get("nodeGenerations") or []),
                   "node telemetry generation mismatch")

        fail_pub = ops["fail_pub"]
        self._assert_publication_failure("H.failPublish", fail_pub, cancel_inside,
                                         events, "publish-fail-injected")
        fail_commit = ops["fail_commit"]
        self._assert_publication_failure("H.failCommit", fail_commit, fail_pub,
                                         events, "publish-commit-fail-injected")
        retry2 = ops["retry2"]
        retry2_gen = (retry2.get("publicationAfter") or {}).get("generation")
        self.check("H.retry2Success", retry2.get("success") is True,
                   json.dumps(retry2.get("errors")))
        self.check("H.retry2NewGeneration", isinstance(retry2_gen, str) and retry2_gen
                   and retry2_gen != (fail_commit.get("publicationAfter") or {}).get("generation"),
                   str(retry2_gen))
        self._verify_flagship_rows("H.retry2Rows", rows_retry2)

        early = ops["early_cancel"]
        self._assert_cancel_before_commit("H.earlyLeafCancel", early, events, retry2, True)
        self.check("H.earlyLeafCancelInterrupted",
                   len([e for e in events if e.get("event") == "execute-start"
                        and e.get("alias") == "early_cancel"
                        and e.get("nodeName") == "Assignments"]) == 1,
                   "early cancel did not start the Assignments leaf")
        observer_events = self._find_event(events, "operation-finish-observer",
                                           alias="early_cancel")
        self.check("H.earlyLeafCancelCleanupBeforeObserver",
                   len(observer_events) == 1
                   and {e["name"]: e["bytes"] for e in observer_events[0].get("cacheFiles", [])}
                   == self._cache_map(retry2.get("cacheAfter") or {}),
                   "early leaf cancel cleanup did not finish before observer")
        retry3 = ops["retry3"]
        retry3_gen = (retry3.get("publicationAfter") or {}).get("generation")
        self.check("H.retry3Success", retry3.get("success") is True,
                   json.dumps(retry3.get("errors")))
        self.check("H.retry3NewGeneration", isinstance(retry3_gen, str) and retry3_gen
                   and retry3_gen != retry2_gen, f"{retry2_gen} -> {retry3_gen}")
        self._verify_flagship_rows("H.retry3Rows", rows_retry3)
        self.check("H.earlyRetryAfterCleanup",
                   len(self._find_event(events, "operation-end", alias="early_cancel")) == 1
                   and len(self._find_event(events, "operation-start", alias="retry3")) == 1
                   and events.index(self._find_event(events, "operation-end", alias="early_cancel")[0])
                   < events.index(self._find_event(events, "operation-start", alias="retry3")[0]),
                   "retry did not start after the cancelled operation ended")

        # No prior G1: cancelled and failed leaves no usable partial generation.
        fresh = self.copy_sqlite_doc("H-fresh", "flagship")
        fresh_nodes = self.unique_dir("H-fresh-nodes")
        rows_fresh = fresh.parent / "rows-fresh.json"
        fresh_ops = [
            {"alias": "cancel_first", "documentAlias": "fresh", "stats": False,
             "hold": {"point": "publish-before-commit", "cancelWhileHeld": True}},
            {"alias": "fail_first", "documentAlias": "fresh", "after": "cancel_first",
             "failPublish": True},
            {"alias": "retry", "documentAlias": "fresh", "after": "fail_first",
             "rowsPath": str(rows_fresh), "nodeRowsDir": str(fresh_nodes),
             "dumpNodeNames": node_names},
        ]
        fresh_result = self.run_scenario(
            "H-fresh-no-g1",
            {"fresh": {"path": str(fresh), "cacheDirectory": str(fresh.parent / "cache")}},
            fresh_ops, identity=False, watchdog=120)
        fresh_ops_out = fresh_result["output"]["operations"]
        fresh_events = fresh_result["events"]
        fresh_cancel = fresh_ops_out["cancel_first"]
        self.check("H.freshCancel.noResult",
                   fresh_cancel.get("success") is False
                   and fresh_cancel.get("cancelledBeforeCommit") is True
                   and fresh_cancel.get("cancellationErrorCount") == 1,
                   str(fresh_cancel))
        after = fresh_cancel.get("publicationAfter") or {}
        self.check("H.freshCancel.noPartial",
                   after.get("hasResult") is False and after.get("pending") is False
                   and after.get("nodeResultCount") == 0
                   and not after.get("generation"),
                   f"after {after}")
        self._assert_cache_unchanged("H.freshCancel", fresh_cancel.get("cacheBefore") or {},
                                     fresh_cancel.get("cacheAfter") or {})
        fresh_fail = fresh_ops_out["fail_first"]
        self.check("H.freshFail.noResult",
                   fresh_fail.get("success") is False and len(fresh_fail.get("errors") or []) >= 1
                   and fresh_fail.get("publicationAfter", {}).get("hasResult") is False
                   and fresh_fail.get("publicationAfter", {}).get("pending") is False
                   and fresh_fail.get("publicationAfter", {}).get("nodeResultCount") == 0,
                   str(fresh_fail))
        self._assert_cache_unchanged("H.freshFail", fresh_fail.get("cacheBefore") or {},
                                     fresh_fail.get("cacheAfter") or {})
        fresh_fail_obs = self._find_event(fresh_events, "operation-finish-observer",
                                          alias="fail_first")
        self.check("H.freshFail.observerClean",
                   len(fresh_fail_obs) == 1
                   and {e["name"]: e["bytes"] for e in fresh_fail_obs[0].get("cacheFiles", [])}
                   == self._cache_map(fresh_fail.get("cacheBefore") or {}),
                   "fresh failed operation left cache files")
        fresh_retry = fresh_ops_out["retry"]
        self.check("H.freshRetrySuccess", fresh_retry.get("success") is True
                   and (fresh_retry.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   json.dumps(fresh_retry.get("errors")))
        self._verify_flagship_rows("H.freshRetryRows", rows_fresh)
        self._verify_node_dumps("H.freshRetry", fresh_retry,
                                _domain(self.scale, "flagship-base"))

        # Fresh early leaf cancellation (no prior G1) leaves no scratch, immediate retry succeeds.
        fresh2 = self.copy_sqlite_doc("H-fresh2", "flagship")
        rows_fresh2 = fresh2.parent / "rows-fresh2.json"
        fresh2_ops = [
            {"alias": "early", "documentAlias": "doc2", "stats": False},
            {"alias": "retry", "documentAlias": "doc2", "after": "early",
             "rowsPath": str(rows_fresh2)},
        ]
        fresh2_result = self.run_scenario(
            "H-fresh-early-leaf",
            {"doc2": {"path": str(fresh2), "cacheDirectory": str(fresh2.parent / "cache")}},
            fresh2_ops, identity=False, watchdog=120,
            triggers=[{"id": "early-fresh", "when": {
                "event": "execute-start", "alias": "early", "nodeName": "Assignments"},
                "action": "cancel", "target": "early"}])
        early2 = fresh2_result["output"]["operations"]["early"]
        self.check("H.freshEarly.cancelled",
                   early2.get("success") is False and early2.get("cancelled") is True
                   and early2.get("cancelledBeforeCommit") is True
                   and early2.get("cancellationErrorCount") == 1,
                   str(early2))
        self.check("H.freshEarly.noResult",
                   early2.get("publicationAfter", {}).get("hasResult") is False
                   and early2.get("publicationAfter", {}).get("nodeResultCount") == 0
                   and early2.get("publicationAfter", {}).get("pending") is False,
                   str(early2.get("publicationAfter")))
        obs = self._find_event(fresh2_result["events"], "operation-finish-observer", alias="early")
        self.check("H.freshEarly.cleanupBeforeObserver",
                   len(obs) == 1
                   and {e["name"]: e["bytes"] for e in obs[0].get("cacheFiles", [])}
                   == self._cache_map(early2.get("cacheBefore") or {}),
                   f"observer {obs[:1]} before {early2.get('cacheBefore')}")
        retry2_fresh = fresh2_result["output"]["operations"]["retry"]
        self.check("H.freshEarly.retrySuccess", retry2_fresh.get("success") is True,
                   json.dumps(retry2_fresh.get("errors")))
        self._verify_flagship_rows("H.freshEarly.retryRows", rows_fresh2)

        # Stale completion: a newer refresh publishes while the older one waits before commit.
        stale_doc = self.copy_sqlite_doc("H-stale", "flagship")
        rows_stale_old = stale_doc.parent / "rows-old.json"
        rows_stale_new = stale_doc.parent / "rows-new.json"
        stale_ops = [
            {"alias": "base", "documentAlias": "doc", "stats": False},
            {"alias": "stale_old", "documentAlias": "doc", "after": "base",
             "rowsPath": str(rows_stale_old),
             "hold": {"point": "publish-before-commit",
                      "releaseOnEvent": {"event": "operation-end", "alias": "stale_new"}}},
            {"alias": "stale_new", "documentAlias": "doc", "after": "base",
             "rowsPath": str(rows_stale_new),
             "startOnEvent": {"event": "gate-enter", "alias": "stale_old",
                              "point": "publish-before-commit"}},
        ]
        stale_result = self.run_scenario(
            "H-stale-completion",
            {"doc": {"path": str(stale_doc), "cacheDirectory": str(stale_doc.parent / "cache")}},
            stale_ops, identity=False, watchdog=120, queue_concurrency=2)
        stale_ops_out = stale_result["output"]["operations"]
        stale_events = stale_result["events"]
        old = stale_ops_out["stale_old"]
        new = stale_ops_out["stale_new"]
        self.check("H.staleNewSuccess", new.get("success") is True,
                   json.dumps(new.get("errors")))
        new_gen = (new.get("publicationAfter") or {}).get("generation")
        self.check("H.staleOldRefused",
                   old.get("success") is False and old.get("cancelled") is False
                   and any(e.get("code") == 7 for e in old.get("errors") or []),
                   json.dumps(old.get("errors")))
        self.check("H.staleNewResultKept",
                   (old.get("publicationAfter") or {}).get("generation") == new_gen
                   and (old.get("publicationAfter") or {}).get("nodeResultCount") == 6
                   and (old.get("publicationAfter") or {}).get("nodeGenerations")
                   == (new.get("publicationAfter") or {}).get("nodeGenerations"),
                   f"old {old.get('publicationAfter')} new {new.get('publicationAfter')}")
        final_cache_dir = stale_doc.parent / "cache"
        final_cache = {entry.name: entry.stat().st_size
                       for entry in final_cache_dir.iterdir() if entry.is_file()}
        self.check("H.staleOldCacheClean",
                   final_cache == self._cache_map(old.get("cacheAfter") or {}),
                   f"old cacheAfter {self._cache_map(old.get('cacheAfter') or {})} "
                   f"final {final_cache}")
        old_leaf_generations = {e.get("generation") for e in stale_events
                                if e.get("event") == "leaf-end" and e.get("alias") == "stale_old"
                                and e.get("generation")}
        old_pending = {e.get("pendingGeneration") for e in stale_events
                       if e.get("event") == "publish-enter" and e.get("alias") == "stale_old"
                       and e.get("pendingGeneration")}
        stale_files = {f"{gen}.maddb" for gen in old_leaf_generations | old_pending}
        self.check("H.staleOldNoOrphans",
                   not (stale_files & set(final_cache)),
                   f"orphans {sorted(stale_files & set(final_cache))}")
        new_gens = {new_gen} | {entry["generation"] for entry in
                                (new.get("publicationAfter") or {}).get("nodeGenerations") or []}
        self.check("H.staleNewFilesPresent",
                   all(f"{gen}.maddb" in final_cache for gen in new_gens),
                   f"missing {sorted(g for g in new_gens if f'{g}.maddb' not in final_cache)}")
        self._verify_flagship_rows("H.staleNewRows", rows_stale_new)
        self.check("H.staleOrder",
                   len(self._find_event(stale_events, "gate-enter", alias="stale_old",
                                        point="publish-before-commit")) == 1
                   and len(self._find_event(stale_events, "operation-start",
                                            alias="stale_new")) == 1
                   and stale_events.index(self._find_event(
                       stale_events, "gate-enter", alias="stale_old",
                       point="publish-before-commit")[0])
                   < stale_events.index(self._find_event(
                       stale_events, "operation-start", alias="stale_new")[0])
                   < stale_events.index(self._find_event(
                       stale_events, "operation-end", alias="stale_new")[0]),
                   "stale completion sequencing")

        self.evidence["H"] = {
            "composed": {
                "g1": g1_gen, "retry1": retry1_gen,
                "cancelInside": (cancel_inside.get("publicationAfter") or {}).get("generation"),
                "retry2": retry2_gen, "retry3": retry3_gen,
                "cancelBeforeErrors": cancel_before.get("errors"),
                "lateCancelIgnored": cancel_inside.get("lateCancellationIgnored"),
                "earlyLeafCacheUnchanged": True,
                "failPublishPreserved": True,
                "failCommitPreserved": True,
            },
            "freshNoG1": {
                "cancelHasResult": (fresh_cancel.get("publicationAfter") or {}).get("hasResult"),
                "failHasResult": (fresh_fail.get("publicationAfter") or {}).get("hasResult"),
                "retryGeneration": (fresh_retry.get("publicationAfter") or {}).get("generation"),
            },
            "stale": {"newGeneration": new_gen,
                      "oldErrorCodes": [e.get("code") for e in old.get("errors") or []]},
        }
        return result

    def scenario_i_ordinary_race(self) -> dict:
        doc = self.build_ordinary_postings_doc("I-ordinary")
        exports = self.unique_dir("I-ordinary-exports")
        rows_g1 = doc.parent / "rows-g1.json"
        rows_retry1 = doc.parent / "rows-retry1.json"
        rows_inside = doc.parent / "rows-inside.json"
        rows_retry2 = doc.parent / "rows-retry2.json"
        operations = [
            {"alias": "g1", "documentAlias": "doc", "kind": "ordinary", "rowsPath": str(rows_g1)},
            {"alias": "cancel_before", "documentAlias": "doc", "kind": "ordinary",
             "after": "g1", "stats": False,
             "hold": {"point": "publish-before-commit", "cancelWhileHeld": True}},
            {"alias": "retry1", "documentAlias": "doc", "kind": "ordinary",
             "after": "cancel_before", "rowsPath": str(rows_retry1),
             "exports": [{"format": "csv", "path": str(exports / "ordinary-root.csv")}]},
            {"alias": "cancel_inside", "documentAlias": "doc", "kind": "ordinary",
             "after": "retry1", "rowsPath": str(rows_inside),
             "hold": {"point": "publish-commit-inside", "cancelWhileHeld": True}},
            {"alias": "fail_pub", "documentAlias": "doc", "kind": "ordinary",
             "after": "cancel_inside", "failPublish": True},
            {"alias": "fail_commit", "documentAlias": "doc", "kind": "ordinary",
             "after": "fail_pub", "failCommit": True},
            {"alias": "retry2", "documentAlias": "doc", "kind": "ordinary",
             "after": "fail_commit", "rowsPath": str(rows_retry2)},
        ]
        result = self.run_scenario(
            "I-ordinary-race",
            {"doc": {"path": str(doc), "cacheDirectory": str(doc.parent / "cache")}},
            operations, identity=False, watchdog=120)
        ops = result["output"]["operations"]
        events = result["events"]
        g1 = ops["g1"]
        self.check("I.g1Success", g1.get("success") is True, json.dumps(g1.get("errors")))
        g1_gen = (g1.get("publicationAfter") or {}).get("generation")
        self.check("I.g1Published", isinstance(g1_gen, str) and bool(g1_gen)
                   and (g1.get("publicationAfter") or {}).get("nodeResultCount") == 0,
                   str(g1.get("publicationAfter")))
        self._verify_ordinary_rows("I.g1Rows", rows_g1)

        cancel_before = ops["cancel_before"]
        self._assert_cancel_before_commit("I.cancelBefore", cancel_before, events, g1, False)
        self.check("I.cancelBefore.noNodes",
                   (cancel_before.get("publicationAfter") or {}).get("nodeResultCount") == 0,
                   str(cancel_before.get("publicationAfter")))

        retry1 = ops["retry1"]
        retry1_gen = (retry1.get("publicationAfter") or {}).get("generation")
        self._assert_publication_success("I.retry1", retry1, events, g1_gen, rows_retry1,
                                         node_dump_required=False, composed=False,
                                         late_ignored=False,
                                         row_verifier=self._verify_ordinary_rows)
        self._verify_configured_exports("I.retry1", retry1,
                                        self.expected["flagship"]["nodes"]["PayrollPostings"]["rows"],
                                        expected_grand=self.flagship_grand)
        cancel_inside = ops["cancel_inside"]
        self._assert_publication_success("I.cancelInside", cancel_inside, events, retry1_gen,
                                         rows_inside, node_dump_required=False, composed=False,
                                         late_ignored=True,
                                         row_verifier=self._verify_ordinary_rows)
        fail_pub = ops["fail_pub"]
        self._assert_publication_failure("I.failPublish", fail_pub, cancel_inside,
                                         events, "publish-fail-injected")
        fail_commit = ops["fail_commit"]
        self._assert_publication_failure("I.failCommit", fail_commit, fail_pub,
                                         events, "publish-commit-fail-injected")
        retry2 = ops["retry2"]
        retry2_gen = (retry2.get("publicationAfter") or {}).get("generation")
        self.check("I.retry2Success", retry2.get("success") is True,
                   json.dumps(retry2.get("errors")))
        self.check("I.retry2NewGeneration", isinstance(retry2_gen, str) and retry2_gen
                   and retry2_gen != (fail_commit.get("publicationAfter") or {}).get("generation"),
                   f"{retry2_gen}")
        self._verify_ordinary_rows("I.retry2Rows", rows_retry2)

        # Fresh ordinary document: cancellation and failure leave no partial generation.
        fresh = self.build_ordinary_postings_doc("I-ordinary-fresh")
        rows_fresh = fresh.parent / "rows-fresh.json"
        fresh_ops = [
            {"alias": "cancel_first", "documentAlias": "fresh", "kind": "ordinary",
             "stats": False,
             "hold": {"point": "publish-before-commit", "cancelWhileHeld": True}},
            {"alias": "fail_first", "documentAlias": "fresh", "kind": "ordinary",
             "after": "cancel_first", "failPublish": True},
            {"alias": "retry", "documentAlias": "fresh", "kind": "ordinary",
             "after": "fail_first", "rowsPath": str(rows_fresh)},
        ]
        fresh_result = self.run_scenario(
            "I-ordinary-fresh",
            {"fresh": {"path": str(fresh), "cacheDirectory": str(fresh.parent / "cache")}},
            fresh_ops, identity=False, watchdog=120)
        fresh_ops_out = fresh_result["output"]["operations"]
        cancel_first = fresh_ops_out["cancel_first"]
        self.check("I.freshCancel.noResult",
                   cancel_first.get("success") is False
                   and cancel_first.get("cancelledBeforeCommit") is True
                   and cancel_first.get("cancellationErrorCount") == 1
                   and cancel_first.get("publicationAfter", {}).get("hasResult") is False
                   and cancel_first.get("publicationAfter", {}).get("pending") is False,
                   str(cancel_first))
        self._assert_cache_unchanged("I.freshCancel", cancel_first.get("cacheBefore") or {},
                                     cancel_first.get("cacheAfter") or {})
        fail_first = fresh_ops_out["fail_first"]
        self.check("I.freshFail.noResult",
                   fail_first.get("success") is False
                   and fail_first.get("publicationAfter", {}).get("hasResult") is False
                   and fail_first.get("publicationAfter", {}).get("pending") is False
                   and len(fail_first.get("errors") or []) >= 1,
                   str(fail_first))
        self._assert_cache_unchanged("I.freshFail", fail_first.get("cacheBefore") or {},
                                     fail_first.get("cacheAfter") or {})
        fresh_retry = fresh_ops_out["retry"]
        self.check("I.freshRetrySuccess", fresh_retry.get("success") is True,
                   json.dumps(fresh_retry.get("errors")))
        self._verify_ordinary_rows("I.freshRetryRows", rows_fresh)

        # Ordinary in-flight cancellation during execution cleans staging before finish.
        slow = self.build_ordinary_postings_doc("I-ordinary-slow", slow_view=True,
                                                sleep_iterations=3000000)
        rows_slow_first = slow.parent / "rows-slow-first.json"
        rows_slow_retry = slow.parent / "rows-slow-retry.json"
        slow_ops = [
            {"alias": "slow_first", "documentAlias": "slow", "kind": "ordinary",
             "rowsPath": str(rows_slow_first)},
            {"alias": "mid_cancel", "documentAlias": "slow", "kind": "ordinary",
             "after": "slow_first", "stats": False},
            {"alias": "slow_retry", "documentAlias": "slow", "kind": "ordinary",
             "after": "mid_cancel", "rowsPath": str(rows_slow_retry)},
        ]
        slow_result = self.run_scenario(
            "I-ordinary-mid-cancel",
            {"slow": {"path": str(slow), "cacheDirectory": str(slow.parent / "cache")}},
            slow_ops, identity=False, watchdog=120,
            triggers=[{"id": "ordinary-inflight", "when": {
                "event": "execute-start", "alias": "mid_cancel"},
                "action": "cancel", "target": "mid_cancel"}])
        slow_out = slow_result["output"]["operations"]
        slow_events = slow_result["events"]
        slow_first = slow_out["slow_first"]
        self.check("I.slowFirstSuccess", slow_first.get("success") is True,
                   json.dumps(slow_first.get("errors")))
        self._verify_ordinary_rows("I.slowFirstRows", rows_slow_first)
        mid = slow_out["mid_cancel"]
        self.check("I.midCancel.cancelled",
                   mid.get("success") is False and mid.get("cancelled") is True
                   and mid.get("cancelledBeforeCommit") is True
                   and mid.get("cancellationErrorCount") == 1,
                   str(mid))
        self.check("I.midCancel.previousPreserved",
                   (mid.get("publicationAfter") or {}).get("generation")
                   == (slow_first.get("publicationAfter") or {}).get("generation")
                   and (mid.get("publicationAfter") or {}).get("pending") is False,
                   str(mid.get("publicationAfter")))
        self._assert_cache_unchanged("I.midCancel", mid.get("cacheBefore") or {},
                                     mid.get("cacheAfter") or {})
        mid_obs = self._find_event(slow_events, "operation-finish-observer", alias="mid_cancel")
        self.check("I.midCancel.cleanupBeforeObserver",
                   len(mid_obs) == 1
                   and {e["name"]: e["bytes"] for e in mid_obs[0].get("cacheFiles", [])}
                   == self._cache_map(mid.get("cacheBefore") or {}),
                   "in-flight cleanup preceded observer")
        slow_retry = slow_out["slow_retry"]
        self.check("I.slowRetrySuccess", slow_retry.get("success") is True,
                   json.dumps(slow_retry.get("errors")))
        self._verify_ordinary_rows("I.slowRetryRows", rows_slow_retry)

        # Stale ordinary refresh: newer refresh wins and the old staged result is refused.
        stale = self.build_ordinary_postings_doc("I-ordinary-stale")
        rows_old = stale.parent / "rows-old.json"
        rows_new = stale.parent / "rows-new.json"
        stale_ops = [
            {"alias": "base", "documentAlias": "doc", "kind": "ordinary", "stats": False},
            {"alias": "stale_old", "documentAlias": "doc", "kind": "ordinary",
             "after": "base", "stats": False,
             "hold": {"point": "publish-before-commit",
                      "releaseOnEvent": {"event": "operation-end", "alias": "stale_new"}}},
            {"alias": "stale_new", "documentAlias": "doc", "kind": "ordinary",
             "after": "base", "rowsPath": str(rows_new),
             "startOnEvent": {"event": "gate-enter", "alias": "stale_old",
                              "point": "publish-before-commit"}},
        ]
        stale_result = self.run_scenario(
            "I-ordinary-stale",
            {"doc": {"path": str(stale), "cacheDirectory": str(stale.parent / "cache")}},
            stale_ops, identity=False, watchdog=120, queue_concurrency=2)
        stale_out = stale_result["output"]["operations"]
        stale_events = stale_result["events"]
        old = stale_out["stale_old"]
        new = stale_out["stale_new"]
        self.check("I.staleNewSuccess", new.get("success") is True,
                   json.dumps(new.get("errors")))
        new_gen = (new.get("publicationAfter") or {}).get("generation")
        self.check("I.staleOldRefused",
                   old.get("success") is False and old.get("cancelled") is False
                   and any(e.get("code") == 7 for e in old.get("errors") or []),
                   json.dumps(old.get("errors")))
        self.check("I.staleNewResultKept",
                   (old.get("publicationAfter") or {}).get("generation") == new_gen,
                   str(old.get("publicationAfter")))
        final_cache = {entry.name: entry.stat().st_size
                       for entry in (stale.parent / "cache").iterdir() if entry.is_file()}
        old_pending = {e.get("pendingGeneration") for e in stale_events
                       if e.get("event") == "publish-enter" and e.get("alias") == "stale_old"
                       and e.get("pendingGeneration")}
        self.check("I.staleOldNoOrphan",
                   not ({f"{gen}.maddb" for gen in old_pending} & set(final_cache)),
                   f"orphans {sorted({f'{gen}.maddb' for gen in old_pending} & set(final_cache))}")
        self.check("I.staleNewFilePresent", f"{new_gen}.maddb" in final_cache,
                   f"missing {new_gen}")
        self._verify_ordinary_rows("I.staleNewRows", rows_new)

        self.evidence["I"] = {
            "g1": g1_gen, "retry1": retry1_gen,
            "cancelInside": (cancel_inside.get("publicationAfter") or {}).get("generation"),
            "retry2": retry2_gen,
            "cancelBeforeErrors": cancel_before.get("errors"),
            "lateCancelIgnored": cancel_inside.get("lateCancellationIgnored"),
            "freshRetry": (fresh_retry.get("publicationAfter") or {}).get("generation"),
            "slowRetry": (slow_retry.get("publicationAfter") or {}).get("generation"),
            "staleNew": new_gen,
        }
        return result

    def scenario_k_late_credential_document_switch(self) -> dict:
        doc_a = self.copy_live_doc("K-a", "flagship", "base")
        doc_b = self.copy_live_doc("K-b", "flagship", "collision_b")
        creds_a, leaves_a = self.live_query_plan(doc_a, "base")
        creds_b, leaves_b = self.live_query_plan(doc_b, "collision_b")
        rows_a_first = doc_a.parent / "rows-a-first.json"
        rows_b_first = doc_b.parent / "rows-b-first.json"
        rows_b_new = doc_b.parent / "rows-b-new.json"
        rows_a_retry = doc_a.parent / "rows-a-retry.json"
        base_entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        collision_entry = self.expected["variants"]["collision_b"]["nodes"]["PayrollAllocation"]
        base_domain = _domain(self.scale, "flagship-base.PayrollAllocation")
        collision_domain = _domain(self.scale, "flagship-collision_b.PayrollAllocation")
        operations = [
            {"alias": "a_first", "documentAlias": "docA", "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_a, "rowsPath": str(rows_a_first)},
            {"alias": "b_first", "documentAlias": "docB", "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_b, "rowsPath": str(rows_b_first)},
            {"alias": "a_late", "documentAlias": "docA", "after": "a_first", "stats": False,
             "credentialsByQueryIdentifier": creds_a,
             "hold": {"point": "credential", "source": "Assignments",
                      "cancelWhileHeld": True,
                      "releaseOnEvent": {"event": "operation-end", "alias": "b_new"}}},
            {"alias": "b_new", "documentAlias": "docB", "after": "b_first",
             "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_b, "rowsPath": str(rows_b_new),
             "startOnEvent": {"event": "gate-enter", "alias": "a_late",
                              "point": "credential"}},
            {"alias": "a_retry", "documentAlias": "docA", "after": "a_late",
             "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_a, "rowsPath": str(rows_a_retry)},
        ]
        result = self.run_scenario(
            "K-late-credential-switch",
            {
                "docA": {"path": str(doc_a),
                         "cacheDirectory": str(doc_a.parent / "cache"),
                         "transportMode": "prefer"},
                "docB": {"path": str(doc_b),
                         "cacheDirectory": str(doc_b.parent / "cache"),
                         "transportMode": "prefer"},
            },
            operations, identity=True, watchdog=180, queue_concurrency=2)
        ops = result["output"]["operations"]
        events = result["events"]
        a_first = ops["a_first"]
        b_first = ops["b_first"]
        self.check("K.aFirstSuccess", a_first.get("success") is True,
                   json.dumps(a_first.get("errors")))
        self.check("K.bFirstSuccess", b_first.get("success") is True,
                   json.dumps(b_first.get("errors")))
        self.verify_rows("K.aFirstRows", json.loads(rows_a_first.read_text(encoding="utf-8")),
                         base_entry, base_domain, oracle.ALLOCATION_COLS, "allocation")
        self.verify_rows("K.bFirstRows", json.loads(rows_b_first.read_text(encoding="utf-8")),
                         collision_entry, collision_domain, oracle.ALLOCATION_COLS, "allocation")
        self.assert_identities("K.aFirst", events, "a_first", leaves_a, max_identities=4)
        self.assert_identities("K.bFirst", events, "b_first", leaves_b, max_identities=4)
        a_g1 = (a_first.get("publicationAfter") or {}).get("generation")
        b_g1 = (b_first.get("publicationAfter") or {}).get("generation")
        self.check("K.distinctFirstGenerations", isinstance(a_g1, str) and a_g1 and b_g1 and a_g1 != b_g1,
                   f"a={a_g1} b={b_g1}")

        late = ops["a_late"]
        self.check("K.lateCancelled",
                   late.get("success") is False and late.get("cancelled") is True
                   and late.get("cancelledBeforeCommit") is True
                   and late.get("cancellationErrorCount") == 1,
                   json.dumps(late.get("errors")))
        errors = late.get("errors") or []
        self.check("K.lateSingleCancelError",
                   len(errors) == 1 and errors[0].get("code") == 6
                   and errors[0].get("errorCode") == "E_CANCELLED",
                   json.dumps(errors))
        self.check("K.latePreviousPreserved",
                   (late.get("publicationAfter") or {}).get("generation") == a_g1
                   and (late.get("publicationAfter") or {}).get("nodeResultCount") == 6
                   and (late.get("publicationAfter") or {}).get("pending") is False,
                   str(late.get("publicationAfter")))
        self._assert_cache_unchanged("K.late", late.get("cacheBefore") or {},
                                     late.get("cacheAfter") or {})
        # The held Assignments credential reply must not open a session or run data SQL.
        assign_id = next(leaf["id"] for leaf in leaves_a if leaf["name"] == "Assignments")
        late_identities = self.identity_events(events, "a_late")
        late_assign_identities = [e for e in late_identities if int(e.get("nodeId", -1)) == assign_id]
        late_assign_executes = [e for e in events if e.get("event") in ("execute-start", "execute-end")
                                and e.get("alias") == "a_late"
                                and e.get("nodeName") == "Assignments"]
        self.check("K.lateCredentialNoConnection",
                   not late_assign_identities and not late_assign_executes,
                   f"identities={late_assign_identities} executes={late_assign_executes}")
        cancel_events = self._find_event(events, "cancel-called", alias="a_late")
        execute_events_after_cancel = [e for e in events
                                       if e.get("alias") == "a_late"
                                       and e.get("event") == "execute-start"
                                       and cancel_events
                                       and events.index(e) > events.index(cancel_events[0])]
        self.check("K.lateNoExecuteAfterCancel",
                   not execute_events_after_cancel,
                   f"late executes {execute_events_after_cancel}")
        switch_events = self._find_event(events, "document-switch")
        b_new = ops["b_new"]
        self.check("K.bNewSuccess", b_new.get("success") is True,
                   json.dumps(b_new.get("errors")))
        self.verify_rows("K.bNewRows", json.loads(rows_b_new.read_text(encoding="utf-8")),
                         collision_entry, collision_domain, oracle.ALLOCATION_COLS, "allocation")
        b_new_identities = self.assert_identities("K.bNew", events, "b_new", leaves_b, max_identities=4)
        b_g2 = (b_new.get("publicationAfter") or {}).get("generation")
        self.check("K.bNewGeneration", isinstance(b_g2, str) and b_g2 and b_g2 != b_g1,
                   f"{b_g1} -> {b_g2}")
        self.check("K.bNewNodes", (b_new.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   str(b_new.get("publicationAfter")))
        self.check("K.switchToB",
                   any(e.get("to") == "docB" for e in switch_events)
                   and (b_new.get("publicationAfter") or {}).get("generation") == b_g2,
                   f"switches {switch_events}")
        order_ok, order_detail = validate_k_late_gate_events(events)
        self.check("K.bNewCompletedWhileALate", order_ok, order_detail)
        self.check("K.lateVisibleIsB",
                   late.get("visibleDocumentAlias") == "docB"
                   and late.get("visibleGeneration") == b_g2,
                   f"late visible {late.get('visibleDocumentAlias')} {late.get('visibleGeneration')}")
        self.check("K.noCrossIdentity",
                   all(e.get("alias") in ("a_first", "a_late", "a_retry", "b_first", "b_new")
                       for e in events if e.get("event") == "identity")
                   and all(int(e.get("nodeId", -1)) in {l["id"] for l in leaves_b}
                           for e in events if e.get("event") == "identity" and e.get("alias") in ("b_first", "b_new"))
                   and all(int(e.get("nodeId", -1)) in {l["id"] for l in leaves_a}
                           for e in events if e.get("event") == "identity" and e.get("alias") in ("a_first", "a_late", "a_retry"))
                   and not ({i["principal"].split("@")[0] for i in b_new_identities}
                            & {i["principal"].split("@")[0] for i in
                               self.assert_identities("K.aRetryTmp", events, "a_retry", leaves_a, 4)}),
                   "cross-document identity leakage")

        retry = ops["a_retry"]
        self.check("K.aRetrySuccess", retry.get("success") is True,
                   json.dumps(retry.get("errors")))
        a_g2 = (retry.get("publicationAfter") or {}).get("generation")
        self.check("K.aRetryGeneration", isinstance(a_g2, str) and a_g2 and a_g2 != a_g1,
                   f"{a_g1} -> {a_g2}")
        self.verify_rows("K.aRetryRows", json.loads(rows_a_retry.read_text(encoding="utf-8")),
                         base_entry, base_domain, oracle.ALLOCATION_COLS, "allocation")
        self.assert_identities("K.aRetry", events, "a_retry", leaves_a, max_identities=4)
        self.check("K.retryVisibleIsA",
                   retry.get("visibleDocumentAlias") == "docA"
                   and retry.get("visibleGeneration") == a_g2,
                   f"retry visible {retry.get('visibleDocumentAlias')} {retry.get('visibleGeneration')}")
        self.check("K.bResultUnchangedByA",
                   (b_new.get("publicationAfter") or {}).get("generation") == b_g2,
                   "B publication changed after A's operations")

        # Document switch while an older operation is held before commit: the old
        # completion publishes only to its own document and leaves the visible B intact.
        doc_c = self.copy_live_doc("K-c", "flagship", "base")
        doc_d = self.copy_live_doc("K-d", "flagship", "collision_b")
        creds_c, leaves_c = self.live_query_plan(doc_c, "base")
        creds_d, leaves_d = self.live_query_plan(doc_d, "collision_b")
        rows_c = doc_c.parent / "rows-c.json"
        rows_d = doc_d.parent / "rows-d.json"
        rows_d_new = doc_d.parent / "rows-d-new.json"
        switch_ops = [
            {"alias": "c_base", "documentAlias": "docC", "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_c, "stats": False},
            {"alias": "d_base", "documentAlias": "docD", "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_d, "rowsPath": str(rows_d)},
            {"alias": "d_new", "documentAlias": "docD", "after": "d_base",
             "visibleDocument": True,
             "credentialsByQueryIdentifier": creds_d, "rowsPath": str(rows_d_new)},
            {"alias": "c_old", "documentAlias": "docC", "after": "c_base",
             "credentialsByQueryIdentifier": creds_c, "rowsPath": str(rows_c),
             "hold": {"point": "publish-before-commit",
                      "releaseOnEvent": {"event": "operation-end", "alias": "d_new"}}},
        ]
        switch_result = self.run_scenario(
            "K-doc-switch-completion",
            {
                "docC": {"path": str(doc_c),
                         "cacheDirectory": str(doc_c.parent / "cache"),
                         "transportMode": "prefer"},
                "docD": {"path": str(doc_d),
                         "cacheDirectory": str(doc_d.parent / "cache"),
                         "transportMode": "prefer"},
            },
            switch_ops, identity=True, watchdog=180, queue_concurrency=2)
        sw_ops = switch_result["output"]["operations"]
        sw_events = switch_result["events"]
        d_new = sw_ops["d_new"]
        c_old = sw_ops["c_old"]
        self.check("K.switch.dNewSuccess", d_new.get("success") is True,
                   json.dumps(d_new.get("errors")))
        self.check("K.switch.cOldSuccess", c_old.get("success") is True,
                   json.dumps(c_old.get("errors")))
        self.verify_rows("K.switch.cOldRows", json.loads(rows_c.read_text(encoding="utf-8")),
                         base_entry, base_domain, oracle.ALLOCATION_COLS, "allocation")
        self.verify_rows("K.switch.dNewRows", json.loads(rows_d_new.read_text(encoding="utf-8")),
                         collision_entry, collision_domain, oracle.ALLOCATION_COLS, "allocation")
        d_new_gen = (d_new.get("publicationAfter") or {}).get("generation")
        c_gen = (c_old.get("publicationAfter") or {}).get("generation")
        self.check("K.switch.visibleStaysD",
                   c_old.get("visibleDocumentAlias") == "docD"
                   and c_old.get("visibleGeneration") == d_new_gen
                   and c_gen and c_gen != d_new_gen,
                   f"visible {c_old.get('visibleDocumentAlias')} {c_old.get('visibleGeneration')} "
                   f"d_gen {d_new_gen} c_gen {c_gen}")
        self.assert_identities("K.switch.cOld", sw_events, "c_old", leaves_c, max_identities=4)
        self.assert_identities("K.switch.dNew", sw_events, "d_new", leaves_d, max_identities=4)
        self.check("K.switch.dUnaltered",
                   (d_new.get("publicationAfter") or {}).get("nodeResultCount") == 6,
                   "D publication changed after C completed")

        self.evidence["K"] = {
            "aFirst": a_g1, "bFirst": b_g1, "bNew": b_g2, "aRetry": a_g2,
            "lateErrorCodes": [e.get("code") for e in errors],
            "lateCancelNoAssignLeaf": True,
            "lateVisibleDocument": late.get("visibleDocumentAlias"),
            "lateVisibleGeneration": late.get("visibleGeneration"),
            "switchCompletion": {"cOld": c_gen, "dNew": d_new_gen,
                                 "visible": c_old.get("visibleDocumentAlias")},
        }
        return result

    def scenario_l_live_driver_cancellation(self) -> dict:
        slow_info = None
        evidence = {}
        try:
            # PostgreSQL: lab-owned slow view over the alt_centers database.
            pg_doc, slow_info = self.build_single_live_centers_doc(
                "L-pg-slow", "alt_centers", "mad_payroll_slow_centers", 1.5)
            pg_creds, pg_leaves = self.live_single_query_plan(
                pg_doc, self.targets["alt_centers"])
            cases = [("postgres_slow_view", pg_doc, pg_creds, pg_leaves,
                      self.expected["flagship"]["nodes"]["CostCenter"]["rows"],
                      True)]
            # MySQL: employees table (300,024 rows at large scale).
            mysql_target = self.targets["employees"]
            mysql_source = {
                "driver": mysql_target["driver"], "host": mysql_target["host"],
                "port": int(mysql_target["port"]), "database": mysql_target["database"],
                "username": mysql_target["username"], "password": mysql_target["password"],
            }
            mysql_doc = self.build_single_document(
                "L-mysql", mysql_source, "EmployeeDirectory",
                ["EmployeeId", "FirstName", "LastName", "FullName", "Gender", "HireDate"],
                "MySQL Employees.mad", title="MySQL employees")
            mysql_creds, mysql_leaves = self.live_single_query_plan(mysql_doc, mysql_target)
            cases.append(("mysql_fetch", mysql_doc, mysql_creds, mysql_leaves, None, False))
            # SQL Server: postings table (500,000 rows at large scale).
            tds_target = self.targets["payroll"]
            tds_source = {
                "driver": tds_target["driver"], "host": tds_target["host"],
                "server": tds_target["host"], "port": int(tds_target["port"]),
                "database": tds_target["database"], "username": tds_target["username"],
                "password": tds_target["password"],
            }
            tds_doc = self.build_single_document(
                "L-tds", tds_source, "PayrollPostings",
                ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"],
                "SQL Server Postings.mad", title="SQL Server postings")
            tds_creds, tds_leaves = self.live_single_query_plan(tds_doc, tds_target)
            cases.append(("sqlserver_fetch", tds_doc, tds_creds, tds_leaves, None, False))

            for name, doc, creds, leaves, expected_rows, verify_rows in cases:
                if expected_rows is None:
                    # Read expected row count from the current scale fixture.
                    expected_rows = (self.expected["flagship"]["nodes"][
                        "EmployeeDirectory" if "mysql" in name else "PayrollPostings"]["rows"])
                rows_g1 = doc.parent / f"{name}-rows-g1.json"
                rows_retry = doc.parent / f"{name}-rows-retry.json"
                cache_dir = doc.parent / "cache"
                operations = [
                    {"alias": "g1", "documentAlias": "doc",
                     "credentialsByQueryIdentifier": creds,
                     "stats": bool(verify_rows),
                     "rowsPath": str(rows_g1) if verify_rows else None},
                    {"alias": "mid_cancel", "documentAlias": "doc", "after": "g1",
                     "credentialsByQueryIdentifier": creds, "stats": False},
                    {"alias": "retry", "documentAlias": "doc", "after": "mid_cancel",
                     "credentialsByQueryIdentifier": creds,
                     "stats": bool(verify_rows),
                     "rowsPath": str(rows_retry) if verify_rows else None},
                ]
                operations[0].pop("rowsPath", None) if not verify_rows else None
                result = self.run_scenario(
                    f"L-live-cancel-{name}",
                    {"doc": {"path": str(doc), "cacheDirectory": str(cache_dir),
                             "transportMode": "prefer"}},
                    operations, identity=True, watchdog=300,
                    triggers=[{
                        "id": f"cancel-{name}",
                        "when": {"event": "execute-start", "alias": "mid_cancel"},
                        "action": "cancel", "target": "mid_cancel",
                    }])
                ops = result["output"]["operations"]
                events = result["events"]
                g1 = ops["g1"]
                mid = ops["mid_cancel"]
                retry = ops["retry"]
                self.check(f"L.{name}.g1Success", g1.get("success") is True,
                           json.dumps(g1.get("errors")))
                self.check(f"L.{name}.g1Rows",
                           (g1.get("publicationAfter") or {}).get("rootRows") == expected_rows,
                           str(g1.get("publicationAfter")))
                self.assert_identities(f"L.{name}.g1", events, "g1", leaves, max_identities=1)
                g1_gen = (g1.get("publicationAfter") or {}).get("generation")
                self.check(f"L.{name}.cancelNotSuccess", mid.get("success") is False
                           and mid.get("cancelled") is True,
                           f"success={mid.get('success')} cancelled={mid.get('cancelled')} "
                           f"errors={mid.get('errors')}")
                self.check(f"L.{name}.cancelErrorOnce",
                           mid.get("cancellationErrorCount") == 1
                           and any(e.get("code") == 6 for e in mid.get("errors") or []),
                           json.dumps(mid.get("errors")))
                self.check(f"L.{name}.previousPreserved",
                           (mid.get("publicationAfter") or {}).get("generation") == g1_gen
                           and (mid.get("publicationAfter") or {}).get("pending") is False
                           and (mid.get("publicationAfter") or {}).get("nodeResultCount") == 0,
                           f"before {mid.get('publicationBefore')} after {mid.get('publicationAfter')}")
                self._assert_cache_unchanged(f"L.{name}.cancel", mid.get("cacheBefore") or {},
                                             mid.get("cacheAfter") or {})
                starts = self._find_event(events, "execute-start", alias="mid_cancel")
                cancels = self._find_event(events, "cancel-called", alias="mid_cancel")
                executes_end = self._find_event(events, "execute-end", alias="mid_cancel")
                ends = self._find_event(events, "operation-end", alias="mid_cancel")
                self.check(f"L.{name}.cancelEventsPresent",
                           len(starts) == 1 and len(cancels) == 1
                           and len(executes_end) == 1 and len(ends) == 1,
                           f"starts={len(starts)} cancels={len(cancels)} "
                           f"execEnds={len(executes_end)} ends={len(ends)}")
                execute_ok = bool(executes_end and executes_end[0].get("success"))
                error_text = ((executes_end[0].get("errorDescription") or "")
                              if executes_end else "").lower()
                interrupted_error = bool(executes_end and not execute_ok and any(
                    token in error_text for token in
                    ("cancel", "interrupt", "abort", "terminate", "killed", "timeout",
                     "query execution was interrupted", "operation cancelled")))
                latency_execute_end = round(executes_end[0]["ts"] - cancels[0]["ts"], 3) \
                    if executes_end and cancels else None
                latency_operation_end = round(ends[0]["ts"] - cancels[0]["ts"], 3) \
                    if ends and cancels else None
                g1_exec_start = self._find_event(events, "execute-start", alias="g1")
                g1_exec_end = self._find_event(events, "execute-end", alias="g1")
                baseline = round(g1_exec_end[0]["ts"] - g1_exec_start[0]["ts"], 3) \
                    if g1_exec_start and g1_exec_end else None
                if interrupted_error:
                    behavior = "in-flight-interrupted"
                elif execute_ok:
                    behavior = "statement-boundary-cancelled"
                else:
                    behavior = "driver-error-before-cancel"
                self.check(f"L.{name}.behaviorClassified",
                           behavior in ("in-flight-interrupted", "statement-boundary-cancelled")
                           or (not execute_ok and latency_operation_end is not None),
                           f"behavior {behavior} execute_ok {execute_ok} error {error_text[:120]} "
                           f"latency {latency_operation_end} baseline {baseline}")
                if behavior == "in-flight-interrupted":
                    self.check(f"L.{name}.interruptLatencyBound",
                               latency_execute_end is not None and latency_execute_end <= 2.0
                               and latency_operation_end is not None and latency_operation_end <= 2.5,
                               f"executeEnd {latency_execute_end}s operationEnd {latency_operation_end}s")
                self.assert_identities(f"L.{name}.retry", events, "retry", leaves, max_identities=1)
                retry_ok = retry.get("success") is True
                retry_gen = (retry.get("publicationAfter") or {}).get("generation")
                self.check(f"L.{name}.retrySuccess", retry_ok, json.dumps(retry.get("errors")))
                self.check(f"L.{name}.retryNewGeneration",
                           isinstance(retry_gen, str) and retry_gen and retry_gen != g1_gen,
                           f"{g1_gen} -> {retry_gen}")
                self.check(f"L.{name}.retryRows",
                           (retry.get("publicationAfter") or {}).get("rootRows") == expected_rows,
                           str(retry.get("publicationAfter")))
                if verify_rows:
                    if name == "postgres_slow_view":
                        self._verify_centers_rows(f"L.{name}.retryRowsDigest", rows_retry)
                    else:
                        self._verify_ordinary_rows(f"L.{name}.retryRowsDigest", rows_retry)
                retry_identities = self.identity_events(events, "retry")
                g1_identities = self.identity_events(events, "g1")
                retry_session = (retry_identities[0].get("session")
                                 if retry_identities else None)
                g1_session = g1_identities[0].get("session") if g1_identities else None
                self.check(f"L.{name}.newConnectionHealth",
                           bool(retry_identities) and bool(g1_identities)
                           and bool(retry_session)
                           and retry_identities[0].get("database")
                           == g1_identities[0].get("database")
                           and retry_identities[0].get("principal")
                           == g1_identities[0].get("principal"),
                           f"g1 {g1_identities[:1]} retry {retry_identities[:1]}")
                self.check(f"L.{name}.noLatePublish",
                           (mid.get("publicationAfter") or {}).get("generation") == g1_gen
                           and (retry.get("publicationAfter") or {}).get("generation") == retry_gen,
                           "late publication detected")
                evidence[name] = {
                    "behavior": behavior,
                    "executeOk": execute_ok,
                    "cancelError": error_text[:200],
                    "baselineExecuteSeconds": baseline,
                    "cancelToExecuteEndSeconds": latency_execute_end,
                    "cancelToOperationEndSeconds": latency_operation_end,
                    "rows": expected_rows,
                    "g1Generation": g1_gen,
                    "retryGeneration": retry_gen,
                    "retrySession": retry_session,
                    "sessionReused": bool(retry_session and retry_session == g1_session),
                    "inFlightSupported": behavior == "in-flight-interrupted",
                    "statementBoundary": behavior == "statement-boundary-cancelled",
                }
            self.evidence["L"] = evidence
            return {"ok": True}
        finally:
            self.drop_pg_slow_view(slow_info)

    # ------------------------------------------------------------- export race ---

    def _update_posting_one(self, postings_path: Path, delta_cents: int) -> None:
        conn = sqlite3.connect(str(postings_path))
        try:
            row = conn.execute("SELECT GrossCents FROM PayrollPostings WHERE PostingId = 1").fetchone()
            if row is None:
                raise HarnessError("posting 1 missing from SQLite fixture")
            target = int(row[0]) + delta_cents
            amount = recipe.cents_to_amount_text(target)
            with conn:
                conn.execute(
                    "UPDATE PayrollPostings SET GrossCents = ?, GrossAmount = ? WHERE PostingId = 1",
                    (target, amount))
        finally:
            conn.close()

    def _wait_for_file(self, path: Path, proc: subprocess.Popen, timeout: float) -> bool:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if path.exists():
                return True
            if proc.poll() is not None:
                return False
            time.sleep(0.01)
        return False

    def _parse_cli_refresh_output(self, text: str) -> dict | None:
        for line in reversed((text or "").splitlines()):
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                parsed = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(parsed, dict) and parsed.get("command") == "refresh":
                return parsed
        return None

    def _verify_csv_generation(self, cli_doc: Path, csv_path: Path, g1: str,
                               expected_entry: dict, domain: str,
                               expected_grand: int, label: str) -> list[list]:
        export_csv = subprocess.run(
            [self.cli, "export", str(cli_doc), "--format", "csv",
             "--generation", g1, "--out", str(csv_path)],
            capture_output=True, text=True, env=_cli_env(), timeout=60)
        self.check(f"{label}.exit", export_csv.returncode == 0,
                   live.sanitize(export_csv.stderr or export_csv.stdout)[:300])
        self.check(f"{label}.exists", csv_path.exists() and csv_path.stat().st_size > 0,
                   "pinned CSV was not written")
        csv_text = csv_path.read_text(encoding="utf-8")
        reader = list(csv.reader(io.StringIO(csv_text)))
        self.check(f"{label}.rowCount", len(reader) == expected_entry["rows"] + 1,
                   f"observed {len(reader) - 1} rows")
        desc = subprocess.run([self.cli, "describe", str(cli_doc), "--json"],
                              capture_output=True, text=True, env=_cli_env(), timeout=60)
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
        self.verify_rows(f"{label}.digest", csv_payload, expected_entry, domain,
                         oracle.ALLOCATION_COLS, "allocation")
        gross_idx = next(i for i, column in enumerate(columns) if column["key"] == "gross_cents")
        csv_sum = sum(int(row[gross_idx]) for row in csv_rows)
        self.check(f"{label}.total", csv_sum == expected_grand,
                   f"observed {csv_sum} expected {expected_grand}")
        return csv_rows

    def _pinned_result_sum(self, cli_doc: Path, generation: str | None, label: str,
                           expected_grand: int, expected_rows: int,
                           allow_refusal: bool = False) -> str:
        args = [self.cli, "result", str(cli_doc), "--format", "json"]
        if generation is not None:
            args += ["--generation", generation]
        result = subprocess.run(args, capture_output=True, text=True, env=_cli_env(), timeout=60)
        if result.returncode == 0:
            payload = json.loads(result.stdout)
            cols = [c["key"] for c in payload["columns"]]
            total = sum(int(row[cols.index("gross_cents")]) for row in payload["rows"])
            self.check(f"{label}.rows", payload.get("rowCount") == expected_rows,
                       f"observed {payload.get('rowCount')} expected {expected_rows}")
            self.check(f"{label}.total", total == expected_grand,
                       f"observed {total} expected {expected_grand}")
            return "retained"
        if allow_refusal:
            combined = result.stdout + "\n" + result.stderr
            code = next((candidate for candidate in ("E_GENERATION", "E_STALE")
                         if candidate in combined), None)
            self.check(f"{label}.explicitRefusal", code is not None,
                       f"refused without explicit generation error: {live.sanitize(combined)[:200]}")
            return f"explicit {code}"
        raise HarnessError(f"{label}: pinned result failed: {live.sanitize(result.stderr or result.stdout)[:300]}")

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

        postings_path = doc_dir / "payroll-postings.sqlite3"
        self._update_posting_one(postings_path, 1000)
        expected_g1 = self.expected["flagship"]
        g1_grand = expected_g1["summary"]["grandTotalCents"]
        g2_grand = g1_grand + 1000
        node_entry = expected_g1["nodes"]["PayrollAllocation"]
        flagship_domain = _domain(self.scale, "flagship-base.PayrollAllocation")

        race_dir = self.unique_dir("G-race-export")
        signal_path = race_dir / "g2-at-publish-gate"
        release_path = race_dir / "g2-release"
        files = self.write_scenario_files(
            "G-race-g2",
            {},
            [{
                "alias": "G2", "kind": "cli",
                "cliArguments": ["refresh", str(doc), "--json"],
                "cliEnvironment": {
                    "MAD_CLI_MESSAGES": str(live.repo_root() / "CLI" / "Resources" / "Messages.json")},
                "hold": {"point": "publish-before-commit",
                         "signalFile": str(signal_path),
                         "releaseFile": str(release_path)},
            }],
            identity=False, watchdog=120)
        g2_proc = subprocess.Popen(
            [str(self.harness), str(files["scenario_path"])],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        g2_stdout = g2_stderr = ""
        try:
            held = self._wait_for_file(signal_path, g2_proc, 30.0)
            self.check("G.g2HeldAtPublishGate", held and g2_proc.poll() is None,
                       "G2 did not reach the publish-before-commit gate")
            g2_events_before = [json.loads(line) for line in
                                files["events_path"].read_text(encoding="utf-8").splitlines()
                                if line.strip()] if files["events_path"].exists() else []
            self.check("G.g2GateEventObserved",
                       any(e.get("event") == "gate-enter" and e.get("alias") == "G2"
                           and e.get("point") == "publish-before-commit"
                           for e in g2_events_before),
                       "publish gate event missing")

            # Pinned G1 CSV / JSON report / PDF and unpinned read while G2 is held
            # before its publication commit.
            csv_path = race_dir / "g1.csv"
            csv_rows = self._verify_csv_generation(doc, csv_path, g1, node_entry,
                                                   flagship_domain, g1_grand, "G.g1Csv")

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
            unpinned = self._pinned_result_sum(doc, None, "G.cachedWhileG2Held",
                                               g1_grand, self.flagship_rows)
            self.check("G.cachedStillG1", unpinned == "retained", unpinned)
            reopened = self._pinned_result_sum(doc, g1, "G.reopenedPinnedG1WhileHeld",
                                               g1_grand, self.flagship_rows)
            self.check("G.reopenedStillG1", reopened == "retained", reopened)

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
            self.check("G.g2StillHeldAfterExports", g2_proc.poll() is None,
                       "G2 left the gate before the pinned exports completed")
        finally:
            if not release_path.exists():
                _private_write(release_path, "release\n")
            try:
                g2_stdout, g2_stderr = g2_proc.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                g2_proc.kill()
                g2_stdout, g2_stderr = g2_proc.communicate()
        self.check("G.g2HarnessExit", g2_proc.returncode == 0,
                   live.sanitize((g2_stderr or g2_stdout or "")[:300]))
        g2_result = self.parse_scenario_output(
            files,
            files["output_path"].read_text(encoding="utf-8"),
            files["events_path"].read_text(encoding="utf-8"))
        g2_op = g2_result["output"]["operations"]["G2"]
        self.check("G.g2CliSuccess", g2_op.get("success") is True
                   and g2_op.get("cliExitCode") == 0,
                   json.dumps(g2_op.get("errors")))
        g2_events = g2_result["events"]
        self.check("G.g2GateReleased",
                   len(self._find_event(g2_events, "gate-enter", alias="G2",
                                        point="publish-before-commit")) == 1
                   and len(self._find_event(g2_events, "gate-exit", alias="G2",
                                            point="publish-before-commit")) == 1,
                   "publish gate was not crossed exactly once")
        g2_info = self._parse_cli_refresh_output(g2_stdout)
        self.check("G.g2InfoPresent", g2_info is not None,
                   live.sanitize(g2_stdout[:300]))
        self.check("G.g2Published", bool(g2_info) and g2_info.get("ok") is True
                   and g2_info.get("published") is True,
                   json.dumps((g2_info or {}).get("error", {})))
        g2 = ((g2_info or {}).get("available") or {}).get("generation")
        self.check("G.g2NewGeneration", isinstance(g2, str) and bool(g2) and g2 != g1,
                   f"g1 {g1} g2 {g2}")
        current_state = self._pinned_result_sum(doc, None, "G.currentAfterG2",
                                                g2_grand, self.flagship_rows)
        self.check("G.currentShowsG2", current_state == "retained", current_state)
        pinned_after = self._pinned_result_sum(doc, g1, "G.pinnedG1AfterG2",
                                               g1_grand, self.flagship_rows,
                                               allow_refusal=True)

        # Second phase: hold G2 inside the publication commit after the stable map
        # write.  Pinned reads of the previous generation must still see G1 (or
        # refuse explicitly), and a reopened unpinned read must never see G2 partial.
        doc2 = self.copy_sqlite_doc("G-race-inside", "flagship")
        proc2 = subprocess.run([self.cli, "refresh", str(doc2), "--json"],
                               capture_output=True, text=True, env=env, timeout=60)
        self.check("G.inside.g1RefreshExit", proc2.returncode == 0,
                   live.sanitize(proc2.stderr or proc2.stdout)[:300])
        g1b_info = json.loads(proc2.stdout)
        g1b = (g1b_info.get("available") or {}).get("generation")
        self.check("G.inside.g1Token", isinstance(g1b, str) and bool(g1b), str(g1b))
        self._update_posting_one(doc2.parent / "payroll-postings.sqlite3", 1000)
        race2 = self.unique_dir("G-race-inside-export")
        signal2 = race2 / "g2-in-commit"
        release2 = race2 / "g2-in-commit-release"
        files2 = self.write_scenario_files(
            "G-race-inside",
            {},
            [{
                "alias": "G2", "kind": "cli",
                "cliArguments": ["refresh", str(doc2), "--json"],
                "cliEnvironment": {
                    "MAD_CLI_MESSAGES": str(live.repo_root() / "CLI" / "Resources" / "Messages.json")},
                "hold": {"point": "publish-commit-after-write",
                         "signalFile": str(signal2),
                         "releaseFile": str(release2)},
            }],
            identity=False, watchdog=120)
        proc2_harness = subprocess.Popen(
            [str(self.harness), str(files2["scenario_path"])],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        out2 = err2 = ""
        try:
            held2 = self._wait_for_file(signal2, proc2_harness, 30.0)
            self.check("G.inside.heldAfterCommitWrite", held2 and proc2_harness.poll() is None,
                       "G2 did not reach the post-write commit gate")
            inside_csv = race2 / "g1-inside.csv"
            self._verify_csv_generation(doc2, inside_csv, g1b, node_entry,
                                        flagship_domain, g1_grand, "G.inside.g1Csv")
            reopened2 = self._pinned_result_sum(doc2, g1b, "G.inside.reopenedPinnedG1",
                                                g1_grand, self.flagship_rows)
            self.check("G.inside.pinnedG1Retained", reopened2 == "retained", reopened2)
            current_inside = self._pinned_result_sum(doc2, None, "G.inside.unpinnedWhileCommit",
                                                     g1_grand, self.flagship_rows)
            self.check("G.inside.unpinnedNotG2", current_inside == "retained", current_inside)
            self.check("G.inside.stillHeld", proc2_harness.poll() is None,
                       "G2 left the commit gate before reads finished")
        finally:
            if not release2.exists():
                _private_write(release2, "release\n")
            try:
                out2, err2 = proc2_harness.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                proc2_harness.kill()
                out2, err2 = proc2_harness.communicate()
        self.check("G.inside.harnessExit", proc2_harness.returncode == 0,
                   live.sanitize((err2 or out2 or "")[:300]))
        g2b_info = self._parse_cli_refresh_output(out2)
        g2b = ((g2b_info or {}).get("available") or {}).get("generation")
        self.check("G.inside.g2Published", bool(g2b_info) and g2b_info.get("published") is True
                   and isinstance(g2b, str) and g2b and g2b != g1b,
                   f"g1 {g1b} g2 {g2b}")
        final2 = self._pinned_result_sum(doc2, None, "G.inside.currentAfterG2",
                                         g2_grand, self.flagship_rows)
        self.check("G.inside.currentShowsG2", final2 == "retained", final2)
        pinned2 = self._pinned_result_sum(doc2, g1b, "G.inside.pinnedG1AfterG2",
                                          g1_grand, self.flagship_rows,
                                          allow_refusal=True)

        self.evidence["G"] = {
            "g1": g1, "g2": g2, "g1GrandCents": g1_grand, "g2GrandCents": g2_grand,
            "g1CsvRows": len(csv_rows), "g1ReportShowsG1": True,
            "g2OverlappedExports": True, "pinnedG1AfterG2": pinned_after,
            "g2HeldAtPublishBeforeCommit": True,
            "insideCommit": {"g1": g1b, "g2": g2b,
                             "pinnedG1AfterG2": pinned2},
        }
        return True

    # ------------------------------------------------------------------ runner ---

    def run(self, only: str | None = None) -> dict:
        scenario_keys = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L"]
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
            ("H", self.scenario_h_composed_race),
            ("I", self.scenario_i_ordinary_race),
            ("J", self.scenario_j_live_overlap),
            ("K", self.scenario_k_late_credential_document_switch),
            ("L", self.scenario_l_live_driver_cancellation),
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
