#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Runs the native macOS AppKit viewer checks over SQLite and live documents.

The live mode extends the existing AppCheck with two lab-owned documents:
a slow PostgreSQL view for viewer cancellation / in-flight pinned export and
the live flagship composition with four independent source credentials.  A
private plan file (mode 0600, removed afterward) carries the synthetic lab
passwords because they must never appear in argv, logs or evidence.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

LIB_DIR = Path(__file__).resolve().parent
REPO_ROOT = LIB_DIR.parent.parent.parent
sys.path.insert(0, str(LIB_DIR))
sys.path.insert(0, str(LIB_DIR.parent / "madql"))

import payroll_harness as harness_mod  # noqa: E402
import payroll_live as live  # noqa: E402
import payroll_oracle as oracle  # noqa: E402
import payroll_samples as samples  # noqa: E402


class AppCheckError(RuntimeError):
    pass


def _private_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_name(path.name + ".tmp")
    fd = os.open(str(temporary), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, text.encode("utf-8"))
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)
    os.replace(temporary, path)


def _sanitize(text: str) -> str:
    return live.sanitize(text or "")


def _run_appcheck(appcheck: Path, arguments: list[str], timeout: float) -> dict:
    started = time.monotonic()
    proc = subprocess.run([str(appcheck)] + arguments, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, timeout=timeout,
                          env=os.environ.copy())
    return {
        "exitCode": proc.returncode,
        "wallSeconds": round(time.monotonic() - started, 3),
        "stdout": _sanitize(proc.stdout),
        "stderr": _sanitize(proc.stderr),
    }


def _read_result(exports_dir: Path) -> dict | None:
    path = exports_dir / "appcheck-result.json"
    if not path.exists():
        return None
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return None
    if isinstance(payload, dict):
        payload.pop("date", None)
        return payload
    return None


