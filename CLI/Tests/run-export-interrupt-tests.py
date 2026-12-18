#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3E.2B process tests for cooperative SIGINT export cancellation (BUG-006).

Spawns the compiled `mad` CLI, waits for the operation's own staging file to
appear beside the destination, sends SIGINT during a long cached PDF export and
checks that: the exporter unwinds through its normal failure path, only this
operation's staging file is removed, an existing destination remains
byte-identical, an absent destination stays absent, unrelated similarly named
files are untouched, the process still terminates by SIGINT, and a retry
succeeds.  Also covers ordinary failure, success with existing/absent
destinations, concurrent exports in one directory and the shared-writer HTML
backend.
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
    env.update({
        "CFFIXED_USER_HOME": str(home),
        "TMPDIR": str(tmp),
        "TMP": str(tmp),
        "TEMP": str(tmp),
        "NO_COLOR": "1",
        "MAD_LOCALE": "en",
    })
    if MESSAGES.exists():
        env["MAD_CLI_MESSAGES"] = str(MESSAGES)
    return env


def run(mad: Path, args: list[str], cwd: Path, env: dict, timeout: int = 180) -> subprocess.CompletedProcess:
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def staging_files(directory: Path) -> list[Path]:
    result = []
    for path in directory.iterdir():
        if not path.is_file():
            continue
        if not STAGING_RE.match(path.name):
            continue
        if "unrelated" in path.name or "keep" in path.name:
            continue
        result.append(path)
    return result


def wait_for_staging(process: subprocess.Popen, directory: Path, timeout: float = 30.0) -> tuple[bool, str]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        files = staging_files(directory)
        if files:
            return True, files[0].name
        if process.poll() is not None:
            return False, f"process exited early rc={process.returncode}"
        time.sleep(0.002)
    return False, "timed out waiting for staging file"


def wait_for_staging_count(processes: list[subprocess.Popen], directory: Path, count: int,
                           timeout: float = 30.0) -> tuple[bool, str]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        files = staging_files(directory)
        if len(files) >= count:
            return True, ",".join(sorted(p.name for p in files))
        if all(p.poll() is not None for p in processes):
            return False, "all processes exited early"
        time.sleep(0.002)
    return False, "timed out waiting for concurrent staging files"


