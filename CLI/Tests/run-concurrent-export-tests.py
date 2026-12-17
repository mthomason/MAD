#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""BUG-009 regression: concurrent cached exports of one document.

Concurrent CLI exports of the same document/generation previously rewrote the
shared report layout scratch cache (.madac) files from every process, causing
SQLite lock failures and SIGSEGV.  The formatter now keeps operation-override
scratch caches in a private temporary directory; published result caches and
publication metadata remain shared read-only.  This process test verifies:

* 6 simultaneous same-document cached HTML exports over 15 rounds (90 total):
  all succeed with bytes equal to the serial oracle, no signals or lock errors;
* two same-document PDF exports overlap, one is SIGINT-cancelled while the
  other completes the exact serial PDF, with destination sentinels, unrelated
  files and owned staging verified;
* concurrent same-document PDF exports are exact;
* a pinned PDF reader racing a competing publication either renders the exact
  reviewed generation bytes or refuses explicitly (E_GENERATION), never mixed
  rows, while the new current generation is visible separately.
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


def sha_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def base_env(home: Path, tmp: Path) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env.update({"CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp), "TMP": str(tmp),
                "TEMP": str(tmp), "NO_COLOR": "1", "MAD_LOCALE": "en"})
    if MESSAGES.exists():
        env["MAD_CLI_MESSAGES"] = str(MESSAGES)
    return env


def run(mad: Path, args: list[str], cwd: Path, env: dict, timeout: int = 180) -> subprocess.CompletedProcess:
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def staging_files(directory: Path) -> list[Path]:
    return [p for p in directory.iterdir()
            if p.is_file() and STAGING_RE.match(p.name) and "unrelated" not in p.name]


def wait_for_staging_count(processes: list[subprocess.Popen], directory: Path, count: int,
                           timeout: float = 45.0) -> tuple[bool, str]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        files = staging_files(directory)
        if len(files) >= count:
            return True, ",".join(sorted(p.name for p in files))
        if all(p.poll() is not None for p in processes):
            return False, "all processes exited early: " + ",".join(str(p.returncode) for p in processes)
        time.sleep(0.002)
    return False, "timed out waiting for staging files"


def wait_for_staging(process: subprocess.Popen, directory: Path, timeout: float = 45.0) -> tuple[bool, str]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        files = staging_files(directory)
        if files:
            return True, files[0].name
        if process.poll() is not None:
            return False, f"process exited early rc={process.returncode}"
        time.sleep(0.002)
    return False, "timed out waiting for staging file"


def make_fixture(mad: Path, root: Path, env: dict, name: str, rows: int, marker: str) -> tuple[Path, Path]:
    work = root / name
    work.mkdir(parents=True, exist_ok=True)
    db = work / "items.sqlite3"
    conn = sqlite3.connect(db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT, region TEXT)")
    conn.executemany("INSERT INTO items VALUES (?,?,?,?)",
                     [(i, f"{marker} {i:06d}", f"{i}.25",
                       ("North", "South", "East", "West")[i % 4]) for i in range(1, rows + 1)])
    conn.commit()
    conn.close()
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
            raise RuntimeError(f"fixture step failed {args}: {p.stderr[:500]} {p.stdout[:500]}")
    p = run(mad, ["layout", "apply", "layout.json", "--against", "Base.mad", "--out", "Template.mad", "--json"],
            work, env)
    if p.returncode != 0:
        raise RuntimeError(f"fixture layout apply failed: {p.stderr[:500]} {p.stdout[:500]}")
    doc = work / "Template.mad"
    p = run(mad, ["refresh", str(doc), "--json"], work, env)
    if p.returncode != 0:
        raise RuntimeError(f"fixture refresh failed: {p.stderr[:500]} {p.stdout[:500]}")
    return doc, db


def export_args(doc: Path, fmt: str, dest: Path, extra: list[str] | None = None) -> list[str]:
    return ["export", str(doc), "--cached", "--format", fmt, "--out", str(dest),
            "--deterministic", "--json", *(extra or [])]


def valid_pdf(path: Path) -> bool:
    if not path.exists():
        return False
    data = path.read_bytes()
    return data.startswith(b"%PDF-") and b"%%EOF" in data[-4096:]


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


