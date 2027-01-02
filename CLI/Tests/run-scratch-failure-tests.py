#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Operation-scratch failure behavior for report layout/index caches (BUG-009).

Exercises the corrective rule that a formatter with a repeatable operation
override (madpreview / madpreview-qN / madprinter) either gets its private
0700 scratch directory or fails structurally before touching any layout/index
database.  Shared `.madac` files, cached generations, unrelated files and the
original destination must stay unchanged; no staging or scratch directory may
leak, and a clean retry must succeed.

Production runs cover missing/unusable temporary storage through the OS
environment.  With --instrumented (an opt-in -DMAD_TEST_HOOKS build) the suite
also injects scratch-directory creation failure, page-index/layout database
initialization failure (all/one database), exception during initialization,
and deferred scratch removal.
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
    for key in ("MAD_TEST_FAIL_SCRATCH_DIRECTORY", "MAD_TEST_FAIL_ARRAY_CACHE_INIT",
                "MAD_TEST_THROW_ARRAY_CACHE_INIT", "MAD_TEST_FAIL_SCRATCH_REMOVE",
                "MAD_CLI_TEST_SIGNAL_HANDLER_MARKER", "MAD_CLI_TEST_SIGNAL_HANDLER_DELAY_MS",
                "MAD_CLI_TEST_FAIL_SIGNAL_SOURCE", "MAD_CLI_TEST_SIGNAL_TEARDOWN_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_MONITOR_START_DELAY_MS",
                "MAD_CLI_TEST_SIGNAL_PIPE_FCNTL_FAIL"):
        env.pop(key, None)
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
        if not root.exists() or not root.is_dir():
            continue
        candidates = list(root.glob("mad-report-*"))
        for secure in root.glob("GNUstepSecure*"):
            if secure.is_dir():
                candidates.extend(secure.glob("mad-report-*"))
        paths.extend(sorted(p for p in candidates if p.is_dir()))
    return paths


def madac_map(document: Path) -> dict[str, str]:
    mapping: dict[str, str] = {}
    for path in sorted(document.parent.rglob("*.madac")):
        if path.is_file():
            mapping[str(path.relative_to(document.parent))] = sha_bytes(path.read_bytes())
    return mapping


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
            raise RuntimeError(f"fixture step failed {args}: {p.stderr[:500]} {p.stdout[:300]}")
    p = run(mad, ["layout", "apply", "layout.json", "--against", "Base.mad", "--out", "Template.mad", "--json"],
            work, env)
    if p.returncode != 0:
        raise RuntimeError(f"fixture layout apply failed: {p.stderr[:500]}")
    doc = work / "Template.mad"
    p = run(mad, ["refresh", str(doc), "--json"], work, env)
    if p.returncode != 0:
        raise RuntimeError(f"fixture refresh failed: {p.stderr[:500]}")
    return doc


def export_args(doc: Path, fmt: str, dest: Path, extra: list[str] | None = None) -> list[str]:
    return ["export", str(doc), "--cached", "--format", fmt, "--out", str(dest),
            "--deterministic", "--json", *(extra or [])]


def pinned_args(doc: Path, generation: str, fmt: str, dest: Path) -> list[str]:
    return ["export", str(doc), "--generation", generation, "--format", fmt, "--out", str(dest),
            "--deterministic", "--json"]


def valid_pdf(path: Path) -> bool:
    if not path.exists():
        return False
    data = path.read_bytes()
    return data.startswith(b"%PDF-") and b"%%EOF" in data[-4096:]