def make_fixture(mad: Path, root: Path, env: dict, rows: int) -> Path:
    work = root / "fixture"
    work.mkdir(parents=True, exist_ok=True)
    db = work / "items.sqlite3"
    conn = sqlite3.connect(db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT, region TEXT)")
    conn.executemany("INSERT INTO items VALUES (?,?,?,?)",
                     [(i, f"Item {i:06d} has a moderately long description", f"{i}.25",
                       ("North", "South", "East", "West")[i % 4]) for i in range(1, rows + 1)])
    conn.commit()
    conn.close()
    (work / "bindings.json").write_text(json.dumps({"items": {"driver": "sqlite3", "file": db.name}}, indent="\t"))
    (work / "items.madql").write_text(
        "MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
        "  SELECT i.id, i.name, i.amount, i.region FROM items AS i ORDER BY i.id ASC;\n"
        "ROOT items;\n")
    proc = run(mad, ["sources", "capture", "--bindings", "bindings.json", "--source", "items",
                     "--out", "schema.json", "--json"], work, env)
    check("fixture schema capture exits 0", proc.returncode == 0, proc.stderr[:300])
    proc = run(mad, ["madql", "save", "items.madql", "--bindings", "bindings.json", "--snapshot", "schema.json",
                     "--out", "Base.mad", "--json"], work, env)
    check("fixture madql save exits 0", proc.returncode == 0, proc.stderr[:300])
    proc = run(mad, ["layout", "init", "Base.mad", "--style", "table", "--out", "layout.json", "--json"], work, env)
    check("fixture layout init exits 0", proc.returncode == 0, proc.stderr[:300])
    proc = run(mad, ["layout", "apply", "layout.json", "--against", "Base.mad", "--out", "Template.mad", "--json"],
               work, env)
    check("fixture layout apply exits 0", proc.returncode == 0, proc.stderr[:300])
    proc = run(mad, ["refresh", "Template.mad", "--json"], work, env)
    check("fixture refresh exits 0", proc.returncode == 0, proc.stderr[:300])
    return work / "Template.mad"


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
    parser.add_argument("--rows", type=int, default=8000)
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    if not mad.exists():
        print(f"ERROR: mad binary not found: {mad}")
        return 2
    root = Path(tempfile.mkdtemp(prefix="mad-3e2b-interrupt-"))
    try:
        home = root / "home"
        tmp = root / "tmp"
        env = base_env(home, tmp)
        doc = make_fixture(mad, root, env, args.rows)
        out = root / "out"
        out.mkdir()
        sentinel = b"existing destination sentinel bytes"
        unrelated_pdf = out / ".mad-pdf-unrelated.part"
        unrelated_export = out / ".mad-export-unrelated.part"
        unrelated_pdf.write_bytes(b"unrelated-pdf")
        unrelated_export.write_bytes(b"unrelated-export")

        # Success with existing and absent destinations.
        existing = out / "existing.pdf"
        existing.write_bytes(sentinel)
        proc = run(mad, export_args(doc, "pdf", existing), root, env)
        check("normal PDF export to an existing destination succeeds",
              proc.returncode == 0 and valid_pdf(existing), f"rc={proc.returncode} {proc.stdout[:300]} {proc.stderr[:300]}")
        first_bytes = existing.read_bytes()
        absent = out / "absent.pdf"
        proc = run(mad, export_args(doc, "pdf", absent), root, env)
        check("normal PDF export to an absent destination succeeds",
              proc.returncode == 0 and valid_pdf(absent), f"rc={proc.returncode} {proc.stderr[:300]}")
        check("deterministic PDF exports are byte-identical across destinations",
              existing.read_bytes() == absent.read_bytes(), (len(first_bytes), absent.stat().st_size if absent.exists() else 0))
        check("successful exports leave no staging and preserve unrelated files",
              not staging_files(out) and unrelated_pdf.read_bytes() == b"unrelated-pdf" and
              unrelated_export.read_bytes() == b"unrelated-export", [p.name for p in staging_files(out)])

        # Ordinary failure preserves destination and leaves no staging; retry succeeds.
        fail_dest = out / "fail.pdf"
        fail_dest.write_bytes(sentinel)
        fail_env = dict(env)
        fail_env["MAD_CLI_TEST_FAIL_EXPORT"] = "1"
        proc = run(mad, export_args(doc, "pdf", fail_dest), root, fail_env)
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {}
        check("ordinary export failure returns E_OUTPUT and preserves the destination",
              proc.returncode == 5 and payload.get("ok") is False and fail_dest.read_bytes() == sentinel and
              not staging_files(out), f"rc={proc.returncode} {proc.stdout[:300]}")
        proc = run(mad, export_args(doc, "pdf", fail_dest), root, env)
        check("retry after ordinary failure succeeds",
              proc.returncode == 0 and fail_dest.read_bytes() == first_bytes and not staging_files(out),
              f"rc={proc.returncode} {proc.stderr[:300]}")

        # Interruption during export: SIGINT unwinds cleanly, preserves destination,
        # removes only the operation's own staging file and preserves exit semantics.
        for label, destination_exists in (("existing-destination", True), ("absent-destination", False)):
            dest = out / f"interrupt-{label}.pdf"
            if destination_exists:
                dest.write_bytes(sentinel)
            elif dest.exists():
                dest.unlink()
            proc = subprocess.Popen([str(mad), *export_args(doc, "pdf", dest)], cwd=str(root), env=env,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            observed, observed_name = wait_for_staging(proc, out)
            check(f"SIGINT {label}: staging file appeared before commit", observed, observed_name)
            if not observed:
                if proc.poll() is None:
                    proc.kill()
                proc.communicate()
                continue
            proc.send_signal(signal.SIGINT)
            try:
                stdout, stderr = proc.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill()
                stdout, stderr = proc.communicate()
            check(f"SIGINT {label}: process terminates by SIGINT preserving exit semantics",
                  proc.returncode == -signal.SIGINT, f"rc={proc.returncode} out={stdout[:200]} err={stderr[:200]}")
            if destination_exists:
                check(f"SIGINT {label}: existing destination bytes are unchanged",
                      dest.read_bytes() == sentinel, len(dest.read_bytes()) if dest.exists() else "absent")
            else:
                check(f"SIGINT {label}: absent destination stays absent", not dest.exists(), dest.exists())
            remaining = staging_files(out)
            check(f"SIGINT {label}: only this operation's staging file is removed",
                  not remaining and unrelated_pdf.read_bytes() == b"unrelated-pdf" and
                  unrelated_export.read_bytes() == b"unrelated-export",
                  [p.name for p in remaining])
            proc = run(mad, export_args(doc, "pdf", dest), root, env)
            check(f"SIGINT {label}: retry succeeds and publishes a complete PDF",
                  proc.returncode == 0 and valid_pdf(dest) and dest.read_bytes() == first_bytes and
                  not staging_files(out), f"rc={proc.returncode} {proc.stderr[:300]}")
            dest.unlink()

        # Concurrent exports in one directory: interrupting one leaves the other intact.
        # Each process exports its own document copy so the test isolates the shared
        # output-directory staging lifetime.
        doc_b = doc.with_name("Template-B.mad")
        shutil.copy2(doc, doc_b)
        proc = run(mad, ["refresh", str(doc_b), "--json"], root, env)
        check("second document copy refreshes for concurrent export",
              proc.returncode == 0, proc.stderr[:300])
        conc_a = out / "concurrent-a.pdf"
        conc_b = out / "concurrent-b.pdf"
        conc_a.write_bytes(sentinel)
        if conc_b.exists():
            conc_b.unlink()
        proc_a = subprocess.Popen([str(mad), *export_args(doc, "pdf", conc_a)], cwd=str(root), env=env,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        proc_b = subprocess.Popen([str(mad), *export_args(doc_b, "pdf", conc_b)], cwd=str(root), env=env,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed, names = wait_for_staging_count([proc_a, proc_b], out, 2)
        check("concurrent exports both stage before commit", observed, names)
        if observed:
            proc_a.send_signal(signal.SIGINT)
        try:
            out_a, err_a = proc_a.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc_a.kill(); out_a, err_a = proc_a.communicate()
        try:
            out_b, err_b = proc_b.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            proc_b.kill(); out_b, err_b = proc_b.communicate()
        check("concurrent interrupt: interrupted process terminates by SIGINT",
              proc_a.returncode == -signal.SIGINT, f"rc={proc_a.returncode}")
        check("concurrent interrupt: interrupted destination is unchanged",
              conc_a.read_bytes() == sentinel, conc_a.stat().st_size if conc_a.exists() else "absent")
        check("concurrent interrupt: the other export completes with a complete PDF",
              proc_b.returncode == 0 and valid_pdf(conc_b) and conc_b.read_bytes() == first_bytes,
              f"rc={proc_b.returncode} {err_b[:200]}")
        check("concurrent interrupt: no staging remains and unrelated files stay intact",
              not staging_files(out) and unrelated_pdf.read_bytes() == b"unrelated-pdf" and
              unrelated_export.read_bytes() == b"unrelated-export",
              [p.name for p in staging_files(out)])

        # Shared-writer backend (HTML) interruption also cleans its staging file.
        html_dest = out / "interrupt.html"
        html_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(doc, "html", html_dest)], cwd=str(root), env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed, observed_name = wait_for_staging(proc, out)
        check("HTML interruption: staging file appeared before commit", observed, observed_name)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            stdout, stderr = proc.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill(); stdout, stderr = proc.communicate()
        check("HTML interruption: process terminates by SIGINT and leaves no staging",
              observed and proc.returncode == -signal.SIGINT and not staging_files(out) and
              html_dest.read_bytes() == sentinel and unrelated_pdf.read_bytes() == b"unrelated-pdf",
              f"observed={observed} rc={proc.returncode} staging={[p.name for p in staging_files(out)]}")
    finally:
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nEXPORTINTERRUPT {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