def scratch_dirs(tmp: Path) -> list[str]:
    return [str(p) for p in scratch_paths(tmp)]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True, type=Path)
    parser.add_argument("--rows", type=int, default=4000)
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    if not mad.exists():
        print(f"ERROR: mad binary not found: {mad}")
        return 2
    root = Path(tempfile.mkdtemp(prefix="mad-concurrent-export-"))
    baseline_scratch: set[str] = set()
    try:
        home, tmp = root / "home", root / "tmp"
        env = base_env(home, tmp)
        small_doc, _ = make_fixture(mad, root, env, "small", 20, "Small")
        long_doc, long_db = make_fixture(mad, root, env, "long", args.rows, "Alpha")
        out = root / "out"
        out.mkdir()
        baseline_scratch.update(str(p) for p in scratch_paths(tmp))
        def new_scratch() -> list[Path]:
            return [p for p in scratch_paths(tmp) if str(p) not in baseline_scratch]
        sentinel = b"destination sentinel bytes"
        unrelated = out / ".mad-pdf-unrelated.part"
        unrelated.write_bytes(b"unrelated")

        # Serial oracle for 6x15 same-document HTML exports.
        serial_html = out / "serial-oracle.html"
        p = run(mad, export_args(small_doc, "html", serial_html), root, env)
        check("serial cached HTML oracle exports",
              p.returncode == 0 and serial_html.exists(), p.stderr[:300])
        oracle = serial_html.read_bytes()
        oracle_sha = sha_bytes(oracle)
        serial2 = out / "serial-oracle-2.html"
        p2 = run(mad, export_args(small_doc, "html", serial2), root, env)
        check("serial HTML oracle is stable",
              p2.returncode == 0 and sha_bytes(serial2.read_bytes()) == oracle_sha,
              f"rc={p2.returncode}")

        # BUG-009 minimum: 6 processes x 15 rounds same doc/home/cache.
        failures: list[dict] = []
        total = 90
        for rnd in range(15):
            procs = []
            for i in range(6):
                dest = out / f"concurrent-{rnd}-{i}.html"
                procs.append((i, dest, subprocess.Popen(
                    [str(mad), *export_args(small_doc, "html", dest)], cwd=str(root), env=env,
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)))
            for i, dest, proc in procs:
                try:
                    so, se = proc.communicate(timeout=90)
                except subprocess.TimeoutExpired:
                    proc.kill(); so, se = proc.communicate()
                    failures.append({"round": rnd, "index": i, "reason": "timeout"})
                    continue
                ok = (proc.returncode == 0 and dest.exists() and sha_bytes(dest.read_bytes()) == oracle_sha
                      and "locked" not in se.lower())
                if not ok:
                    failures.append({"round": rnd, "index": i, "rc": proc.returncode,
                                     "signal": -proc.returncode if proc.returncode < 0 else None,
                                     "stderr": se[-500:], "exists": dest.exists()})
        check("90 concurrent same-document HTML exports all match serial oracle",
              len(failures) == 0, failures[:3])
        check("concurrent exports leave no staging or scratch directories",
              not staging_files(out) and not new_scratch(),
              (staging_files(out), [str(p) for p in new_scratch()]))

        # Serial PDF oracle on the long document.
        serial_pdf = out / "serial-oracle.pdf"
        p = run(mad, export_args(long_doc, "pdf", serial_pdf), root, env)
        check("serial cached PDF oracle exports",
              p.returncode == 0 and valid_pdf(serial_pdf), f"rc={p.returncode} {p.stderr[:300]}")
        pdf_oracle = serial_pdf.read_bytes()

        # Synchronized same-document cancellation while a second export succeeds.
        cancel_dest = out / "cancelled.pdf"
        second_dest = out / "survivor.pdf"
        cancel_dest.write_bytes(sentinel)
        if second_dest.exists():
            second_dest.unlink()
        proc_a = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", cancel_dest)], cwd=str(root), env=env,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        proc_b = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", second_dest)], cwd=str(root), env=env,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        observed, names = wait_for_staging_count([proc_a, proc_b], out, 2)
        check("two same-document PDF exports both stage before commit", observed, names)
        scratch_deadline = time.monotonic() + 5.0
        while (time.monotonic() < scratch_deadline and not new_scratch() and
               proc_a.poll() is None and proc_b.poll() is None):
            time.sleep(0.002)
        active_scratch = new_scratch()
        check("active formatter scratch directories are private 0700",
              bool(active_scratch) and all((p.stat().st_mode & 0o777) == 0o700 for p in active_scratch),
              [(str(p), oct(p.stat().st_mode & 0o777)) for p in active_scratch])
        if observed and proc_a.poll() is None:
            proc_a.send_signal(signal.SIGINT)
        try:
            out_a, err_a = proc_a.communicate(timeout=90)
        except subprocess.TimeoutExpired:
            proc_a.kill(); out_a, err_a = proc_a.communicate()
        try:
            out_b, err_b = proc_b.communicate(timeout=90)
        except subprocess.TimeoutExpired:
            proc_b.kill(); out_b, err_b = proc_b.communicate()
        check("same-document interrupt terminates by SIGINT and preserves its destination",
              proc_a.returncode == -signal.SIGINT and cancel_dest.read_bytes() == sentinel,
              f"rc={proc_a.returncode} err={err_a[-300:]}")
        check("competing same-document export completes exact PDF",
              proc_b.returncode == 0 and valid_pdf(second_dest) and second_dest.read_bytes() == pdf_oracle,
              f"rc={proc_b.returncode} err={err_b[-300:]}")
        check("same-document cancellation leaves no staging/unrelated changes",
              not staging_files(out) and unrelated.read_bytes() == b"unrelated",
              [p.name for p in staging_files(out)])
        if cancel_dest.exists(): cancel_dest.unlink()
        if second_dest.exists(): second_dest.unlink()

        # Six concurrent same-document PDF exports on the small document.
        serial_small_pdf = out / "small.pdf"
        p = run(mad, export_args(small_doc, "pdf", serial_small_pdf), root, env)
        small_pdf_oracle = serial_small_pdf.read_bytes() if p.returncode == 0 else b""
        procs = []
        for i in range(6):
            dest = out / f"small-pdf-{i}.pdf"
            procs.append((i, dest, subprocess.Popen(
                [str(mad), *export_args(small_doc, "pdf", dest)], cwd=str(root), env=env,
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)))
        pdf_ok = True
        for i, dest, proc in procs:
            try:
                so, se = proc.communicate(timeout=90)
            except subprocess.TimeoutExpired:
                proc.kill(); so, se = proc.communicate()
            if proc.returncode != 0 or not dest.exists() or dest.read_bytes() != small_pdf_oracle:
                pdf_ok = False
        check("six concurrent same-document PDF exports are exact",
              p.returncode == 0 and pdf_ok and valid_pdf(serial_small_pdf), f"serial_rc={p.returncode}")

        # Competing publication against a pinned reader (exact reviewed bytes or
        # documented E_GENERATION refusal; never mixed rows).
        inspect_payload = json.loads(run(mad, ["inspect", str(long_doc), "--json"], root, env).stdout)
        gen_a = ((inspect_payload.get("cache") or {}).get("generation")) or ""
        oracle_pin = out / "pinned-oracle-A.pdf"
        p_pin_oracle = run(mad, ["export", str(long_doc), "--generation", gen_a, "--format", "pdf",
                                 "--deterministic", "--out", str(oracle_pin), "--json"], root, env)
        check("pinned generation A PDF oracle exports",
              bool(gen_a) and p_pin_oracle.returncode == 0 and valid_pdf(oracle_pin),
              f"gen={gen_a} rc={p_pin_oracle.returncode} {p_pin_oracle.stderr[:300]}")
        oracle_pin_bytes = oracle_pin.read_bytes() if oracle_pin.exists() else b""
        pinned_dest = out / "pinned-during-publication.pdf"
        pinned_dest.write_bytes(sentinel)
        pinned = subprocess.Popen([str(mad), "export", str(long_doc), "--generation", gen_a,
                                   "--format", "pdf", "--deterministic", "--out", str(pinned_dest), "--json"],
                                  cwd=str(root), env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        staged, stage_name = wait_for_staging(pinned, out)
        check("pinned PDF reader reaches staging before competing publication", staged, stage_name)
        conn = sqlite3.connect(long_db)
        conn.execute("UPDATE items SET name = 'Competing ' || printf('%06d', id)")
        conn.commit(); conn.close()
        refresh = run(mad, ["refresh", str(long_doc), "--json"], root, env)
        try:
            pin_out, pin_err = pinned.communicate(timeout=90)
        except subprocess.TimeoutExpired:
            pinned.kill(); pin_out, pin_err = pinned.communicate()
        pin_payload = {}
        try:
            pin_payload = json.loads(pin_out)
        except Exception:
            pass
        pin_bytes_ok = pinned.returncode == 0 and pinned_dest.exists() and pinned_dest.read_bytes() == oracle_pin_bytes
        pin_refused = (pinned.returncode != 0 and
                       (pin_payload.get("error") or {}).get("code") == "E_GENERATION" and
                       pinned_dest.read_bytes() == sentinel)
        check("pinned reader competing with publication renders reviewed generation or explicit E_GENERATION",
              pin_bytes_ok or pin_refused,
              f"rc={pinned.returncode} code={(pin_payload.get('error') or {}).get('code')} out={pin_out[-300:]} err={pin_err[-300:]}")
        check("competing publication succeeds and becomes the distinct current generation",
              refresh.returncode == 0 and pinned_dest.exists(),
              f"rc={refresh.returncode} {refresh.stderr[:300]}")
        refresh_payload = json.loads(refresh.stdout) if refresh.returncode == 0 else {}
        gen_b = ((refresh_payload.get("available") or {}).get("generation")) or ""
        result_payload = run(mad, ["result", str(long_doc), "--json"], root, env)
        check("new current generation is distinct and contains only the new rows",
              refresh.returncode == 0 and bool(gen_b) and gen_b != gen_a and
              result_payload.returncode == 0 and "Competing" in result_payload.stdout and
              "Alpha" not in result_payload.stdout,
              f"genA={gen_a} genB={gen_b} result_rc={result_payload.returncode}")
        if pinned_dest.exists():
            pinned_dest.unlink()
        check("publication race leaves no staging or scratch directories",
              not staging_files(out) and not new_scratch(),
              (staging_files(out), [str(p) for p in new_scratch()]))
    finally:
        try:
            for path in scratch_paths(Path(root) / "tmp"):
                if str(path) not in baseline_scratch:
                    shutil.rmtree(path, ignore_errors=True)
        except Exception:
            pass
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nCONCURRENTEXPORT {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
