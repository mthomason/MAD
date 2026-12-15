#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Explicit CLI and ``mad serve`` surface evidence for live overlap, pinned export and cancellation.

The harness scenarios prove the engine and native document operation contracts.
This opt-in driver exercises the two command-line surfaces separately:

* native one-shot ``mad refresh`` / ``mad export`` against the live documents,
  including two concurrently refreshing live processes and a pinned generation
  export;
* the long-lived ``mad serve`` NDJSON protocol, including pinned exports across
  a competing publication, live per-source credentials, node-result reads and
  two concurrent serve sessions.

Cancellation surfaces that do not exist are recorded as UNSUPPORTED rather than
simulated.  Every output is sanitized; passwords live only in private files
under the state directory and are never written to argv, logs or evidence.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import queue
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path

LIB_DIR = Path(__file__).resolve().parent
REPO_ROOT = LIB_DIR.parent.parent.parent
sys.path.insert(0, str(LIB_DIR))
sys.path.insert(0, str(LIB_DIR.parent / "madql"))

import payroll_harness as harness_mod  # noqa: E402
import payroll_large as large  # noqa: E402
import payroll_live as live  # noqa: E402
import payroll_madql as madql  # noqa: E402
import payroll_oracle as oracle  # noqa: E402
import payroll_recipe as recipe  # noqa: E402
import payroll_samples as samples  # noqa: E402


class SurfaceError(RuntimeError):
    pass


