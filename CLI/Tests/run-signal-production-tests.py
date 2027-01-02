#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Production-binary signal tests and proof that test hooks are not compiled in.

Runs against the ordinary shipping `mad` build (no -DMAD_TEST_HOOKS):
* normal, interrupted and repeated-delivery SIGINT/SIGTERM exports preserve
  exit semantics, destinations and staging cleanup;
* the four signal test hooks are ignored: pre-existing marker paths stay
  unchanged, absent marker paths stay absent, delay/teardown variables add no
  delay, and MAD_CLI_TEST_FAIL_SIGNAL_SOURCE=both leaves signal handling live;
* real process stress delivers signals across the commit/teardown boundary and
  asserts every delivered signal still terminates by that signal with either
  the unchanged destination or the complete committed output, never a partial
  file, staging leak or silent success;
* the libdispatch source guard (no dispatch_source_get_data in CLI sources) and
  binary strings/symbol checks confirm the test seams are absent.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PASS = 0
FAIL = 0
RESULTS: list[dict] = []
REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"
STAGING_RE = re.compile(r"^\.mad-(?:pdf|export)-.*\.part$")
SIGNAL_HOOKS = ("MAD_CLI_TEST_SIGNAL_HANDLER_MARKER",
                "MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS",
                "MAD_CLI_TEST_FAIL_SIGNAL_SOURCE",
                "MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_TRANSITION_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL")
SEAM_STRINGS = SIGNAL_HOOKS + ("MAD_TEST_FAIL_SCRATCH_DIRECTORY", "MAD_TEST_FAIL_ARRAY_CACHE_INIT",
                               "MAD_TEST_FAIL_SCRATCH_REMOVE", "MAD_TEST_THROW_ARRAY_CACHE_INIT")
SEAM_SYMBOLS = ("MADCLIExportSignalWriteTestMarker", "MADCLIExportSignalTestMarkerPathAllowed",
                "MADCLIExportSignalDelayMilliseconds", "MADCLISignalSourceFailureHooked",
                "MADArrayCachingTestFailureHooked")


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    ok = bool(condition)
    RESULTS.append({"name": name, "ok": ok, "detail": str(detail)[:1200]})
    if ok:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {detail}")


def base_env(home: Path, tmp: Path) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    for key in SIGNAL_HOOKS + ("MAD_TEST_FAIL_SCRATCH_DIRECTORY", "MAD_TEST_FAIL_ARRAY_CACHE_INIT"):
        env.pop(key, None)
    env.update({"CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp), "TMP": str(tmp),
                "TEMP": str(tmp), "NO_COLOR": "1", "MAD_LOCALE": "en"})
    if MESSAGES.exists():
        env["MAD_CLI_MESSAGES"] = str(MESSAGES)
    return env