def run(state: Path, appcheck: Path, run_dir: Path, screenshots_dir: Path,
        exports_dir: Path, samples_dir: Path | None, skip_sqlite: bool,
        skip_live: bool) -> dict:
    state = state.resolve()
    credentials = json.loads((state / "credentials.json").read_text(encoding="utf-8"))
    for target in credentials["targets"].values():
        password = target.get("password")
        if password:
            live.SECRETS.add(password)
    scale = credentials.get("scale", "small")
    expected_path = state / f"expected-{scale}.json"
    if not expected_path.exists():
        raise AppCheckError(f"expected fixture for scale {scale!r} is missing")
    expected = json.loads(expected_path.read_text(encoding="utf-8"))
    samples_dir = samples_dir or (state / "samples" / "sqlite")
    screenshots_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    exports_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    report = {
        "ok": False,
        "scale": scale,
        "cases": {},
        "evidence": {},
        "commands": [],
    }
    failures: list[str] = []

    def record_case(name: str, ok: bool, detail: str = "") -> None:
        report["cases"][name] = {"status": "PASS" if ok else "FAIL"}
        if detail:
            report["cases"][name]["detail"] = _sanitize(detail)[:1000]
        if not ok:
            failures.append(name)

    try:
        if not skip_sqlite:
            sqlite_exports = exports_dir / "sqlite"
            sqlite_exports.mkdir(parents=True, exist_ok=True, mode=0o700)
            sqlite_shots = screenshots_dir / "sqlite"
            sqlite_shots.mkdir(parents=True, exist_ok=True, mode=0o700)
            result = _run_appcheck(
                appcheck, [str(samples_dir), str(sqlite_shots), str(sqlite_exports)], 240)
            report["commands"].append({
                "label": "appcheck.sqlite",
                "argumentTail": [str(samples_dir), str(sqlite_shots), str(sqlite_exports)],
                "exitCode": result["exitCode"],
                "wallSeconds": result["wallSeconds"],
            })
            payload = _read_result(sqlite_exports)
            ok = (result["exitCode"] == 0 and isinstance(payload, dict)
                  and payload.get("ok") is True and payload.get("failures") == 0)
            report["evidence"]["sqlite"] = {
                "exitCode": result["exitCode"],
                "wallSeconds": result["wallSeconds"],
                "checks": len(payload.get("checks", [])) if isinstance(payload, dict) else 0,
                "resultPath": str(sqlite_exports / "appcheck-result.json"),
                "screenshots": str(sqlite_shots),
                "exports": str(sqlite_exports),
                "stdoutTail": result["stdout"][-1000:],
                "stderrTail": result["stderr"][-1000:],
            }
            record_case("uiNativeSqlite", ok,
                        result["stderr"][-500:] if not ok else "existing SQLite AppCheck suite")

        if not skip_live:
            if scale != "small":
                record_case("uiNativeLive", False,
                            f"live AppKit check requires scale small; current scale is {scale}")
                report["evidence"]["live"] = {
                    "status": "NOT RUN",
                    "detail": "live UI check requires the restored small scale",
                }
            else:
                runner = harness_mod.HarnessRunner(state, scale, str(REPO_ROOT / "Mac" / "build" / "mad-cli" / "mad"),
                                                   str(REPO_ROOT / "TestDatabase" / "payroll" / "build" / "mad-payroll-lab-harness"))
                slow_info = None
                try:
                    slow_source_doc, slow_info = runner.build_single_live_centers_doc(
                        "appcheck-slow", "alt_centers", "mad_payroll_slow_centers", 3.0)
                    slow_doc = run_dir / "Slow Centers AppCheck.mad"
                    shutil.copyfile(slow_source_doc, slow_doc)
                    flagship_doc = run_dir / samples.FAMILY_FILES["flagship"]
                    shutil.copyfile(
                        state / "samples" / "live" / samples.FAMILY_FILES["flagship"],
                        flagship_doc)
                    mapping = samples.LIVE_VARIANTS["base"]
                    flagship_credentials = {}
                    for query_name, source_key in samples.LEAF_SOURCE_KEYS.items():
                        if source_key not in mapping:
                            continue
                        target = credentials["targets"][mapping[source_key]]
                        flagship_credentials[query_name] = {
                            "username": target["username"],
                            "password": target["password"],
                        }
                    alt = credentials["targets"]["alt_centers"]
                    plan = {
                        "slowDocument": str(slow_doc),
                        "slowUsername": alt["username"],
                        "slowPassword": alt["password"],
                        "slowExpectedRows": expected["flagship"]["nodes"]["CostCenter"]["rows"],
                        "flagshipDocument": str(flagship_doc),
                        "flagshipCredentials": flagship_credentials,
                        "flagshipExpectedRows": expected["flagship"]["nodes"]["PayrollAllocation"]["rows"],
                    }
                    plan_path = run_dir / "live-plan.json"
                    _private_write(plan_path, json.dumps(plan, indent="\t") + "\n")
                    live_exports = exports_dir / "live"
                    live_exports.mkdir(parents=True, exist_ok=True, mode=0o700)
                    live_shots = screenshots_dir / "live"
                    live_shots.mkdir(parents=True, exist_ok=True, mode=0o700)
                    result = _run_appcheck(
                        appcheck,
                        [str(samples_dir), str(live_shots), str(live_exports),
                         "--live-only", str(plan_path)],
                        300)
                    plan_path.unlink(missing_ok=True)
                    report["commands"].append({
                        "label": "appcheck.live",
                        "argumentTail": [str(samples_dir), str(live_shots), str(live_exports),
                                         "--live-only", "<private-plan>"],
                        "exitCode": result["exitCode"],
                        "wallSeconds": result["wallSeconds"],
                    })
                    payload = _read_result(live_exports)
                    checks = payload.get("checks", []) if isinstance(payload, dict) else []
                    ok = (result["exitCode"] == 0 and isinstance(payload, dict)
                          and payload.get("ok") is True and payload.get("failures") == 0)
                    report["evidence"]["live"] = {
                        "exitCode": result["exitCode"],
                        "wallSeconds": result["wallSeconds"],
                        "checks": len(checks),
                        "checkNames": [c.get("name") for c in checks],
                        "resultPath": str(live_exports / "appcheck-result.json"),
                        "screenshots": str(live_shots),
                        "exports": str(live_exports),
                        "stdout": result["stdout"][-2500:],
                        "stderrTail": result["stderr"][-1500:],
                    }
                    record_case("uiNativeLive", ok,
                                result["stderr"][-500:] if not ok else
                                "live viewer refresh/cancel/pinned export and flagship")
                finally:
                    runner.drop_pg_slow_view(slow_info)
    finally:
        pass
    report["ok"] = not failures
    report["verifiedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    return report


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Native AppKit payroll viewer checks")
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--appcheck",
                        default=str(REPO_ROOT / "TestDatabase" / "payroll" / "build" /
                                    "mad-payroll-app-check"))
    parser.add_argument("--samples-dir", default=None)
    parser.add_argument("--screenshots-dir", default=None)
    parser.add_argument("--exports-dir", default=None)
    parser.add_argument("--out", default=None)
    parser.add_argument("--skip-sqlite", action="store_true")
    parser.add_argument("--skip-live", action="store_true")
    args = parser.parse_args(argv)
    state = Path(args.state).resolve()
    run_dir = state / "tmp" / f"appcheck-{os.getpid()}-{int(time.time() * 1000)}"
    run_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(run_dir, 0o700)
    screenshots_dir = (Path(args.screenshots_dir).resolve() if args.screenshots_dir
                       else state / "ui" / "screenshots-stage3a2")
    exports_dir = (Path(args.exports_dir).resolve() if args.exports_dir
                   else state / "ui" / "exports-stage3a2")
    exit_code = 0
    try:
        report = run(state, Path(args.appcheck), run_dir, screenshots_dir,
                     exports_dir, Path(args.samples_dir).resolve() if args.samples_dir else None,
                     args.skip_sqlite, args.skip_live)
    except Exception as error:  # noqa: BLE001
        report = {"ok": False, "cases": {}, "evidence": {},
                  "error": _sanitize(f"{type(error).__name__}: {error}")}
        exit_code = 1
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    out_path = Path(args.out).resolve() if args.out else state / "ui" / "appcheck-stage3a2.json"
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
        "cases": report.get("cases"),
        "error": report.get("error"),
        "report": str(out_path),
    }, indent="\t"))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