def _private_write(path: Path, data: bytes | str, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    payload = data.encode("utf-8") if isinstance(data, str) else data
    temporary = path.with_name(path.name + ".tmp")
    fd = os.open(str(temporary), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        os.write(fd, payload)
        os.fchmod(fd, mode)
    finally:
        os.close(fd)
    os.replace(temporary, path)


def _cli_env() -> dict:
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(REPO_ROOT / "CLI" / "Resources" / "Messages.json"))
    return env


def _sanitize(text: str) -> str:
    return live.sanitize(text or "")


def _csv_grand_total(path: Path) -> tuple[int, int]:
    rows = 0
    total = 0
    with open(path, "r", encoding="utf-8", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader, None)
        if header is None:
            raise SurfaceError("CSV export is empty")
        index = None
        for i, name in enumerate(header):
            if name.replace('"', '').split(".")[-1] in ("GrossCents", "gross_cents"):
                index = i
                break
        if index is None:
            raise SurfaceError(f"GrossCents column missing from CSV header {header}")
        for row in reader:
            if not row:
                continue
            rows += 1
            total += int(row[index])
    return rows, total


def _sqlite_update_posting_one(postings_path: Path, delta_cents: int) -> None:
    connection = sqlite3.connect(str(postings_path))
    try:
        row = connection.execute(
            "SELECT GrossCents FROM PayrollPostings WHERE PostingId = 1").fetchone()
        if row is None:
            raise SurfaceError("posting 1 missing from SQLite fixture")
        target = int(row[0]) + delta_cents
        with connection:
            connection.execute(
                "UPDATE PayrollPostings SET GrossCents = ?, GrossAmount = ? WHERE PostingId = 1",
                (target, recipe.cents_to_amount_text(target)))
    finally:
        connection.close()


def _provision_surface_context(work_dir: Path, name: str, bindings: dict,
                               target_map: dict, cli: Path) -> dict:
    directory = work_dir / name
    secrets = directory / "secrets"
    secrets.mkdir(parents=True, mode=0o700, exist_ok=True)
    os.chmod(directory, 0o700)
    os.chmod(secrets, 0o700)
    bindings_path = directory / "bindings.json"
    map_path = directory / "map.json"
    _private_write(bindings_path, json.dumps(bindings, indent="\t") + "\n")
    proc = subprocess.run(
        [str(cli), "credentials", "template", "--bindings", str(bindings_path),
         "--out", str(map_path), "--json"],
        capture_output=True, text=True, env=_cli_env(), timeout=60, check=False)
    if proc.returncode != 0:
        raise SurfaceError(f"credentials template {name}: exit {proc.returncode}: "
                           f"{_sanitize(proc.stderr or proc.stdout)[:300]}")
    receipt = json.loads(proc.stdout)
    map_data = json.loads(map_path.read_text(encoding="utf-8"))
    for profile in map_data.get("profiles", []):
        profile["enabled"] = True
    _private_write(map_path, json.dumps(map_data, indent="\t") + "\n")
    version_by_id = {profile["id"]: profile.get("versionId")
                     for profile in map_data.get("profiles", [])}
    for entry in receipt.get("profiles", []):
        source = entry["source"]
        target = target_map[source]
        envelope = {
            "version": 1,
            "profileId": entry["profile"],
            "versionId": version_by_id.get(entry["profile"]),
            "endpointSha256": entry["fingerprint"],
            "user": target["username"],
            "password": target["password"],
        }
        _private_write(secrets / entry["secretRef"], json.dumps(envelope, indent="\t") + "\n")
    return {"bindings": bindings_path, "map": map_path, "secrets": secrets}


def _provision_document_context(doc: Path, targets_by_name: dict, cli: Path,
                                work_dir: Path, name: str, fallback_target: dict | None = None) -> dict:
    """Builds a service map whose document bindings pin the explicit prefer policy.

    The document template defaults every network endpoint to verify-full; the
    local lab servers present container certificates, so a preview refresh
    with ``--transport prefer`` needs a binding that names the same policy.
    """
    directory = work_dir / name
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    map_path = directory / "map.json"
    secrets = directory / "secrets"
    secrets.mkdir(parents=True, mode=0o700, exist_ok=True)
    os.chmod(directory, 0o700)
    os.chmod(secrets, 0o700)
    proc = subprocess.run(
        [str(cli), "credentials", "template", str(doc), "--out", str(map_path), "--json"],
        capture_output=True, text=True, env=_cli_env(), timeout=60, check=False)
    if proc.returncode != 0:
        raise SurfaceError(f"document credentials template {name}: exit {proc.returncode}: "
                           f"{_sanitize(proc.stderr or proc.stdout)[:300]}")
    receipt = json.loads(proc.stdout)
    entries = receipt.get("profiles", [])
    bindings = {}
    targets = {}
    for entry in entries:
        source = entry["source"]
        target = targets_by_name.get(source) or fallback_target
        if target is None:
            raise SurfaceError(f"no target credential for document source {source!r}")
        bindings[source] = _binding_for_target(target)
        targets[source] = target
    pre_dir = directory / "prefer-template"
    pre_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
    pre_bindings = pre_dir / "bindings.json"
    pre_map = pre_dir / "map.json"
    _private_write(pre_bindings, json.dumps(bindings, indent="\t") + "\n")
    pre_proc = subprocess.run(
        [str(cli), "credentials", "template", "--bindings", str(pre_bindings),
         "--out", str(pre_map), "--json"],
        capture_output=True, text=True, env=_cli_env(), timeout=60, check=False)
    if pre_proc.returncode != 0:
        raise SurfaceError(f"prefer template {name}: exit {pre_proc.returncode}: "
                           f"{_sanitize(pre_proc.stderr or pre_proc.stdout)[:300]}")
    pre_receipt = json.loads(pre_proc.stdout)
    prefer_fingerprints = {entry["source"]: entry["fingerprint"]
                           for entry in pre_receipt.get("profiles", [])}
    map_data = json.loads(map_path.read_text(encoding="utf-8"))
    source_by_profile = {entry["profile"]: entry["source"] for entry in entries}
    for profile in map_data.get("profiles", []):
        source = source_by_profile.get(profile.get("id"))
        endpoint = profile.get("endpoint")
        if source is None or not isinstance(endpoint, dict):
            continue
        endpoint["transportMode"] = "prefer"
        profile["enabled"] = True
    for binding in map_data.get("bindings", []):
        source = source_by_profile.get(binding.get("profileId"))
        if source is None or not isinstance(binding.get("endpoint"), dict):
            continue
        binding["endpoint"]["transportMode"] = "prefer"
    _private_write(map_path, json.dumps(map_data, indent="\t") + "\n")
    version_by_id = {profile["id"]: profile.get("versionId")
                     for profile in map_data.get("profiles", [])}
    for entry in entries:
        source = entry["source"]
        target = targets[source]
        envelope = {
            "version": 1,
            "profileId": entry["profile"],
            "versionId": version_by_id.get(entry["profile"]),
            "endpointSha256": prefer_fingerprints[source],
            "user": target["username"],
            "password": target["password"],
        }
        _private_write(secrets / entry["secretRef"],
                       json.dumps(envelope, indent="\t") + "\n")
    return {"bindings": None, "map": map_path, "secrets": secrets}


def _binding_for_target(target: dict) -> dict:
    return {
        "driver": target["driver"],
        "host": target["host"],
        "port": int(target["port"]),
        "database": target["database"],
        "transport": "prefer",
    }


def _parse_cli_json(text: str) -> dict | None:
    for line in reversed((text or "").splitlines()):
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            return json.loads(line)
        except json.JSONDecodeError:
            continue
    return None


class ServeClient:
    """One NDJSON ``mad serve`` session; request payloads are never logged."""

    def __init__(self, cli: Path, env: dict):
        self.cli = cli
        self.env = env
        self.proc = subprocess.Popen(
            [str(cli), "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True, bufsize=1, env=env)
        self.queue: queue.Queue = queue.Queue()
        self.next_id = 0
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _read(self) -> None:
        try:
            for line in self.proc.stdout:
                self.queue.put(line)
        finally:
            self.queue.put(None)

    def call(self, method: str, params: dict | None = None, timeout: float = 180.0) -> dict:
        self.next_id += 1
        request_id = self.next_id
        payload = json.dumps({"id": request_id, "method": method,
                              "params": params or {}}, ensure_ascii=False)
        try:
            self.proc.stdin.write(payload + "\n")
            self.proc.stdin.flush()
        except BrokenPipeError as error:
            raise SurfaceError(f"serve exited before {method}") from error
        try:
            line = self.queue.get(timeout=timeout)
        except queue.Empty as error:
            raise SurfaceError(f"serve timed out answering {method}") from error
        if line is None:
            raise SurfaceError(f"serve exited before answering {method}")
        response = json.loads(line)
        if response.get("id") != request_id:
            raise SurfaceError(f"serve response id mismatch for {method}")
        return response

    def close(self) -> None:
        if self.proc.poll() is None:
            try:
                self.call("shutdown", timeout=30)
            except Exception:  # noqa: BLE001
                pass
            try:
                self.proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=10)


class SurfaceRunner:
    def __init__(self, state: Path, cli: Path, harness: Path, run_dir: Path,
                 scale: str | None = None):
        self.state = state
        self.cli = cli
        self.harness = harness
        self.run_dir = run_dir
        credentials = json.loads((state / "credentials.json").read_text(encoding="utf-8"))
        self.credentials = credentials
        self.targets = credentials["targets"]
        for target in self.targets.values():
            password = target.get("password")
            if password:
                live.SECRETS.add(password)
        self.scale = scale or credentials.get("scale", "small")
        expected_path = state / f"expected-{self.scale}.json"
        if not expected_path.exists():
            raise SurfaceError(f"expected fixture missing: {expected_path}")
        self.expected = json.loads(expected_path.read_text(encoding="utf-8"))
        self.results = {
            "ok": False,
            "scale": self.scale,
            "cases": {},
            "checks": [],
            "evidence": {},
            "commands": [],
        }
        self.case_failures: dict[str, list[str]] = {}

    def check(self, name: str, ok: bool, detail: str = "", case: str | None = None) -> bool:
        record = {"name": name, "ok": bool(ok), "detail": _sanitize(detail)[:1000]}
        self.results["checks"].append(record)
        if case and not ok:
            self.case_failures.setdefault(case, []).append(name)
        return bool(ok)

    def set_case(self, name: str, status: str, detail: str | None = None) -> None:
        entry = {"status": status}
        failures = self.case_failures.get(name, [])
        if failures:
            entry["failures"] = failures[:50]
        if detail:
            entry["detail"] = _sanitize(detail)[:1500]
        self.results["cases"][name] = entry

    def record_command(self, label: str, command: list[str], timed: dict) -> None:
        self.results["commands"].append({
            "label": label,
            "command": [_sanitize(part).replace(str(self.state), "<state>")
                        .replace(str(REPO_ROOT), "<repo>") for part in command],
            "exitCode": timed.get("exitCode"),
            "wallSeconds": timed.get("wallSeconds"),
            "timeRealSeconds": timed.get("timeRealSeconds"),
            "peakRssBytes": timed.get("peakRssBytes"),
        })

    # ------------------------------------------------------- CLI one-shot ---

    def _run_timed(self, command: list[str], timeout: float = 180.0) -> dict:
        return large._time_command(command, env=_cli_env(), timeout=timeout)

    def run_cli_live(self) -> dict:
        case = "cliNativeEngine"
        try:
            expected = self.expected["flagship"]
            expected_rows = expected["nodes"]["PayrollAllocation"]["rows"]
            expected_grand = expected["summary"]["grandTotalCents"]
            base_mapping = samples.LIVE_VARIANTS["base"]
            leaf_targets = {}
            for logical_name, source_key in samples.LEAF_SOURCE_KEYS.items():
                if source_key not in ("postings", "employees", "assignments", "centers"):
                    continue
                leaf_targets[logical_name] = self.targets[base_mapping[source_key]]
            doc_dir = self.run_dir / "cli-live"
            doc_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
            doc = doc_dir / samples.FAMILY_FILES["flagship"]
            shutil.copyfile(self.state / "samples" / "live" / samples.FAMILY_FILES["flagship"], doc)
            context = _provision_document_context(
                doc, leaf_targets, self.cli, self.run_dir, "cli-live-context")
            common = ["--credential-map", str(context["map"]),
                      "--credential-dir", str(context["secrets"]),
                      "--transport", "prefer"]
            refresh_cmd = [str(self.cli), "refresh", str(doc), "--json"] + common
            timed = self._run_timed(refresh_cmd, timeout=240)
            self.record_command("cli.liveFlaghshipRefresh", refresh_cmd, timed)
            self.check("cli.liveRefreshExit", timed["exitCode"] == 0 and not timed["timedOut"],
                       f"exit {timed['exitCode']} timedOut {timed['timedOut']} "
                       f"{_sanitize(timed['stderr'])[:300]}", case=case)
            info = _parse_cli_json(timed["stdout"])
            self.check("cli.liveRefreshJson", isinstance(info, dict), _sanitize(timed["stdout"])[:300],
                       case=case)
            self.check("cli.liveRefreshOk", bool(info) and info.get("ok") is True
                       and (info.get("attempt") or {}).get("status") == "ok",
                       json.dumps((info or {}).get("error")), case=case)
            row_count = (info or {}).get("attempt", {}).get("rowCount")
            self.check("cli.liveRows", row_count == expected_rows,
                       f"observed {row_count} expected {expected_rows}", case=case)
            # A transport override on a one-shot network refresh is explicitly a
            # session-only preview: local lab servers use a non-system certificate,
            # so the one-shot CLI must not publish it over the saved document.
            self.check("cli.liveTransportOverrideIsPreview",
                       bool(info) and info.get("published") is False
                       and info.get("available") is None,
                       json.dumps(info), case=case)

            csv_path = doc_dir / "live-g1.csv"
            export_cmd = [str(self.cli), "export", str(doc), "--format", "csv",
                          "--cached",
                          "--out", str(csv_path), "--json"]
            timed_export = self._run_timed(export_cmd, timeout=120)
            self.record_command("cli.previewNotPublishedExport", export_cmd, timed_export)
            self.check("cli.previewNotPublishedExportRefused",
                       timed_export["exitCode"] != 0 and not csv_path.exists(),
                       f"exit {timed_export['exitCode']} exists {csv_path.exists()} "
                       f"{_sanitize(timed_export['stderr'] or timed_export['stdout'])[:200]}",
                       case=case)

            # Concurrent one-shot live refreshes: flagship (four servers) and a
            # slow alt-centers view on PostgreSQL A (different login/database).
            runner = harness_mod.HarnessRunner(self.state, self.scale, str(self.cli), self.harness)
            slow_info = None
            try:
                slow_doc, slow_info = runner.build_single_live_centers_doc(
                    "cli-slow", "alt_centers", "mad_payroll_slow_centers", 3.0)
                alt_target = self.targets["alt_centers"]
                flagship_dir = self.run_dir / "cli-overlap-flagship"
                flagship_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
                flagship_doc = flagship_dir / samples.FAMILY_FILES["flagship"]
                shutil.copyfile(
                    self.state / "samples" / "live" / samples.FAMILY_FILES["flagship"],
                    flagship_doc)
                overlap_flagship_context = _provision_document_context(
                    flagship_doc, leaf_targets, self.cli, self.run_dir,
                    "cli-overlap-flagship-context")
                slow_dir = self.run_dir / "cli-overlap-slow"
                slow_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
                slow_copy = slow_dir / slow_doc.name
                shutil.copyfile(slow_doc, slow_copy)
                alt_context = _provision_document_context(
                    slow_copy, {}, self.cli, self.run_dir, "cli-alt-context",
                    fallback_target=alt_target)
                flagship_cmd = [
                    str(self.cli), "refresh", str(flagship_doc), "--json",
                    "--credential-map", str(overlap_flagship_context["map"]),
                    "--credential-dir", str(overlap_flagship_context["secrets"]),
                    "--transport", "prefer"]
                slow_cmd = [
                    str(self.cli), "refresh", str(slow_copy), "--json",
                    "--credential-map", str(alt_context["map"]),
                    "--credential-dir", str(alt_context["secrets"]), "--transport", "prefer"]
                barrier = threading.Barrier(2)
                outcomes = {}

                def launch(key: str, command: list[str]) -> None:
                    barrier.wait(timeout=30)
                    started = time.monotonic()
                    proc = subprocess.Popen(command, stdout=subprocess.PIPE,
                                            stderr=subprocess.PIPE, text=True,
                                            env=_cli_env())
                    stdout, stderr = proc.communicate(timeout=240)
                    ended = time.monotonic()
                    outcomes[key] = {
                        "exitCode": proc.returncode, "stdout": stdout, "stderr": stderr,
                        "started": started, "ended": ended,
                    }

                threads = [
                    threading.Thread(target=launch, args=("flagship", flagship_cmd)),
                    threading.Thread(target=launch, args=("slow", slow_cmd)),
                ]
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join(timeout=300)
                self.results["commands"].extend([
                    {"label": "cli.overlapFlagship", "command": [_sanitize(p) for p in flagship_cmd],
                     "exitCode": outcomes.get("flagship", {}).get("exitCode")},
                    {"label": "cli.overlapSlow", "command": [_sanitize(p) for p in slow_cmd],
                     "exitCode": outcomes.get("slow", {}).get("exitCode")},
                ])
                f_out = outcomes.get("flagship", {})
                s_out = outcomes.get("slow", {})
                self.check("cli.overlapFlagshipExit", f_out.get("exitCode") == 0,
                           _sanitize(f_out.get("stderr"))[:300], case=case)
                self.check("cli.overlapSlowExit", s_out.get("exitCode") == 0,
                           _sanitize(s_out.get("stderr"))[:300], case=case)
                f_info = _parse_cli_json(f_out.get("stdout", "")) or {}
                s_info = _parse_cli_json(s_out.get("stdout", "")) or {}
                f_attempt = f_info.get("attempt") or {}
                s_attempt = s_info.get("attempt") or {}
                self.check("cli.overlapFlagshipRows",
                           f_info.get("ok") is True and f_info.get("published") is False
                           and f_attempt.get("rowCount") == expected_rows,
                           json.dumps(f_info)[:400], case=case)
                self.check("cli.overlapSlowRows",
                           s_info.get("ok") is True and s_info.get("published") is False
                           and s_attempt.get("rowCount") == 40,
                           json.dumps(s_info)[:400], case=case)
                self.check("cli.overlapActualInFlight",
                           bool(f_out and s_out)
                           and max(f_out["started"], s_out["started"])
                           < min(f_out["ended"], s_out["ended"]),
                           f"flagship {f_out.get('started')}..{f_out.get('ended')} "
                           f"slow {s_out.get('started')}..{s_out.get('ended')}", case=case)
                self.results["evidence"]["cliOverlap"] = {
                    "flagshipRows": f_attempt.get("rowCount"),
                    "flagshipPublished": f_info.get("published"),
                    "slowRows": s_attempt.get("rowCount"),
                    "slowPublished": s_info.get("published"),
                    "flagshipStart": f_out.get("started"),
                    "flagshipEnd": f_out.get("ended"),
                    "slowStart": s_out.get("started"),
                    "slowEnd": s_out.get("ended"),
                    "overlapSeconds": max(0.0, min(f_out["ended"], s_out["ended"])
                                          - max(f_out["started"], s_out["started"]))
                    if f_out and s_out else 0.0,
                }
            finally:
                runner.drop_pg_slow_view(slow_info)
            self.results["evidence"]["cliNative"] = {
                "previewRows": row_count,
                "published": False,
                "publishedPreviewReason": "explicit --transport prefer override is session-only",
                "peakRssBytes": timed.get("peakRssBytes"),
                "wallSeconds": timed.get("wallSeconds"),
            }
            self.set_case(case, "PASS" if not self.case_failures.get(case) else "FAIL")
            # One-shot `mad refresh` has no cancellation surface.
            self.check("cli.cancelSurfaceAbsent", True,
                       "one-shot mad refresh exposes no cancel command/option", case="cliCancellation")
            self.set_case("cliCancellation", "UNSUPPORTED",
                          "The one-shot CLI refresh has no documented cancellation request; "
                          "graceful cancellation is exercised through the engine harness (scenario L) "
                          "and is absent from this surface.")
            return self.results["evidence"]["cliNative"]
        except Exception as error:  # noqa: BLE001
            self.check("cli.runner", False, f"{type(error).__name__}: {error}", case=case)
            self.set_case(case, "FAIL")
            raise

    # ------------------------------------------------------------ serve ---

    def _serve_open_document_info(self, client: ServeClient, doc: Path) -> tuple[str, dict]:
        opened = client.call("open", {"path": str(doc)})
        if not opened.get("ok") or not isinstance(opened.get("result"), dict):
            raise SurfaceError(f"serve open failed: {opened}")
        handle = opened["result"]["handle"]
        info = client.call("document-info", {"handle": handle})
        if not info.get("ok"):
            raise SurfaceError(f"serve document-info failed: {info}")
        return handle, info["result"]

    def _serve_source_credentials(self, info: dict, variant: str = "base") -> dict:
        mapping = samples.LIVE_VARIANTS[variant]
        credentials = {}
        found = False
        for query in info.get("queries", []):
            name = query.get("name") or ""
            source_key = samples.LEAF_SOURCE_KEYS.get(name)
            if source_key is None:
                continue
            target = self.targets[mapping[source_key]]
            credentials[str(query["id"])] = f"{target['username']}:{target['password']}"
            found = True
        if not found:
            raise SurfaceError("no live leaf query names matched the sample mapping")
        return credentials

    def run_serve_sqlite(self) -> dict:
        case = "servePinnedExport"
        expected = self.expected["flagship"]
        expected_rows = expected["nodes"]["PayrollAllocation"]["rows"]
        g1_grand = expected["summary"]["grandTotalCents"]
        g2_grand = g1_grand + 1000
        directory = self.run_dir / "serve-sqlite"
        shutil.copytree(self.state / "samples" / "sqlite", directory)
        doc = directory / samples.FAMILY_FILES["flagship"]
        clients: list[ServeClient] = []
        try:
            client_a = ServeClient(self.cli, _cli_env())
            clients.append(client_a)
            handle_a, info_a = self._serve_open_document_info(client_a, doc)
            self.check("serve.sqlite.composed", info_a.get("composed") is True,
                       json.dumps(info_a)[:300], case=case)
            refreshed = client_a.call("refresh", {"handle": handle_a})
            self.check("serve.sqlite.g1Ok",
                       refreshed.get("ok") is True and refreshed["result"].get("published") is True,
                       json.dumps(refreshed)[:400], case=case)
            g1 = (refreshed.get("result") or {}).get("generation")
            self.check("serve.sqlite.g1Rows",
                       (refreshed.get("result") or {}).get("rowCount") == expected_rows,
                       json.dumps(refreshed.get("result")), case=case)
            node_summary = client_a.call("node-result",
                                         {"handle": handle_a, "summary": True})
            self.check("serve.sqlite.nodeSummary",
                       node_summary.get("ok") is True
                       and node_summary["result"].get("generation") == g1
                       and node_summary["result"].get("rowCount") == expected_rows,
                       json.dumps(node_summary)[:300], case=case)

            g1_path = directory / "serve-g1.csv"
            g1_export = client_a.call("export", {
                "handle": handle_a, "format": "csv", "generation": g1,
                "path": str(g1_path)})
            self.check("serve.sqlite.pinnedG1Export",
                       g1_export.get("ok") is True
                       and g1_export["result"].get("generation") == g1
                       and g1_path.exists(), json.dumps(g1_export)[:300], case=case)
            rows, total = _csv_grand_total(g1_path) if g1_path.exists() else (0, 0)
            self.check("serve.sqlite.pinnedG1Content",
                       rows == expected_rows and total == g1_grand,
                       f"rows {rows} total {total} expected {g1_grand}", case=case)

            _sqlite_update_posting_one(directory / "payroll-postings.sqlite3", 1000)
            refresh_cmd = [str(self.cli), "refresh", str(doc), "--json"]
            timed = self._run_timed(refresh_cmd, timeout=120)
            self.record_command("serve.competingCliRefresh", refresh_cmd, timed)
            competitor = _parse_cli_json(timed["stdout"]) or {}
            g2 = ((competitor.get("available") or {}).get("generation"))
            self.check("serve.sqlite.competingG2",
                       timed["exitCode"] == 0 and competitor.get("published") is True
                       and isinstance(g2, str) and g2 != g1,
                       f"exit {timed['exitCode']} g2 {g2}", case=case)

            g1b_path = directory / "serve-g1-after-competing.csv"
            g1b_export = client_a.call("export", {
                "handle": handle_a, "format": "csv", "generation": g1,
                "path": str(g1b_path)})
            self.check("serve.sqlite.inMemoryPinnedG1",
                       g1b_export.get("ok") is True
                       and g1b_export["result"].get("generation") == g1
                       and g1b_path.exists(), json.dumps(g1b_export)[:300], case=case)
            rows_b, total_b = _csv_grand_total(g1b_path) if g1b_path.exists() else (0, 0)
            self.check("serve.sqlite.inMemoryPinnedG1Content",
                       total_b == g1_grand and total_b != g2_grand,
                       f"rows {rows_b} total {total_b} expected {g1_grand}", case=case)

            sentinel = directory / "serve-sentinel.csv"
            _private_write(sentinel, "SENTINEL\n")
            bad_export = client_a.call("export", {
                "handle": handle_a, "format": "csv",
                "generation": "00000000-0000-0000-0000-000000000000",
                "path": str(sentinel)})
            self.check("serve.sqlite.wrongGenerationRefused",
                       bad_export.get("ok") is False
                       and sentinel.read_text(encoding="utf-8") == "SENTINEL\n",
                       json.dumps(bad_export)[:300], case=case)

            client_b = ServeClient(self.cli, _cli_env())
            clients.append(client_b)
            handle_b, info_b = self._serve_open_document_info(client_b, doc)
            self.check("serve.sqlite.reopenDocumentInfo",
                       info_b.get("composed") is True, json.dumps(info_b)[:300], case=case)
            current_b = client_b.call("node-result", {"handle": handle_b, "summary": True})
            self.check("serve.sqlite.reopenCurrentG2",
                       current_b.get("ok") is True
                       and current_b["result"].get("generation") == g2
                       and current_b["result"].get("rowCount") == expected_rows,
                       json.dumps(current_b)[:300], case=case)
            reopened_path = directory / "serve-reopened-g1.csv"
            reopened = client_b.call("export", {
                "handle": handle_b, "format": "csv", "generation": g1,
                "path": str(reopened_path)})
            reopened_ok = reopened.get("ok") is True
            if reopened_ok:
                self.check("serve.sqlite.reopenedPinnedG1NeverG2",
                           reopened["result"].get("generation") == g1
                           and reopened_path.exists(),
                           json.dumps(reopened)[:300], case=case)
                r_rows, r_total = _csv_grand_total(reopened_path) if reopened_path.exists() else (0, 0)
                self.check("serve.sqlite.reopenedPinnedG1Content",
                           r_total == g1_grand and r_total != g2_grand,
                           f"rows {r_rows} total {r_total}", case=case)
                pinned_outcome = "retained"
            else:
                self.check("serve.sqlite.reopenedPinnedG1ExplicitRefusal",
                           not reopened_path.exists(),
                           f"refusal left a file behind: {reopened}", case=case)
                pinned_outcome = "explicit-refusal"
            self.results["evidence"]["serveSqlite"] = {
                "g1": g1, "g2": g2, "g1GrandCents": g1_grand, "g2GrandCents": g2_grand,
                "rows": expected_rows,
                "inMemoryPinnedG1Total": total_b,
                "reopenedPinnedG1Outcome": pinned_outcome,
                "wrongGenerationError": (bad_export.get("error") or {}).get("message"),
            }
            self.set_case(case, "PASS" if not self.case_failures.get(case) else "FAIL")
            return self.results["evidence"]["serveSqlite"]
        finally:
            for client in clients:
                client.close()

    def run_serve_live(self) -> dict:
        case = "serveLive"
        expected = self.expected["flagship"]
        expected_rows = expected["nodes"]["PayrollAllocation"]["rows"]
        expected_grand = expected["summary"]["grandTotalCents"]
        live_dir = self.run_dir / "serve-live"
        live_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        flagship = live_dir / samples.FAMILY_FILES["flagship"]
        shutil.copyfile(self.state / "samples" / "live" / samples.FAMILY_FILES["flagship"], flagship)
        clients: list[ServeClient] = []
        try:
            client = ServeClient(self.cli, _cli_env())
            clients.append(client)
            handle, info = self._serve_open_document_info(client, flagship)
            source_credentials = self._serve_source_credentials(info, "base")
            refreshed = client.call("refresh", {
                "handle": handle, "sourceCredentials": source_credentials})
            result = refreshed.get("result") or {}
            self.check("serve.live.refreshOk",
                       refreshed.get("ok") is True and result.get("published") is True,
                       json.dumps(refreshed)[:400], case=case)
            generation = result.get("generation")
            self.check("serve.live.rows", result.get("rowCount") == expected_rows,
                       str(result.get("rowCount")), case=case)
            root_summary = client.call("node-result", {"handle": handle, "summary": True})
            self.check("serve.live.nodeSummary",
                       root_summary.get("ok") is True
                       and root_summary["result"].get("generation") == generation
                       and root_summary["result"].get("rowCount") == expected_rows,
                       json.dumps(root_summary)[:300], case=case)
            leaf_query = None
            for query in info.get("queries", []):
                if query.get("name") == "Payroll postings":
                    leaf_query = query
                    break
            if leaf_query is not None:
                leaf_summary = client.call("node-result", {
                    "handle": handle, "query": leaf_query["id"], "summary": True})
                self.check("serve.live.leafSummary",
                           leaf_summary.get("ok") is True
                           and leaf_summary["result"].get("rowCount")
                           == expected["nodes"]["PayrollPostings"]["rows"],
                           json.dumps(leaf_summary)[:300], case=case)
            live_csv = live_dir / "serve-live-g1.csv"
            exported = client.call("export", {
                "handle": handle, "format": "csv", "generation": generation,
                "path": str(live_csv)})
            self.check("serve.live.pinnedExport",
                       exported.get("ok") is True
                       and exported["result"].get("generation") == generation
                       and live_csv.exists(), json.dumps(exported)[:300], case=case)
            rows, total = _csv_grand_total(live_csv) if live_csv.exists() else (0, 0)
            self.check("serve.live.pinnedExportContent",
                       rows == expected_rows and total == expected_grand,
                       f"rows {rows} total {total} expected {expected_grand}", case=case)

            # CLI one-shot pinned export of the publication served above.  This
            # reads the published generation offline from the document cache.
            cli_pinned = live_dir / "cli-live-pinned-g1.csv"
            cli_export_cmd = [
                str(self.cli), "export", str(flagship), "--format", "csv",
                "--generation", str(generation), "--out", str(cli_pinned)]
            timed_cli_export = self._run_timed(cli_export_cmd, timeout=120)
            self.record_command("serve.cliPinnedExport", cli_export_cmd, timed_cli_export)
            self.check("serve.live.cliPinnedExportExit",
                       timed_cli_export["exitCode"] == 0 and cli_pinned.exists(),
                       _sanitize(timed_cli_export["stderr"] or timed_cli_export["stdout"])[:300],
                       case=case)
            cli_rows, cli_total = (_csv_grand_total(cli_pinned) if cli_pinned.exists()
                                   else (0, 0))
            self.check("serve.live.cliPinnedExportContent",
                       cli_rows == expected_rows and cli_total == expected_grand,
                       f"rows {cli_rows} total {cli_total} expected {expected_grand}", case=case)
            bad_path = live_dir / "cli-live-bad-generation.csv"
            bad_cmd = [
                str(self.cli), "export", str(flagship), "--format", "csv",
                "--generation", "00000000-0000-0000-0000-000000000000",
                "--out", str(bad_path), "--json"]
            timed_bad = self._run_timed(bad_cmd, timeout=120)
            self.record_command("serve.cliWrongGenerationExport", bad_cmd, timed_bad)
            bad_info = _parse_cli_json(timed_bad["stdout"]) or {}
            self.check("serve.live.cliWrongGenerationRefused",
                       timed_bad["exitCode"] != 0 and not bad_path.exists()
                       and bad_info.get("ok") is False,
                       f"exit {timed_bad['exitCode']} exists {bad_path.exists()} "
                       f"{_sanitize(timed_bad['stderr'])[:200]}", case=case)

            # Two concurrent serve sessions refreshing distinct live documents.
            runner = harness_mod.HarnessRunner(self.state, self.scale, str(self.cli), self.harness)
            slow_info = None
            try:
                slow_doc, slow_info = runner.build_single_live_centers_doc(
                    "serve-slow", "alt_centers", "mad_payroll_slow_centers", 3.0)
                slow_copy = live_dir / "Slow Centers serve.mad"
                shutil.copyfile(slow_doc, slow_copy)
                flagship_copy = live_dir / "Flagship Overlap serve.mad"
                shutil.copyfile(self.state / "samples" / "live" / samples.FAMILY_FILES["flagship"],
                                flagship_copy)
                client1 = ServeClient(self.cli, _cli_env())
                clients.append(client1)
                handle1, info1 = self._serve_open_document_info(client1, flagship_copy)
                creds1 = self._serve_source_credentials(info1, "base")
                client2 = ServeClient(self.cli, _cli_env())
                clients.append(client2)
                handle2, info2 = self._serve_open_document_info(client2, slow_copy)
                alt_target = self.targets["alt_centers"]
                alt_credentials = f"{alt_target['username']}:{alt_target['password']}"
                barrier = threading.Barrier(2)
                responses = {}

                def refresh_both(key: str, client_obj: ServeClient, handle_value,
                                 params: dict) -> None:
                    barrier.wait(timeout=30)
                    request_params = dict(params)
                    request_params["handle"] = handle_value
                    started = time.monotonic()
                    response = client_obj.call("refresh", request_params, timeout=240)
                    ended = time.monotonic()
                    responses[key] = {"response": response, "started": started, "ended": ended}

                threads = [
                    threading.Thread(target=refresh_both, args=(
                        "flagship", client1, handle1, {"sourceCredentials": creds1})),
                    threading.Thread(target=refresh_both, args=(
                        "slow", client2, handle2, {"credentials": alt_credentials})),
                ]
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join(timeout=300)
                f_resp = responses.get("flagship", {})
                s_resp = responses.get("slow", {})
                f_result = (f_resp.get("response") or {}).get("result") or {}
                s_result = (s_resp.get("response") or {}).get("result") or {}
                self.check("serve.live.overlapFlagship",
                           (f_resp.get("response") or {}).get("ok") is True
                           and f_result.get("published") is True
                           and f_result.get("rowCount") == expected_rows,
                           json.dumps(f_resp.get("response"))[:400], case=case)
                self.check("serve.live.overlapSlow",
                           (s_resp.get("response") or {}).get("ok") is True
                           and s_result.get("published") is True
                           and s_result.get("rowCount") == 40,
                           json.dumps(s_resp.get("response"))[:400], case=case)
                self.check("serve.live.overlapActualInFlight",
                           bool(f_resp and s_resp)
                           and max(f_resp["started"], s_resp["started"])
                           < min(f_resp["ended"], s_resp["ended"]),
                           f"flagship {f_resp.get('started')}..{f_resp.get('ended')} "
                           f"slow {s_resp.get('started')}..{s_resp.get('ended')}", case=case)
                self.check("serve.live.distinctGenerations",
                           isinstance(f_result.get("generation"), str)
                           and isinstance(s_result.get("generation"), str)
                           and f_result.get("generation") != s_result.get("generation"),
                           f"{f_result.get('generation')} vs {s_result.get('generation')}",
                           case=case)
                self.results["evidence"]["serveLiveOverlap"] = {
                    "flagshipRows": f_result.get("rowCount"),
                    "flagshipGeneration": f_result.get("generation"),
                    "slowRows": s_result.get("rowCount"),
                    "slowGeneration": s_result.get("generation"),
                    "flagshipStart": f_resp.get("started"),
                    "flagshipEnd": f_resp.get("ended"),
                    "slowStart": s_resp.get("started"),
                    "slowEnd": s_resp.get("ended"),
                    "overlapSeconds": max(0.0, min(f_resp["ended"], s_resp["ended"])
                                          - max(f_resp["started"], s_resp["started"]))
                    if f_resp and s_resp else 0.0,
                }
            finally:
                runner.drop_pg_slow_view(slow_info)

            cancel_response = client.call("cancel", {"handle": handle})
            self.check("serve.live.cancelUnsupported",
                       cancel_response.get("ok") is False
                       and (cancel_response.get("error") or {}).get("code") == 1,
                       json.dumps(cancel_response)[:300], case="serveCancellation")
            self.set_case("serveCancellation", "UNSUPPORTED",
                          "The serve protocol has no cancel method; an in-flight refresh cannot be "
                          "cancelled through this surface (the engine harness scenario L covers driver "
                          "cancellation and the native viewer check covers UI cancellation).")
            self.results["evidence"]["serveLive"] = {
                "rows": result.get("rowCount"),
                "generation": generation,
                "exportRows": rows,
                "exportGrandCents": total,
                "exportBytes": live_csv.stat().st_size if live_csv.exists() else 0,
                "cliPinnedExportRows": cli_rows,
                "cliPinnedExportGrandCents": cli_total,
                "cliPinnedExportBytes": cli_pinned.stat().st_size if cli_pinned.exists() else 0,
                "nodeResultLeafVerified": leaf_query is not None,
                "cancelError": cancel_response.get("error"),
            }
            self.set_case(case, "PASS" if not self.case_failures.get(case) else "FAIL")
            return self.results["evidence"]["serveLive"]
        finally:
            for client in clients:
                client.close()

    def run(self, skip_cli: bool = False, skip_serve: bool = False) -> dict:
        started = time.monotonic()
        if not skip_cli:
            self.run_cli_live()
        if not skip_serve:
            self.run_serve_sqlite()
            self.run_serve_live()
        self.results["ok"] = all(item["ok"] for item in self.results["checks"]
                                 if item["name"] not in ("cli.cancelSurfaceAbsent",))
        self.results["durationSeconds"] = round(time.monotonic() - started, 3)
        self.results["verifiedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        return self.results


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="CLI and mad serve surface verification")
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--cli", default=str(REPO_ROOT / "Mac" / "build" / "mad-cli" / "mad"))
    parser.add_argument("--harness",
                        default=str(REPO_ROOT / "TestDatabase" / "payroll" / "build" /
                                    "mad-payroll-lab-harness"))
    parser.add_argument("--out", default=None)
    parser.add_argument("--skip-cli", action="store_true")
    parser.add_argument("--skip-serve", action="store_true")
    args = parser.parse_args(argv)
    state = Path(args.state).resolve()
    run_dir = state / "tmp" / f"surfaces-{os.getpid()}-{int(time.time() * 1000)}"
    run_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(run_dir, 0o700)
    runner = SurfaceRunner(state, Path(args.cli), Path(args.harness), run_dir)
    exit_code = 0
    try:
        report = runner.run(skip_cli=args.skip_cli, skip_serve=args.skip_serve)
    except Exception as error:  # noqa: BLE001
        report = runner.results
        report["ok"] = False
        report["error"] = _sanitize(f"{type(error).__name__}: {error}")
        exit_code = 1
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    out_path = Path(args.out).resolve() if args.out else state / "surfaces-report.json"
    text = json.dumps(report, indent="\t", sort_keys=False) + "\n"
    for secret in list(live.SECRETS):
        if secret and len(secret) >= 3:
            text = text.replace(secret, "***")
    for prefix, replacement in (
        (str(state), "<state>"), (str(REPO_ROOT), "<repo>"),
        (str(Path.home()), "<home>"), (str(run_dir), "<run>")):
        if prefix:
            text = text.replace(prefix, replacement)
    report = json.loads(text)
    out_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    out_path.write_text(json.dumps(report, indent="\t", sort_keys=False) + "\n", encoding="utf-8")
    os.chmod(out_path, 0o600)
    print(json.dumps({
        "ok": report.get("ok"),
        "checks": len(report.get("checks", [])),
        "failures": [c for c in report.get("checks", []) if not c.get("ok")],
        "cases": report.get("cases"),
        "error": report.get("error"),
        "report": str(out_path),
    }, indent="\t"))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
