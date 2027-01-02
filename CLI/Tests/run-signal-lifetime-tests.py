#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Signal-handler lifetime and cancellation-vs-commit process tests.

Exercises the CLI export signal monitor beyond the basic SIGINT staging path:
operation-owned handler state and synchronized completion with a delayed
in-flight handler (SIGINT and SIGTERM, ASan-friendly), SIGTERM near staging,
repeated delivery, early/startup delivery, failed source creation (signal
never left ignored), and normal exit/disposition restoration.
"""
from __future__ import annotations

import argparse
import hashlib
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
    for key in ("MAD_CLI_TEST_FAIL_SIGNAL_SOURCE", "MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_HANDLER_MARKER", "MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_TRANSITION_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL"):
        env.pop(key, None)
    env.update({"CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp), "TMP": str(tmp),
                "TEMP": str(tmp), "NO_COLOR": "1", "MAD_LOCALE": "en"})
    if MESSAGES.exists():
        env["MAD_CLI_MESSAGES"] = str(MESSAGES)
    return env


def run(mad: Path, args: list[str], cwd: Path, env: dict, timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def scratch_paths(tmp: Path) -> list[Path]:
    roots = [tmp]
    if sys.platform == "darwin":
        try:
            proc = subprocess.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
                                  capture_output=True, text=True, timeout=5)
            if proc.returncode == 0 and proc.stdout.strip():
                roots.append(Path(proc.stdout.strip()))
        except Exception:
            pass
    paths: list[Path] = []
    for root in roots:
        if not root.exists():
            continue
        candidates = list(root.glob("mad-report-*"))
        for secure in root.glob("GNUstepSecure*"):
            if secure.is_dir():
                candidates.extend(secure.glob("mad-report-*"))
        paths.extend(sorted(p for p in candidates if p.is_dir()))
    return paths


def staging_files(directory: Path) -> list[Path]:
    return [p for p in directory.iterdir()
            if p.is_file() and STAGING_RE.match(p.name) and "unrelated" not in p.name]


def wait_for_staging(process: subprocess.Popen, directory: Path, timeout: float = 30.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if staging_files(directory):
            return True
        if process.poll() is not None:
            return False
        time.sleep(0.002)
    return False


def wait_for_file(path: Path, timeout: float = 5.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return True
        time.sleep(0.002)
    return False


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
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    root = Path(tempfile.mkdtemp(prefix="mad-signal-lifetime-"))
    baseline_scratch: set[str] = set()
    try:
        env = base_env(root / "home", root / "tmp")
        baseline_scratch.update(str(p) for p in scratch_paths(root / "tmp"))
        small_doc = make_fixture(mad, root, env, "small", 20)
        long_doc = make_fixture(mad, root, env, "long", args.rows)
        out = root / "out"; out.mkdir()
        sentinel = b"existing destination sentinel"
        unrelated = out / ".mad-pdf-unrelated.part"; unrelated.write_bytes(b"keep")

        # Normal export succeeds without signal and leaves dispositions usable
        # for subsequent commands (separate process).
        normal = out / "normal.pdf"
        p = run(mad, export_args(small_doc, "pdf", normal), root, env)
        oracle_small = normal.read_bytes() if p.returncode == 0 else b""
        check("normal PDF export succeeds and is complete", p.returncode == 0 and valid_pdf(normal),
              f"rc={p.returncode} {p.stderr[:300]}")

        # Source guard for the libdispatch API misuse: get_data is only defined
        # inside the event handler; the CLI records delivery from its handlers.
        cli_source = (REPO_ROOT / "CLI" / "Source" / "Commands" / "MADCLIReportCommands.m").read_text()
        check("CLI signal monitor never calls dispatch_source_get_data",
              re.search(r"dispatch_source_get_data\s*\(", cli_source) is None,
              "dispatch_source_get_data call present in MADCLIReportCommands.m")
        cli_tree = "\n".join(path.read_text() for path in (REPO_ROOT / "CLI" / "Source").rglob("*.[mhc]"))
        check("CLI sources have no dispatch_source_get_data call",
              re.search(r"dispatch_source_get_data\s*\(", cli_tree) is None, "found in CLI/Source")

        # Opt-in marker is exclusive-create and confined to test-owned temp
        # space; a pre-existing path is preserved, and a path outside TMPDIR is
        # not created.
        existing_marker = root / "tmp" / "existing-marker.sentinel"
        existing_marker.write_bytes(b"pre-existing marker sentinel")
        outside_marker = root / "outside-marker.sentinel"
        if outside_marker.exists():
            outside_marker.unlink()
        guard_dest = out / "marker-guard.pdf"
        guard_dest.write_bytes(sentinel)
        guard_env = dict(env,
                         MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(existing_marker),
                         MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="10")
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", guard_dest)], cwd=str(root),
                                env=guard_env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("marker hook preserves an existing marker path",
              observed and existing_marker.read_bytes() == b"pre-existing marker sentinel",
              f"observed={observed} rc={proc.returncode} bytes={existing_marker.read_bytes()[:80]!r}")
        check("interrupted export with marker hook still terminates by signal and preserves destination",
              proc.returncode == -signal.SIGINT and guard_dest.read_bytes() == sentinel and not staging_files(out),
              f"rc={proc.returncode} dest_ok={guard_dest.read_bytes() == sentinel}")
        guard_dest.unlink(missing_ok=True)
        outside_env = dict(env, MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(outside_marker),
                           MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="10")
        outside_dest = out / "outside-marker.pdf"
        outside_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", outside_dest)], cwd=str(root),
                                env=outside_env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("marker hook refuses paths outside test-owned temp space",
              observed and not outside_marker.exists() and proc.returncode == -signal.SIGINT and
              outside_dest.read_bytes() == sentinel,
              f"outside_exists={outside_marker.exists()} rc={proc.returncode}")
        outside_dest.unlink(missing_ok=True)
        escape_target = root / "escape-target"
        escape_target.mkdir(exist_ok=True)
        symlink_dir = root / "tmp" / "escape-link"
        symlink_dir.unlink(missing_ok=True)
        symlink_dir.symlink_to(escape_target, target_is_directory=True)
        symlink_marker = symlink_dir / "escaped.marker"
        symlink_dest = out / "symlink-marker.pdf"
        symlink_dest.write_bytes(sentinel)
        symlink_env = dict(env, MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(symlink_marker),
                           MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="10")
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", symlink_dest)], cwd=str(root),
                                env=symlink_env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("marker hook rejects an intermediate symlink escaping test-owned space",
              observed and not (escape_target / "escaped.marker").exists() and
              proc.returncode == -signal.SIGINT and symlink_dest.read_bytes() == sentinel,
              f"escaped={(escape_target / 'escaped.marker').exists()} rc={proc.returncode}")
        symlink_marker.unlink(missing_ok=True)
        symlink_dir.unlink(missing_ok=True)
        symlink_dest.unlink(missing_ok=True)
        outside_dest.unlink(missing_ok=True)

        # Delayed in-flight handler: commit won while the handler is still
        # delayed; teardown must wait for handler completion, read the signal
        # and re-raise it, leaving the complete destination intact (SIGINT and
        # SIGTERM; survives under ASan if available).
        for sig, name in ((signal.SIGINT, "SIGINT"), (signal.SIGTERM, "SIGTERM")):
            marker = root / "tmp" / f"handler-{name}.marker"
            if marker.exists():
                marker.unlink()
            dest = out / f"commit-won-{name}.pdf"
            if dest.exists():
                dest.unlink()
            delayed_env = dict(env,
                               MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS="1000",
                               MAD_CLI_TEST_SIGNAL_HANDLER_MARKER=str(marker))
            proc = subprocess.Popen([str(mad), *export_args(small_doc, "pdf", dest)], cwd=str(root),
                                    env=delayed_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed = wait_for_staging(proc, out)
            check(f"delayed {name}: export reaches staging", observed, proc.poll())
            if observed and proc.poll() is None:
                proc.send_signal(sig)
            marker_seen = wait_for_file(marker, 3.0)
            try:
                so, se = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"delayed {name}: handler entered and state outlived export completion",
                  observed and marker_seen, f"observed={observed} marker={marker_seen}")
            check(f"delayed {name}: process still terminates by signal",
                  proc.returncode == -sig, f"rc={proc.returncode} out={so[-200:]} err={se[-300:]}")
            check(f"delayed {name}: committed destination is complete and unstaged",
                  dest.exists() and dest.read_bytes() == oracle_small and not staging_files(out),
                  f"exists={dest.exists()} bytes={dest.stat().st_size if dest.exists() else 0} "
                  f"oracle={len(oracle_small)} staging={[p.name for p in staging_files(out)]}")
            if dest.exists():
                dest.unlink()

        # SIGTERM near staging cancels cooperatively, preserves existing
        # destination, removes staging, and retry publishes the complete PDF.
        long_pdf = out / "long-oracle.pdf"
        p = run(mad, export_args(long_doc, "pdf", long_pdf), root, env)
        oracle_long = long_pdf.read_bytes() if p.returncode == 0 else b""
        check("long PDF oracle exports", p.returncode == 0 and valid_pdf(long_pdf),
              f"rc={p.returncode} {p.stderr[:300]}")
        term_dest = out / "term.pdf"
        term_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", term_dest)], cwd=str(root),
                                env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        check("SIGTERM near staging: staging appeared", observed, proc.poll())
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("SIGTERM near staging: signal death preserves exit semantics",
              proc.returncode == -signal.SIGTERM, f"rc={proc.returncode} err={se[-300:]}")
        check("SIGTERM near staging: existing destination preserved and staging removed",
              term_dest.read_bytes() == sentinel and not staging_files(out) and
              unrelated.read_bytes() == b"keep",
              f"dest_ok={term_dest.read_bytes() == sentinel} staging={[p.name for p in staging_files(out)]}")
        retry = run(mad, export_args(long_doc, "pdf", term_dest), root, env)
        check("SIGTERM retry publishes the complete PDF",
              retry.returncode == 0 and term_dest.read_bytes() == oracle_long,
              f"rc={retry.returncode}")

        # Repeated delivery near staging: first signal wins and still unwinds.
        repeat_dest = out / "repeat.pdf"
        repeat_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", repeat_dest)], cwd=str(root),
                                env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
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
        check("repeated delivery terminates by a delivered signal and preserves destination",
              observed and proc.returncode in (-signal.SIGINT, -signal.SIGTERM) and
              repeat_dest.read_bytes() == sentinel and not staging_files(out),
              f"observed={observed} rc={proc.returncode} dest_ok={repeat_dest.read_bytes() == sentinel} "
              f"staging={[p.name for p in staging_files(out)]}")

        # Post-commit teardown delivery: the export has published its complete
        # destination and is in finish/teardown when the signal arrives.  The
        # signal must still terminate by signal death and leave complete output.
        for sig, name in ((signal.SIGINT, "SIGINT"), (signal.SIGTERM, "SIGTERM")):
            teardown_dest = out / f"teardown-{name}.pdf"
            if teardown_dest.exists():
                teardown_dest.unlink()
            teardown_env = dict(env, MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS="5000")
            proc = subprocess.Popen([str(mad), *export_args(small_doc, "pdf", teardown_dest)],
                                    cwd=str(root), env=teardown_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            committed = wait_for_file(teardown_dest, 10.0)
            poll_at_send = proc.poll() if committed else None
            sent = False
            t_sent = time.monotonic()
            if committed and poll_at_send is None:
                proc.send_signal(sig)
                sent = True
            try:
                so, se = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"teardown {name}: signal death with complete committed output",
                  committed and sent and proc.returncode == -sig and teardown_dest.exists() and
                  teardown_dest.read_bytes() == oracle_small and not staging_files(out),
                  f"committed={committed} poll_at_send={poll_at_send} sent={sent} "
                  f"rc={proc.returncode} after_s={round(time.monotonic()-t_sent, 3)} "
                  f"bytes={teardown_dest.stat().st_size if teardown_dest.exists() else 0} "
                  f"staging={[p.name for p in staging_files(out)]} err={se[-300:]}")
            if teardown_dest.exists():
                teardown_dest.unlink()

        # Transition window: while finish has blocked signals and restored
        # dispositions, a signal delivered to the process becomes pending and
        # must still terminate the process by signal with the committed output.
        for sig, name in ((signal.SIGINT, "SIGINT"), (signal.SIGTERM, "SIGTERM")):
            transition_dest = out / f"transition-{name}.pdf"
            transition_dest.unlink(missing_ok=True)
            transition_env = dict(env, MAD_CLI_TEST_SIGNAL_TRANSITION_DELAY_MS="1500")
            proc = subprocess.Popen([str(mad), *export_args(small_doc, "pdf", transition_dest)],
                                    cwd=str(root), env=transition_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            committed = wait_for_file(transition_dest, 10.0)
            if committed:
                time.sleep(0.15)
            sent = False
            if committed and proc.poll() is None:
                proc.send_signal(sig)
                sent = True
            try:
                so, se = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"transition {name}: pending signal during ownership transition is not lost",
                  committed and sent and proc.returncode == -sig and transition_dest.exists() and
                  transition_dest.read_bytes() == oracle_small and not staging_files(out),
                  f"committed={committed} sent={sent} rc={proc.returncode} err={se[-300:]}")
            transition_dest.unlink(missing_ok=True)

        # Ordering: a signal delivered as soon as the operation's staging file
        # is visible must be handled cooperatively.  The hooks build delays
        # monitor start; the operation must not create its staging object until
        # the handlers are installed, so this delay cannot expose a staged file
        # to the default disposition (which would kill it without cleanup).
        for sig, name in ((signal.SIGINT, "SIGINT"), (signal.SIGTERM, "SIGTERM")):
            ordered_dest = out / f"ordered-{name}.pdf"
            ordered_dest.write_bytes(sentinel)
            ordered_env = dict(env, MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS="1500")
            proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", ordered_dest)],
                                    cwd=str(root), env=ordered_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed = wait_for_staging(proc, out)
            if observed and proc.poll() is None:
                proc.send_signal(sig)
            try:
                so, se = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"staging visibility follows handler installation ({name})",
                  observed and proc.returncode == -sig and ordered_dest.read_bytes() == sentinel and
                  not staging_files(out) and unrelated.read_bytes() == b"keep",
                  f"observed={observed} rc={proc.returncode} "
                  f"dest_ok={ordered_dest.read_bytes() == sentinel} "
                  f"staging={[p.name for p in staging_files(out)]} err={se[-300:]}")
            for leftover in staging_files(out):
                leftover.unlink()

        # Startup delivery: signal sent immediately when the process starts is
        # never swallowed (either default death or monitored cancellation).
        early_dest = out / "early.pdf"
        early_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", early_dest)], cwd=str(root),
                                env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            proc.send_signal(signal.SIGINT)
        except ProcessLookupError:
            pass
        try:
            so, se = proc.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("startup signal is not swallowed",
              proc.returncode == -signal.SIGINT and early_dest.read_bytes() == sentinel,
              f"rc={proc.returncode} dest_ok={early_dest.read_bytes() == sentinel} err={se[-300:]}")

        # Failed source creation must restore SIGINT/SIGTERM (not leave ignored).
        for hook, sig, label in (("interrupt", signal.SIGINT, "SIGINT"),
                                 ("terminate", signal.SIGTERM, "SIGTERM"),
                                 ("both", signal.SIGTERM, "both/SIGTERM")):
            fail_dest = out / f"fail-{hook}.pdf"
            fail_dest.write_bytes(sentinel)
            fail_env = dict(env, MAD_CLI_TEST_FAIL_SIGNAL_SOURCE=hook)
            proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", fail_dest)], cwd=str(root),
                                    env=fail_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed = wait_for_staging(proc, out)
            if observed and proc.poll() is None:
                proc.send_signal(sig)
            try:
                so, se = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            check(f"failed source creation ({label}) does not swallow the signal",
                  observed and proc.returncode == -sig and fail_dest.read_bytes() == sentinel,
                  f"observed={observed} rc={proc.returncode} dest_ok={fail_dest.read_bytes() == sentinel}")
            for leftover in staging_files(out):
                leftover.unlink()
        # A partial handler-installation failure restores the earlier signal
        # disposition as well instead of leaving one signal handled.
        rollback_dest = out / "rollback-install.pdf"
        rollback_dest.write_bytes(sentinel)
        rollback_env = dict(env, MAD_CLI_TEST_FAIL_SIGNAL_SOURCE="terminate")
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", rollback_dest)],
                                cwd=str(root), env=rollback_env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("partial handler install failure restores the earlier disposition",
              observed and proc.returncode == -signal.SIGINT and
              rollback_dest.read_bytes() == sentinel and len(staging_files(out)) >= 1,
              f"observed={observed} rc={proc.returncode} "
              f"dest_ok={rollback_dest.read_bytes() == sentinel} "
              f"staging={[p.name for p in staging_files(out)]} err={se[-300:]}")
        for leftover in staging_files(out):
            leftover.unlink()
        rollback_dest.unlink(missing_ok=True)

        # Pipe setup (fcntl) failure cleans up the partial monitor and leaves
        # the default dispositions: ordinary export still succeeds, and a
        # signal after staging terminates under the default disposition rather
        # than hanging or leaving a half-installed handler.
        pipe_normal = out / "pipe-setup-normal.pdf"
        p = run(mad, export_args(small_doc, "pdf", pipe_normal), root,
                dict(env, MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL="nonblock"))
        check("pipe fcntl setup failure leaves ordinary export working",
              p.returncode == 0 and valid_pdf(pipe_normal), f"rc={p.returncode} {p.stderr[:200]}")
        pipe_sig_dest = out / "pipe-setup-signal.pdf"
        pipe_sig_dest.write_bytes(sentinel)
        pipe_env = dict(env, MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL="cloexec")
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", pipe_sig_dest)],
                                cwd=str(root), env=pipe_env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed = wait_for_staging(proc, out)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("pipe fcntl setup failure leaves default signal disposition and cleans up",
              observed and proc.returncode == -signal.SIGINT and
              pipe_sig_dest.read_bytes() == sentinel and len(staging_files(out)) >= 1,
              f"observed={observed} rc={proc.returncode} "
              f"dest_ok={pipe_sig_dest.read_bytes() == sentinel} "
              f"staging={[p.name for p in staging_files(out)]} err={se[-300:]}")
        for leftover in staging_files(out):
            leftover.unlink()
        pipe_sig_dest.unlink(missing_ok=True)

        # With both sources unavailable, ordinary export still succeeds and
        # restores dispositions.
        fail_normal = out / "fail-normal.pdf"
        p = run(mad, export_args(small_doc, "pdf", fail_normal), root,
                dict(env, MAD_CLI_TEST_FAIL_SIGNAL_SOURCE="both"))
        check("failed source creation does not break ordinary export",
              p.returncode == 0 and valid_pdf(fail_normal), f"rc={p.returncode} {p.stderr[:200]}")

        # The opt-in binary carries the test hooks; the production binary checks
        # in run-signal-production-tests.py assert their absence.
        binary_bytes = mad.read_bytes()
        check("instrumented binary contains the gated signal test hooks",
              all(token in binary_bytes for token in (
                  b"MAD_CLI_TEST_SIGNAL_HANDLER_MARKER", b"MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS",
                  b"MAD_CLI_TEST_FAIL_SIGNAL_SOURCE", b"MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS",
                  b"MAD_CLI_TEST_SIGNAL_TRANSITION_DELAY_MS",
                  b"MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS",
                  b"MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL")),
              "hook strings missing from opt-in build")
    finally:
        try:
            # Remove only scratch directories created during this run; default
            # signal-death hook cases cannot run process cleanup themselves.
            for path in scratch_paths(Path(root) / "tmp"):
                if str(path) not in baseline_scratch:
                    shutil.rmtree(path, ignore_errors=True)
        except Exception:
            pass
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nSIGNALLIFETIME {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