def drive_serve_export(mad: Path, doc: Path, paths: list[Path], env: dict, timeout: int = 60,
                       prefix: list[str] | None = None) -> list[dict]:
    import threading
    argv = [*(prefix or []), str(mad), "serve"]
    proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            cwd=str(doc.parent), env=env, text=True, bufsize=1)
    stderr_lines: list[str] = []

    def drain():
        try:
            for line in proc.stderr:
                stderr_lines.append(line)
                if len(stderr_lines) > 200:
                    del stderr_lines[:100]
        except Exception:
            pass
    reader = threading.Thread(target=drain, daemon=True)
    reader.start()
    exports: list[dict] = []
    next_id = 0

    def request(method: str, params: dict | None = None) -> dict:
        nonlocal next_id
        next_id += 1
        payload = {"id": next_id, "method": method, "params": params or {}}
        proc.stdin.write(json.dumps(payload) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        if not line:
            raise RuntimeError("mad serve exited early: " + "".join(stderr_lines)[-500:])
        return json.loads(line)

    try:
        opened = request("open", {"path": str(doc)})
        handle = (opened.get("result") or {}).get("handle")
        if handle is None:
            exports.append({"open_error": opened})
        else:
            for path in paths:
                path.parent.mkdir(parents=True, exist_ok=True)
                exports.append(request("export", {"handle": handle, "format": "html", "path": str(path),
                                                  "deterministic": True}))
        try:
            request("shutdown")
        except Exception:
            pass
    except Exception as exc:
        exports.append({"error": str(exc)})
    finally:
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.wait(timeout=timeout)
        except Exception:
            proc.kill()
            proc.wait()
        reader.join(timeout=2)
    return exports

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True, type=Path)
    parser.add_argument("--instrumented", action="store_true",
                        help="binary built with -DMAD_TEST_HOOKS; exercise fault-injected seams")
    parser.add_argument("--rows", type=int, default=1200)
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    if not mad.exists():
        print(f"ERROR: mad binary not found: {mad}")
        return 2
    # macOS NSTemporaryDirectory() resolves to the per-user Darwin temp dir and
    # ignores TMPDIR.  Deny creating entries there with sandbox-exec while
    # keeping the fixture/destination under /private/tmp.
    sandbox_prefix: list[str] = []
    if sys.platform == "darwin" and shutil.which("sandbox-exec"):
        try:
            temp_path = subprocess.run(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"],
                                       capture_output=True, text=True, timeout=5).stdout.strip()
            if temp_path:
                real_temp = os.path.realpath(temp_path)
                sandbox_prefix = ["sandbox-exec", "-p",
                                  '(version 1)(allow default)(deny file-write-create (subpath "%s"))' % real_temp]
        except Exception:
            sandbox_prefix = []
    temp_root = "/private/tmp" if sys.platform == "darwin" else None
    root = Path(tempfile.mkdtemp(prefix="mad-scratch-failure-", dir=temp_root))
    try:
        home = root / "home"; tmp = root / "tmp"
        env = base_env(home, tmp)
        doc = make_fixture(mad, root, env, "fixture", args.rows)
        out = root / "out"; out.mkdir()
        sentinel = b"destination sentinel bytes"
        unrelated_a = out / ".mad-pdf-unrelated.part"; unrelated_a.write_bytes(b"unrelated-pdf")
        unrelated_b = out / ".mad-export-unrelated.part"; unrelated_b.write_bytes(b"unrelated-export")
        original_doc_sha = sha_bytes(doc.read_bytes())
        baseline_scratch = {str(p) for p in scratch_paths(tmp)}

        def new_scratch() -> list[str]:
            return sorted(str(p) for p in scratch_paths(tmp) if str(p) not in baseline_scratch)

        # Healthy oracle for HTML/PDF and shared-cache baseline (the healthy
        # operation creates or reuses only its own rows/publication data).
        oracle_html = out / "oracle.html"
        p = run(mad, export_args(doc, "html", oracle_html), root, env)
        check("healthy cached HTML oracle exports", p.returncode == 0 and oracle_html.exists(),
              f"rc={p.returncode} {p.stderr[:300]}")
        oracle_bytes = oracle_html.read_bytes() if oracle_html.exists() else b""
        oracle_sha = sha_bytes(oracle_bytes)
        baseline_madac = madac_map(doc)
        baseline_scratch = {str(p) for p in scratch_paths(tmp)}
        check("healthy export leaves no scratch directory", not new_scratch(), new_scratch())

        # A deep temporary root (the length of a default Python 3.13 temporary
        # workspace on Windows) must not push versioned per-operation layout
        # cache filenames past MAX_PATH; the scratch directory is unique per
        # operation, so the filename omits the publication generation there.
        deep_tmp = root / "deep-temp-root"
        while len(str(deep_tmp)) < 96:
            deep_tmp = deep_tmp / "nested-long-temp-segment"
        deep_tmp.mkdir(parents=True, exist_ok=True)
        deep_dest = out / "deep-temp.html"
        deep_env = dict(env, TMPDIR=str(deep_tmp), TMP=str(deep_tmp), TEMP=str(deep_tmp))
        p = run(mad, export_args(doc, "html", deep_dest), root, deep_env)
        check("deep temporary root HTML export succeeds and leaves no scratch directory",
              p.returncode == 0 and deep_dest.exists() and
              sha_bytes(deep_dest.read_bytes()) == oracle_sha and
              not list(deep_tmp.glob("mad-report-*")),
              f"rc={p.returncode} tmp={deep_tmp} stderr={p.stderr[-300:]}")
        deep_dest.unlink(missing_ok=True)

        def run_failing(arguments: list[str], case_env: dict) -> subprocess.CompletedProcess:
            prefix = [] if args.instrumented else sandbox_prefix
            if prefix:
                return subprocess.run([*prefix, str(mad), *arguments], cwd=str(root), env=case_env,
                                      stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=180)
            return run(mad, arguments, root, case_env)

        # A generator of failing/edge environments for both production and
        # opt-in builds.  Each case: (label, format, env override, expect exception).
        bad_tmp_file = root / "not-a-directory"
        bad_tmp_file.write_bytes(b"file blocks scratch directory creation")
        cases: list[tuple[str, str, dict, bool]] = [
            ("missing-unusable-TMPDIR", "html", {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file),
                                                 "TEMP": str(bad_tmp_file)}, False),
            ("missing-unusable-TMPDIR-pdf", "pdf", {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file),
                                                    "TEMP": str(bad_tmp_file)}, False),
            ("missing-unusable-TMPDIR-json-report", "json-report",
             {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file), "TEMP": str(bad_tmp_file)}, False),
        ]
        if args.instrumented:
            cases.extend([
                ("injected-scratch-directory", "html", {"MAD_TEST_FAIL_SCRATCH_DIRECTORY": "1"}, False),
                ("injected-index-database", "html", {"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "index"}, False),
                ("injected-layout-database", "html", {"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "layout"}, False),
                ("injected-both-databases-html", "html", {"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "all"}, False),
                ("injected-both-databases-pdf", "pdf", {"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "all"}, False),
                ("injected-exception-index-database", "html", {"MAD_TEST_THROW_ARRAY_CACHE_INIT": "1"}, True),
            ])

        for label, fmt, overrides, expect_exception in cases:
            for existing in (True, False):
                dest = out / f"{label}-{'existing' if existing else 'absent'}.{fmt}"
                if existing:
                    dest.write_bytes(sentinel)
                elif dest.exists():
                    dest.unlink()
                case_env = dict(env, **overrides)
                proc = run_failing(export_args(doc, fmt, dest), case_env)
                payload = {}
                try:
                    payload = json.loads(proc.stdout)
                except Exception:
                    pass
                if expect_exception:
                    ok = proc.returncode != 0 and not staging_files(out) and not new_scratch()
                    check(f"{label} ({'existing' if existing else 'absent'} destination) fails without staging/scratch leak",
                          ok, f"rc={proc.returncode} stderr={proc.stderr[-300:]}")
                else:
                    ok = (proc.returncode != 0 and payload.get("ok") is False and
                          (dest.read_bytes() == sentinel if existing else not dest.exists()))
                    check(f"{label} ({'existing' if existing else 'absent'} destination) returns structured failure and preserves destination",
                          ok, f"rc={proc.returncode} stdout={proc.stdout[:300]} stderr={proc.stderr[-200:]}")
                check(f"{label} ({'existing' if existing else 'absent'}) leaves no staging, scratch, or shared .madac change",
                      not staging_files(out) and not new_scratch() and madac_map(doc) == baseline_madac and
                      unrelated_a.read_bytes() == b"unrelated-pdf" and unrelated_b.read_bytes() == b"unrelated-export",
                      f"staging={[p.name for p in staging_files(out)]} scratch={new_scratch()} "
                      f"madac={madac_map(doc)} baseline={baseline_madac}")
                # Clean retry after removing the failing condition.
                if existing:
                    retry = run(mad, export_args(doc, fmt, dest), root, env)
                    retry_ok = retry.returncode == 0
                    if fmt == "html":
                        retry_ok = retry_ok and dest.read_bytes() == oracle_bytes
                    elif fmt == "pdf":
                        retry_ok = retry_ok and valid_pdf(dest)
                    check(f"{label} ({'existing' if existing else 'absent'}) clean retry succeeds",
                          retry_ok and not staging_files(out) and not new_scratch(),
                          f"rc={retry.returncode} stderr={retry.stderr[-200:]}")
                    dest.unlink(missing_ok=True)

        # Concurrent healthy sibling: a failing same-document export must not
        # corrupt or disturb a healthy sibling export of the same generation.
        sibling_fail = out / "sibling-fail.html"; sibling_fail.write_bytes(sentinel)
        sibling_ok = out / "sibling-ok.html"
        fail_env = dict(env, **({"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "all"} if args.instrumented
                               else {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file),
                                     "TEMP": str(bad_tmp_file)}))
        bad_prefix = [] if args.instrumented else sandbox_prefix
        bad_proc = subprocess.Popen([*bad_prefix, str(mad), *export_args(doc, "html", sibling_fail)], cwd=str(root),
                                    env=fail_env, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        good_proc = subprocess.Popen([str(mad), *export_args(doc, "html", sibling_ok)], cwd=str(root),
                                     env=env, stdin=subprocess.DEVNULL,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        bad_so, bad_se = bad_proc.communicate(timeout=120)
        good_so, good_se = good_proc.communicate(timeout=120)
        check("concurrent healthy sibling of a failing same-document export matches the serial oracle",
              bad_proc.returncode != 0 and sibling_fail.read_bytes() == sentinel and
              good_proc.returncode == 0 and sibling_ok.exists() and
              sha_bytes(sibling_ok.read_bytes()) == oracle_sha,
              f"bad_rc={bad_proc.returncode} good_rc={good_proc.returncode} {good_se[-200:]}")
        check("concurrent failure and sibling leave shared caches, unrelated files and scratch untouched",
              madac_map(doc) == baseline_madac and not staging_files(out) and not new_scratch() and
              unrelated_a.read_bytes() == b"unrelated-pdf" and unrelated_b.read_bytes() == b"unrelated-export",
              f"madac={madac_map(doc)} scratch={new_scratch()}")
        sibling_fail.unlink(missing_ok=True); sibling_ok.unlink(missing_ok=True)

        # Pinned cached generation: failure must not alter the reviewed generation
        # or its shared cache; the same pin retries to the exact oracle.
        inspect_payload = json.loads(run(mad, ["inspect", str(doc), "--json"], root, env).stdout)
        generation = ((inspect_payload.get("cache") or {}).get("generation")) or ""
        pinned_oracle = out / "pinned-oracle.html"
        p = run(mad, pinned_args(doc, generation, "html", pinned_oracle), root, env)
        check("pinned generation HTML oracle exports",
              bool(generation) and p.returncode == 0 and pinned_oracle.exists(),
              f"gen={generation} rc={p.returncode} {p.stderr[:200]}")
        pinned_bytes = pinned_oracle.read_bytes() if pinned_oracle.exists() else b""
        pinned_fail = out / "pinned-fail.html"; pinned_fail.write_bytes(sentinel)
        p = run_failing(pinned_args(doc, generation, "html", pinned_fail),
                        dict(env, **({"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "all"} if args.instrumented
                                     else {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file),
                                           "TEMP": str(bad_tmp_file)})))
        check("pinned generation export fails structurally and preserves destination/cache",
              p.returncode != 0 and pinned_fail.read_bytes() == sentinel and
              madac_map(doc) == baseline_madac and not new_scratch(),
              f"rc={p.returncode} madac={madac_map(doc)}")
        retry = run(mad, pinned_args(doc, generation, "html", pinned_oracle), root, env)
        check("pinned generation clean retry matches the reviewed oracle output",
              retry.returncode == 0 and pinned_oracle.read_bytes() == pinned_bytes,
              f"rc={retry.returncode}")
        pinned_fail.unlink(missing_ok=True); pinned_oracle.unlink(missing_ok=True)

        # Interruption: active scratch and staging are removed, destination preserved.
        long_doc = make_fixture(mad, root, env, "long", 4000)
        interrupt_dest = out / "interrupt.pdf"; interrupt_dest.write_bytes(sentinel)
        proc = subprocess.Popen([str(mad), *export_args(long_doc, "pdf", interrupt_dest)], cwd=str(root),
                                env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        deadline = time.monotonic() + 40.0
        observed = False
        while time.monotonic() < deadline:
            if staging_files(out):
                observed = True
                break
            if proc.poll() is not None:
                break
            time.sleep(0.002)
        if observed and proc.poll() is None:
            proc.send_signal(signal.SIGINT)
        try:
            so, se = proc.communicate(timeout=90)
        except subprocess.TimeoutExpired:
            proc.kill(); so, se = proc.communicate()
        check("interrupted export removes scratch and staging and preserves destination",
              observed and proc.returncode == -signal.SIGINT and interrupt_dest.read_bytes() == sentinel and
              not staging_files(out) and not new_scratch(),
              f"observed={observed} rc={proc.returncode} scratch={new_scratch()} staging={[p.name for p in staging_files(out)]}")
        interrupt_dest.unlink(missing_ok=True)

        # Document bytes and shared .madac remain unchanged throughout.
        check("original document and unrelated files are unchanged",
              sha_bytes(doc.read_bytes()) == original_doc_sha and
              unrelated_a.read_bytes() == b"unrelated-pdf" and
              unrelated_b.read_bytes() == b"unrelated-export")

        # Serve path: a request that cannot obtain private scratch fails rather
        # than writing the shared cache; a healthy serve export succeeds.
        serve_fail_dest = out / "serve-fail.html"
        serve_fail_dest.write_bytes(sentinel)
        serve_env = dict(env, **({"MAD_TEST_FAIL_ARRAY_CACHE_INIT": "all"} if args.instrumented
                                 else {"TMPDIR": str(bad_tmp_file), "TMP": str(bad_tmp_file),
                                       "TEMP": str(bad_tmp_file)}))
        serve_responses = drive_serve_export(mad, doc, [serve_fail_dest], serve_env,
                                             prefix=[] if args.instrumented else sandbox_prefix)
        export_response = serve_responses[0] if serve_responses else {}
        check("serve export with unavailable scratch fails structurally and preserves destination/shared cache",
              not export_response.get("result") and serve_fail_dest.read_bytes() == sentinel and
              madac_map(doc) == baseline_madac and not staging_files(out) and not new_scratch(),
              str(export_response)[:400])
        serve_ok_dest = out / "serve-ok.html"
        healthy_responses = drive_serve_export(mad, doc, [serve_ok_dest], env)
        healthy_export = healthy_responses[0] if healthy_responses else {}
        check("healthy serve export succeeds and leaves no scratch/staging",
              bool(healthy_export.get("result")) and serve_ok_dest.exists() and
              sha_bytes(serve_ok_dest.read_bytes()) == oracle_sha and
              not staging_files(out) and not new_scratch(),
              str(healthy_export)[:400])
        serve_fail_dest.unlink(missing_ok=True); serve_ok_dest.unlink(missing_ok=True)

        if args.instrumented:
            # Deferred scratch removal: a failed operation-end removal stays
            # owned and is retried; the one-shot process cleans it at exit.
            deferred_dest = out / "deferred.html"
            p = run(mad, export_args(doc, "html", deferred_dest), root,
                    dict(env, MAD_TEST_FAIL_SCRATCH_REMOVE="1"))
            check("deferred scratch removal still exports and cleans owned scratch by exit",
                  p.returncode == 0 and deferred_dest.exists() and
                  sha_bytes(deferred_dest.read_bytes()) == oracle_sha and
                  not staging_files(out) and not new_scratch(),
                  f"rc={p.returncode} scratch={new_scratch()}")
            deferred_dest.unlink(missing_ok=True)
            # Serve retry: first request's deferred cleanup is retried by the
            # next operation and the second export succeeds with no leak.
            delay_ok = out / "serve-deferred.html"
            responses = drive_serve_export(mad, doc, [delay_ok, out / "serve-deferred2.html"],
                                           dict(env, MAD_TEST_FAIL_SCRATCH_REMOVE="1"))
            result_count = sum(1 for r in responses if isinstance(r, dict) and r.get("result"))
            check("serve retries deferred scratch cleanup and completes both exports",
                  result_count >= 2 and delay_ok.exists() and not staging_files(out) and not new_scratch(),
                  f"responses={str(responses)[:400]} scratch={new_scratch()}")
            delay_ok.unlink(missing_ok=True)
            (out / "serve-deferred2.html").unlink(missing_ok=True)
    finally:
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nSCRATCHFAILURE {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