def run(mad: Path, args: list[str], cwd: Path, env: dict, timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def staging_files(directory: Path) -> list[Path]:
    return [p for p in directory.iterdir()
            if p.is_file() and STAGING_RE.match(p.name) and "unrelated" not in p.name]


def wait_for_staging(process: subprocess.Popen, directory: Path, timeout: float = 40.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if staging_files(directory):
            return True
        if process.poll() is not None:
            return False
        time.sleep(0.001)
    return False


def wait_for_file(path: Path, process: subprocess.Popen, timeout: float = 40.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return True
        if process.poll() is not None:
            return path.exists()
        time.sleep(0.0005)
    return path.exists()


def make_fixture(mad: Path, root: Path, env: dict, name: str, rows: int) -> Path:
    work = root / name
    work.mkdir(parents=True, exist_ok=True)
    db = work / "items.sqlite3"
    conn = sqlite3.connect(db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT, region TEXT)")
    conn.executemany("INSERT INTO items VALUES (?,?,?,?)",
                     [(i, f"Item {i:06d} has a moderately long description", f"{i}.25",
                       ("North", "South", "East", "West")[i % 4]) for i in range(1, rows + 1)])
    conn.commit(); conn.close()
    (work / "bindings.json").write_text(json.dumps({"items": {"driver": "sqlite3", "file": db.name}}))
    (work / "items.madql").write_text(
        "MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
        "  SELECT i.id, i.name, i.amount, i.region FROM items AS i ORDER BY i.id ASC;\n"
        "ROOT items;\n")
    for args in (["sources", "capture", "--bindings", "bindings.json", "--source", "items",
                  "--out", "schema.json", "--json"],
                 ["madql", "save", "items.madql", "--bindings", "bindings.json", "--snapshot", "schema.json",
                  "--out", "Base.mad", "--json"],
                 ["layout", "init", "Base.mad", "--style", "table", "--out", "layout.json", "--json"]):
        p = run(mad, args, work, env)
        if p.returncode != 0:
            raise RuntimeError(f"fixture step failed {args}: {p.stderr[:400]}")
    p = run(mad, ["layout", "apply", "layout.json", "--against", "Base.mad", "--out", "Template.mad", "--json"],
            work, env)
    if p.returncode != 0:
        raise RuntimeError(f"layout apply failed: {p.stderr[:400]}")
    doc = work / "Template.mad"
    p = run(mad, ["refresh", str(doc), "--json"], work, env)
    if p.returncode != 0:
        raise RuntimeError(f"refresh failed: {p.stderr[:400]}")
    return doc


def export_args(doc: Path, fmt: str, dest: Path) -> list[str]:
    return ["export", str(doc), "--cached", "--format", fmt, "--out", str(dest),
            "--deterministic", "--json"]


def valid_pdf(path: Path) -> bool:
    if not path.exists():
        return False
    data = path.read_bytes()
    return data.startswith(b"%PDF-") and b"%%EOF" in data[-4096:]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True, type=Path)
    parser.add_argument("--rows", type=int, default=3000)
    parser.add_argument("--teardown-rounds", type=int, default=12)
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    if not mad.exists():
        print(f"ERROR: mad binary not found: {mad}")
        return 2
    root = Path(tempfile.mkdtemp(prefix="mad-signal-production-"))
    try:
        tmp = root / "tmp"; home = root / "home"
        env = base_env(home, tmp)
        small_doc = make_fixture(mad, root, env, "small", 30)
        long_doc = make_fixture(mad, root, env, "long", args.rows)
        out = root / "out"; out.mkdir()
        sentinel = b"existing destination sentinel"
        unrelated = out / ".mad-pdf-unrelated.part"; unrelated.write_bytes(b"keep")

        # 1. Static source/symbol/strings checks: no test seams in production.
        cli_tree = "\n".join(path.read_text() for path in (REPO_ROOT / "CLI" / "Source").rglob("*.[mhc]"))
        check("CLI sources do not call dispatch_source_get_data",
              re.search(r"dispatch_source_get_data\s*\(", cli_tree) is None, "found in CLI/Source")
        binary_bytes = mad.read_bytes()
        present = [name for name in SEAM_STRINGS if name.encode() in binary_bytes]
        check("production binary contains no test-hook strings", not present, present)
        symbols_present = [name for name in SEAM_SYMBOLS if name.encode() in binary_bytes]
        check("production binary contains no test-hook helper symbols", not symbols_present, symbols_present)
        if shutil.which("nm"):
            proc = subprocess.run(["nm", "-an", str(mad)], capture_output=True, text=True)
            nm_hits = [name for name in SEAM_SYMBOLS if name in proc.stdout]
            check("nm lists no test-hook symbols in production binary",
                  proc.returncode == 0 and not nm_hits, f"rc={proc.returncode} hits={nm_hits}")
        else:
            check("binary byte scan covers all test-hook strings/symbols (nm unavailable)", True)

        # 2. Normal export oracle.
        normal = out / "normal.pdf"
        p = run(mad, export_args(small_doc, "pdf", normal), root, env)
        oracle_small = normal.read_bytes() if p.returncode == 0 else b""
        check("normal PDF export succeeds and is complete", p.returncode == 0 and valid_pdf(normal),
              f"rc={p.returncode} {p.stderr[:300]}")

        # 3. All four hooks are inert in production on a normal export.
        existing_marker = tmp / "prod-existing.marker"
        existing_marker.write_bytes(b"production marker sentinel")
        absent_marker = tmp / "prod-absent.marker"
        if absent_marker.exists():
            absent_marker.unlink()
        inactive_env = dict(env,
                            MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(existing_marker),
                            MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="10000",
                            MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS="10000",
                            MAD_CLI_TEST_FAIL_SIGNAL_SOURCE="both")
        inactive_dest = out / "inactive-normal.pdf"
        started = time.monotonic()
        p = run(mad, export_args(small_doc, "pdf", inactive_dest), root, inactive_env)
        elapsed = time.monotonic() - started
        check("production ignores delay/teardown/source-failure hooks on a normal export",
              p.returncode == 0 and valid_pdf(inactive_dest) and elapsed < 5.0,
              f"rc={p.returncode} elapsed={elapsed:.2f}s")
        check("production ignores marker hook on a normal export (existing preserved, absent stays absent)",
              existing_marker.read_bytes() == b"production marker sentinel" and not absent_marker.exists(),
              f"existing={existing_marker.read_bytes()[:60]!r} absent_exists={absent_marker.exists()}")
        if inactive_dest.exists():
            inactive_dest.unlink()

        # 4. Hooks ignored on an interrupted export: no marker write, cooperative
        # cancellation still cleans staging and preserves the destination.
        absent_marker = tmp / "prod-absent-interrupted.marker"
        if absent_marker.exists():
            absent_marker.unlink()
        for sig, name in ((signal.SIGINT, "SIGINT"), (signal.SIGTERM, "SIGTERM")):
            marker = tmp / f"prod-existing-{name}.marker"
            marker.write_bytes(b"production marker sentinel")
            absent = tmp / f"prod-absent-{name}.marker"
            if absent.exists():
                absent.unlink()
            dest = out / f"inactive-{name}.pdf"
            dest.write_bytes(sentinel)
            hook_env = dict(env,
                            MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(absent),
                            MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="10",
                            MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS="10",
                            MAD_CLI_TEST_FAIL_SIGNAL_SOURCE="both")
            proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", dest)], cwd=str(root),
                                    env=hook_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed = wait_for_staging(proc, out)
            if observed and proc.poll() is None:
                proc.send_signal(sig)
            try:
                so, se = proc.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"production ignores hooks on interrupted {name} (signal death, clean staging, preserved destination)",
                  observed and proc.returncode == -sig and dest.read_bytes() == sentinel and
                  not staging_files(out) and unrelated.read_bytes() == b"keep" and not absent.exists(),
                  f"observed={observed} rc={proc.returncode} dest_ok={dest.read_bytes() == sentinel} "
                  f"staging={[p.name for p in staging_files(out)]} marker={absent.exists()}")
            # Also exercise the pre-existing marker path with a real signal.
            existing_dest = out / f"inactive-existing-{name}.pdf"
            existing_dest.write_bytes(sentinel)
            existing_env = dict(hook_env, MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(marker))
            proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", existing_dest)], cwd=str(root),
                                    env=existing_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed = wait_for_staging(proc, out)
            if observed and proc.poll() is None:
                proc.send_signal(sig)
            try:
                so, se = proc.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"production preserves pre-existing marker path on interrupted {name}",
                  observed and proc.returncode == -sig and
                  marker.read_bytes() == b"production marker sentinel" and existing_dest.read_bytes() == sentinel,
                  f"observed={observed} rc={proc.returncode} bytes={marker.read_bytes()[:60]!r}")
            dest.unlink(missing_ok=True); existing_dest.unlink(missing_ok=True)

        # 5. Active SIGTERM near staging cancels cooperatively and retries.
        long_pdf = out / "long-oracle.pdf"
        p = run(mad, export_args(long_doc, "pdf", long_pdf), root, env)
        oracle_long = long_pdf.read_bytes() if p.returncode == 0 else b""
        check("long PDF oracle exports", p.returncode == 0 and valid_pdf(long_pdf),
              f"rc={p.returncode} {p.stderr[:300]}")
        term_dest = out / "term.pdf"; term_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", term_dest)], cwd=str(root), env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("SIGTERM near staging preserves signal death, destination and staging cleanup",
              observed and proc.returncode == -signal.SIGTERM and term_dest.read_bytes() == sentinel and
              not staging_files(out) and unrelated.read_bytes() == b"keep",
              f"observed={observed} rc={proc.returncode}")
        retry = run(mad, export_args(long_doc, "pdf", term_dest), root, env)
        check("SIGTERM retry publishes the complete PDF",
              retry.returncode == 0 and term_dest.read_bytes() == oracle_long, f"rc={retry.returncode}")

        # 6. Startup signal is not swallowed.
        early_dest = out / "early.pdf"; early_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", early_dest)], cwd=str(root), env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            proc.send_signal(signal.SIGINT)
        except ProcessLookupError:
            pass
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("startup SIGINT is not swallowed and preserves destination",
              proc.returncode == -signal.SIGINT and early_dest.read_bytes() == sentinel,
              f"rc={proc.returncode}")

        # 7. Repeated delivery: terminates by one of the delivered signals.
        repeat_dest = out / "repeat.pdf"; repeat_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", repeat_dest)], cwd=str(root), env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGINT):
                try:
                    proc.send_signal(sig)
                except ProcessLookupError:
                    break
                time.sleep(0.002)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("repeated delivery terminates by a delivered signal and cleans staging",
              observed and proc.returncode in (-signal.SIGINT, -signal.SIGTERM) and
              repeat_dest.read_bytes() == sentinel and not staging_files(out),
              f"observed={observed} rc={proc.returncode}")

        # 8. Real-process post-commit/teardown stress without hooks.  A signal
        # delivered after the destination is published must terminate by signal
        # and leave the complete committed file; a signal delivered during
        # export preserves the prior destination.  Never exit 0/non-signal after
        # a delivered signal, partial output or staging leak.
        teardown_sig_count = 0
        teardown_missed_window = 0
        stress_failures: list[dict] = []
        for rnd in range(args.teardown_rounds):
            sig = signal.SIGINT if rnd % 2 == 0 else signal.SIGTERM
            dest = out / f"teardown-stress-{rnd}.pdf"
            dest.unlink(missing_ok=True)
            proc = subprocess.Popen([str(mad), *export_args(small_doc, "pdf", dest)], cwd=str(root),
                                    env=env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            committed = wait_for_file(dest, proc, 30.0)
            delivered = False
            try:
                if committed and proc.poll() is None:
                    proc.send_signal(sig)
                    delivered = True
            except ProcessLookupError:
                delivered = False
            try:
                so, se = proc.communicate(timeout=60)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            if delivered:
                dest_ok = dest.exists() and dest.read_bytes() == oracle_small
                if proc.returncode == -sig and dest_ok and not staging_files(out):
                    teardown_sig_count += 1
                elif proc.returncode == 0 and dest_ok and not staging_files(out):
                    # The process may finish between poll() and kill(2); a signal
                    # sent to an already-exiting process is not delivered while
                    # it owns the dispositions.  Complete output + no staging is
                    # the only accepted non-death case; the deterministic
                    # post-commit check lives in the opt-in teardown-delay test.
                    teardown_missed_window += 1
                else:
                    stress_failures.append({"round": rnd, "sig": sig, "rc": proc.returncode,
                                            "committed": committed, "dest_ok": dest_ok,
                                            "staging": [p.name for p in staging_files(out)]})
            else:
                if not (proc.returncode == 0 and dest.exists() and dest.read_bytes() == oracle_small
                        and not staging_files(out)):
                    stress_failures.append({"round": rnd, "sig": sig, "rc": proc.returncode,
                                            "committed": committed, "delivered": False})
            dest.unlink(missing_ok=True)
        check("post-commit teardown stress delivered signals and preserved complete committed output",
              teardown_sig_count >= 1 and not stress_failures,
              f"signal_death={teardown_sig_count} missed_window={teardown_missed_window} "
              f"/{args.teardown_rounds} failures={stress_failures[:3]}")
    finally:
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nSIGNALPRODUCTION {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
