#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""BUG-112 SQLite source-file preservation acceptance tests (public CLI paths).

Exercises the released public `mad` refresh/export/result commands against
disposable synthetic SQLite sources in an isolated work directory.  A
configured source file is user property: connecting to or validating it must
never unlink, truncate, recreate or replace it, including zero-byte files,
unavailable metadata, unsupported formats and files around and above 2 GiB.

Every expected value and every existence/length/content/identity observation
is computed independently in Python from the fixture's own bytes, never read
back from the implementation under test.  Source files are synthetic and live
only under the run's `--work` directory.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import sqlite3
import stat as stat_module
import subprocess
import sys
import time
from pathlib import Path

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("mad_bug112_d3b", HERE / "run-result-integrity-r10d3b-tests.py")
d3b = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(d3b)
Mad = d3b.Mad

PASS = 0
FAIL = 0
SKIP = 0

SENTINEL = b"BUG-112 PRE-EXISTING DESTINATION SENTINEL\n"
SCHEMA = "CREATE TABLE ledger(entry_id INTEGER PRIMARY KEY, label TEXT, payload BLOB);"
ROWS = [
    (1, "north", b"alpha"),
    (2, "south", b"beta"),
    (3, "east", b"gamma"),
]
EXPECTED_ROWS = [[1, "north", "YWxwaGE="], [2, "south", "YmV0YQ=="], [3, "east", "Z2FtbWE="]]
PROGRAM = (
    "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
    "  SELECT l.entry_id, l.label, l.payload FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n"
)
BOUNDARY_SIZES = [2147483647, 2147483648, 2147483649]
LARGE_BLOB_BYTES = 268435456  # 256 MiB zero blob per row
LARGE_BLOB_ROWS = 9           # 9 x 256 MiB = 2,415,919,104 bytes > 2^31
METADATA_SEAM_ENV = "MAD_TEST_FAIL_SOURCE_FILE_METADATA"
SHIPPING_SEAM_TOKEN = METADATA_SEAM_ENV.encode("ascii")


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:2400]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


def run_mad(mad: Mad, args, case: Path, home: Path, extra_env=None, timeout: int = 900):
    env = mad.env(home)
    if extra_env:
        env.update(extra_env)
    # Decode explicitly: Windows child output can contain UTF-8 curly quotes that
    # the locale codec (cp1252) rejects; text=True alone would raise in the
    # subprocess reader thread and leave stdout/stderr None.
    proc = subprocess.run([str(mad.binary), *args], cwd=str(case), env=env,
                          input="", capture_output=True, encoding="utf-8", errors="replace",
                          timeout=timeout)
    return proc


def payload_of(proc) -> dict:
    try:
        data = json.loads(proc.stdout)
        return data if isinstance(data, dict) else {"__raw__": proc.stdout[:1000]}
    except Exception:
        return {"__raw__": proc.stdout[:1000], "__stderr__": proc.stderr[:500]}


def stream_sha256(path: Path, chunk: int = 1 << 20) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            block = handle.read(chunk)
            if not block:
                break
            digest.update(block)
    return digest.hexdigest()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def source_state(path: Path) -> dict:
    """Independent existence/length/identity/content observation."""
    try:
        st = os.stat(path)
    except FileNotFoundError:
        return {"exists": False}
    state = {
        "exists": True,
        "regular": stat_module.S_ISREG(st.st_mode),
        "size": st.st_size,
        "dev": st.st_dev,
        "ino": st.st_ino,
        "mtime_ns": st.st_mtime_ns,
        "mode": stat_module.S_IMODE(st.st_mode),
    }
    if state["regular"]:
        try:
            state["sha256"] = stream_sha256(path)
        except OSError as exc:
            state["sha256"] = f"unreadable:{exc.errno}"
    return state


def same_identity_and_content(before: dict, after: dict) -> tuple[bool, str]:
    keys = ["exists", "regular", "size", "dev", "ino", "mtime_ns", "sha256"]
    for key in keys:
        if before.get(key) != after.get(key):
            return False, f"{key}: {before.get(key)!r} -> {after.get(key)!r}"
    return True, ""


def file_content_unchanged(before: dict, after: dict, *, ignore_mode: bool = False) -> tuple[bool, str]:
    keys = ["exists", "size", "sha256", "dev", "ino", "mtime_ns"]
    for key in keys:
        if before.get(key) != after.get(key):
            return False, f"{key}: {before.get(key)!r} -> {after.get(key)!r}"
    if not ignore_mode and before.get("mode") != after.get("mode"):
        return False, f"mode: {before.get('mode')!r} -> {after.get('mode')!r}"
    return True, ""


def sidecar_paths(path: Path) -> list[Path]:
    return [Path(str(path) + suffix) for suffix in ("-journal", "-wal", "-shm")]


def write_small_source(path: Path, rows=ROWS) -> None:
    if path.exists():
        path.unlink()
    con = sqlite3.connect(str(path))
    con.executescript(SCHEMA)
    con.executemany("INSERT INTO ledger VALUES (?,?,?)", rows)
    con.commit()
    con.close()


def write_sparse_file(path: Path, size: int) -> None:
    if path.exists():
        path.unlink()
    with open(path, "wb") as handle:
        handle.truncate(size)


def write_large_valid_source(path: Path, blob_bytes: int, blob_rows: int) -> int:
    if path.exists():
        path.unlink()
    con = sqlite3.connect(str(path))
    con.execute("PRAGMA journal_mode=OFF")
    con.execute("PRAGMA synchronous=OFF")
    con.executescript(SCHEMA)
    con.executemany("INSERT INTO ledger VALUES (?,?,?)", ROWS)
    con.execute("CREATE TABLE bloat(bloat_id INTEGER PRIMARY KEY, data BLOB);")
    for index in range(1, blob_rows + 1):
        con.execute("INSERT INTO bloat(bloat_id, data) VALUES (?, zeroblob(?))",
                    (index, blob_bytes))
    con.commit()
    con.close()
    return os.path.getsize(path)


def author_document(mad: Mad, case: Path, home: Path) -> bool:
    source = case / "ledger.sqlite3"
    write_small_source(source)
    bindings = {"ledger": {"driver": "sqlite3", "file": source.name}}
    (case / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
    (case / "program.madql").write_text(PROGRAM, encoding="utf-8")
    capture = run_mad(mad, ["sources", "capture", "--bindings", "bindings.json",
                            "--source", "ledger", "--out", "schema.json", "--json"], case, home)
    if capture.returncode != 0:
        raise RuntimeError(f"capture failed: {capture.stdout} {capture.stderr}")
    save = run_mad(mad, ["madql", "save", "program.madql", "--bindings", "bindings.json",
                         "--snapshot", "schema.json", "--out", "Doc.mad", "--json"], case, home)
    if save.returncode != 0:
        raise RuntimeError(f"madql save failed: {save.stdout} {save.stderr}")
    return True


def locate_cache(mad: Mad, case: Path, home: Path) -> Path:
    inspected = payload_of(run_mad(mad, ["inspect", "Doc.mad", "--json"], case, home))
    cache_path = (inspected.get("cache") or {}).get("path")
    if isinstance(cache_path, str) and cache_path:
        candidate = Path(cache_path).parent
        if (candidate / "generation.json").is_file():
            return candidate
    for gen in home.rglob("generation.json"):
        return gen.parent
    raise RuntimeError(f"no published cache found: {inspected}")


def publication_state(cache: Path) -> dict:
    files = {}
    for path in sorted(cache.rglob("*")):
        if path.is_file() and not path.is_symlink():
            st = path.stat()
            files[str(path.relative_to(cache))] = (st.st_size, stream_sha256(path))
    return files


def result_rows(mad: Mad, case: Path, home: Path):
    proc = run_mad(mad, ["result", "Doc.mad", "--json"], case, home)
    return proc, payload_of(proc)


def seam_scan_roots(mad: Mad) -> list[Path]:
    roots = [mad.binary]
    framework = mad.binary.parent / "Frameworks" / "MADSqlite3.framework"
    if framework.is_dir():
        roots.append(framework)
    return roots


def scan_token(paths, token: bytes) -> int:
    count = 0
    for root in paths:
        root = Path(root)
        if root.is_file():
            candidates = [root]
        elif root.is_dir():
            candidates = [p for p in root.rglob("*") if p.is_file()]
        else:
            candidates = []
        for path in candidates:
            try:
                data = path.read_bytes()
            except OSError:
                continue
            if token in data:
                count += 1
    return count


def run_failed_refresh_checks(mad: Mad, case: Path, home: Path, source: Path,
                              cache: Path, previous_generation: str, label: str,
                              message_tokens: list[str], forbidden_tokens: list[str],
                              before_state: dict, expect_absent: bool = False,
                              failure_env=None) -> None:
    previous_publication = publication_state(cache)
    sentinel = case / f"{label}-sentinel.html"
    sentinel.write_bytes(SENTINEL)
    absent = case / f"{label}-absent.html"
    if absent.exists():
        absent.unlink()

    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home, extra_env=failure_env)
    payload = payload_of(proc)
    error = payload.get("error") or {}
    message = str(error.get("message") or "")
    check(f"{label}: refresh fails before publication",
          proc.returncode == 4 and payload.get("ok") is False and payload.get("published") is False,
          {"rc": proc.returncode, "stdout": proc.stdout[:600], "stderr": proc.stderr[:300]})
    check(f"{label}: refresh reports E_SOURCE with the expected error text",
          error.get("code") == "E_SOURCE" and all(t in message for t in message_tokens)
          and not any(t in message for t in forbidden_tokens),
          {"code": error.get("code"), "message": message})
    check(f"{label}: refresh keeps the previous publication available",
          (payload.get("available") or {}).get("generation") == previous_generation,
          {"available": payload.get("available"), "previous": previous_generation})

    after_state = source_state(source)
    if expect_absent:
        check(f"{label}: a missing source stays missing (no 0-byte file is created)",
              after_state.get("exists") is False, after_state)
    else:
        ok, detail = file_content_unchanged(before_state, after_state)
        check(f"{label}: source existence, length, content and identity are unchanged", ok, detail)

    check(f"{label}: previous published cache files are unchanged",
          publication_state(cache) == previous_publication,
          {"before": sorted(previous_publication), "after": sorted(publication_state(cache))})

    res_proc, res = result_rows(mad, case, home)
    check(f"{label}: previous published rows remain readable",
          res_proc.returncode == 0 and res.get("rows") == EXPECTED_ROWS
          and res.get("generation") == previous_generation,
          {"rc": res_proc.returncode, "generation": res.get("generation"), "rows": res.get("rows")})

    export_proc = run_mad(mad, ["export", "Doc.mad", "--format", "html",
                                "--out", sentinel.name, "--json"], case, home, extra_env=failure_env)
    export_payload = payload_of(export_proc)
    absent_proc = run_mad(mad, ["export", "Doc.mad", "--format", "html",
                                "--out", absent.name, "--json"], case, home, extra_env=failure_env)
    check(f"{label}: failed live export preserves the destination sentinel and creates no absent output",
          export_proc.returncode == 4 and (export_payload.get("error") or {}).get("code") == "E_SOURCE"
          and sentinel.read_bytes() == SENTINEL and not absent.exists() and absent_proc.returncode == 4,
          {"rc": export_proc.returncode, "same": sentinel.read_bytes() == SENTINEL,
           "absent": absent.exists(), "absentRc": absent_proc.returncode})
    if sentinel.exists():
        sentinel.unlink()


def section_state_matrix(mad: Mad, hooks_mad: Mad | None, case: Path, home: Path, work: Path):
    source = case / "ledger.sqlite3"
    author_document(mad, case, home)
    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
    payload = payload_of(proc)
    check("A: initial valid small-source refresh publishes",
          proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True,
          {"rc": proc.returncode, "stdout": proc.stdout[:600]})
    cache = locate_cache(mad, case, home)
    res_proc, res = result_rows(mad, case, home)
    check("A: initial result rows match independent expected values",
          res_proc.returncode == 0 and res.get("rows") == EXPECTED_ROWS, {"rows": res.get("rows")})
    original_bytes = source.read_bytes()

    # Valid small database: refresh succeeds and leaves the source untouched.
    before = source_state(source)
    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
    payload = payload_of(proc)
    generation_a = (payload.get("available") or {}).get("generation") or ""
    after = source_state(source)
    ok, detail = file_content_unchanged(before, after)
    check("A: valid small database refresh succeeds and leaves the source byte-identical", ok,
          {"detail": detail, "rc": proc.returncode, "payload": payload.get("error")})
    check("A: valid small refresh creates no SQLite sidecar files",
          not any(p.exists() for p in sidecar_paths(source)),
          [str(p) for p in sidecar_paths(source) if p.exists()])
    check("A: valid small refresh published a generation",
          proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True and bool(generation_a),
          payload)

    # Missing path.
    source.unlink()
    run_failed_refresh_checks(mad, case, home, source, cache, generation_a, "missing",
                              ["could not be found"], ["is empty"], {"exists": False}, expect_absent=True)
    source.write_bytes(original_bytes)

    # Zero-length existing file.
    source.write_bytes(b"")
    before = source_state(source)
    run_failed_refresh_checks(mad, case, home, source, cache, generation_a, "zero-length",
                              ["is empty", "left in place"], ["could not be found"], before)

    # Invalid nonempty data.
    garbage = bytes((index * 37 + 11) & 0xFF for index in range(8192))
    source.write_bytes(garbage)
    before = source_state(source)
    run_failed_refresh_checks(mad, case, home, source, cache, generation_a, "invalid-data",
                              ["not a database"], ["could not be found", "is empty"], before)

    # Unreadable source (POSIX, non-root): open failure preserves the file.
    if os.name == "posix":
        try:
            privileged = os.geteuid() == 0
        except AttributeError:
            privileged = False
        if privileged:
            skip("A: unreadable-source refresh", "running as root bypasses file permissions")
        else:
            source.write_bytes(original_bytes)
            before = source_state(source)
            original_mode = stat_module.S_IMODE(os.stat(source).st_mode)
            os.chmod(source, 0)
            try:
                mode_before = os.stat(source).st_mode
                previous_publication = publication_state(cache)
                proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
                payload = payload_of(proc)
                error = payload.get("error") or {}
                message = str(error.get("message") or "")
                check("A: unreadable source fails with E_SOURCE ConnectFailed text",
                      proc.returncode == 4 and payload.get("ok") is False and error.get("code") == "E_SOURCE"
                      and ("unable to open" in message or "could not be read" in message),
                      {"rc": proc.returncode, "message": message})
                check("A: unreadable source file is preserved",
                      os.path.exists(source) and stat_module.S_ISREG(os.stat(source).st_mode)
                      and os.stat(source).st_size == before["size"]
                      and os.stat(source).st_mode == mode_before,
                      source_state(source))
                check("A: unreadable source refresh keeps the previous publication",
                      publication_state(cache) == previous_publication
                      and (payload.get("available") or {}).get("generation") == generation_a,
                      payload.get("available"))
            finally:
                os.chmod(source, original_mode)
            after = source_state(source)
            ok, detail = file_content_unchanged(before, after)
            check("A: unreadable source content is unchanged after permissions are restored", ok, detail)
    else:
        skip("A: unreadable-source refresh", "POSIX permission mode is unavailable on Windows")

    # Valid small database again after all failures.
    source.write_bytes(original_bytes)
    before = source_state(source)
    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
    payload = payload_of(proc)
    after = source_state(source)
    ok, detail = file_content_unchanged(before, after)
    check("A: valid small database refresh succeeds again after failures",
          proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True, payload)
    check("A: post-failure valid refresh leaves the source byte-identical", ok, detail)
    res_proc, res = result_rows(mad, case, home)
    check("A: post-failure valid refresh publishes the expected rows",
          res_proc.returncode == 0 and res.get("rows") == EXPECTED_ROWS, {"rows": res.get("rows")})
    generation_restored = res.get("generation") or ""
    cache = locate_cache(mad, case, home)

    # Metadata unavailable through the deterministic seam.
    if hooks_mad is None:
        skip("A: metadata-unavailable seam refresh", "no --hooks-mad binary supplied")
    else:
        before = source_state(source)
        seam_env = {METADATA_SEAM_ENV: "all"}
        run_failed_refresh_checks(hooks_mad, case, home, source, cache, generation_restored, "metadata-seam",
                                  ["metadata", "could not be read"], ["could not be found", "is empty"], before,
                                  expect_absent=False, failure_env=seam_env)
        # The seam is compiled out of shipping builds: the same environment is inert there.
        shipping_before = source_state(source)
        proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home,
                       extra_env={METADATA_SEAM_ENV: "all"})
        payload = payload_of(proc)
        ok, detail = file_content_unchanged(shipping_before, source_state(source))
        check("A: the metadata seam is inert in the shipping binary",
              proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True and ok,
              {"rc": proc.returncode, "detail": detail, "error": payload.get("error")})
        shipping_roots = seam_scan_roots(mad)
        hooks_roots = seam_scan_roots(hooks_mad)
        shipping_hits = scan_token(shipping_roots, SHIPPING_SEAM_TOKEN)
        hooks_hits = scan_token(hooks_roots, SHIPPING_SEAM_TOKEN)
        check("A: shipping CLI artifacts contain no metadata-seam token",
              shipping_hits == 0, {"paths": [str(p) for p in shipping_roots], "hits": shipping_hits})
        check("A: hooks CLI artifacts contain the metadata-seam token (positive control)",
              hooks_hits > 0, {"paths": [str(p) for p in hooks_roots], "hits": hooks_hits})


def section_size_boundary(mad: Mad, case: Path, home: Path, work: Path):
    source = case / "ledger.sqlite3"
    if not (case / "Doc.mad").is_file():
        author_document(mad, case, home)
        proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
        if proc.returncode != 0:
            raise RuntimeError(f"boundary fixture initial refresh failed: {proc.stdout} {proc.stderr}")
    cache = locate_cache(mad, case, home)
    res_proc, res = result_rows(mad, case, home)
    if res_proc.returncode != 0 or res.get("rows") != EXPECTED_ROWS:
        raise RuntimeError(f"boundary fixture previous result mismatch: {res}")
    generation = res.get("generation") or ""
    original_bytes = source.read_bytes()

    for size in BOUNDARY_SIZES:
        label = f"boundary-{size}"
        write_sparse_file(source, size)
        before = source_state(source)
        check(f"{label}: sparse fixture has the requested exact length",
              before.get("exists") and before.get("regular") and before.get("size") == size, before)
        run_failed_refresh_checks(mad, case, home, source, cache, generation, label,
                                  ["not a database"], ["could not be found", "is empty"], before)

    source.write_bytes(original_bytes)
    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
    payload = payload_of(proc)
    res_proc, res = result_rows(mad, case, home)
    check("B: valid small source works again after the size-boundary scenarios",
          proc.returncode == 0 and payload.get("ok") is True
          and res_proc.returncode == 0 and res.get("rows") == EXPECTED_ROWS,
          {"rc": proc.returncode, "error": payload.get("error"), "rows": res.get("rows")})


def section_large_valid(mad: Mad, hooks_mad: Mad | None, case: Path, home: Path, work: Path):
    free_bytes = shutil.disk_usage(work).free
    required = 6 * 1024 ** 3
    if free_bytes < required:
        skip("C: valid SQLite source above 2 GiB", f"free space {free_bytes} below preflight {required}")
        return
    source = case / "ledger.sqlite3"
    if not (case / "Doc.mad").is_file():
        author_document(mad, case, home)
        proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
        if proc.returncode != 0:
            raise RuntimeError(f"large fixture initial refresh failed: {proc.stdout} {proc.stderr}")
    cache = locate_cache(mad, case, home)
    res_proc, res = result_rows(mad, case, home)
    if res_proc.returncode != 0 or res.get("rows") != EXPECTED_ROWS:
        raise RuntimeError(f"large fixture previous result mismatch: {res}")
    generation_before = res.get("generation") or ""

    started = time.time()
    created_size = write_large_valid_source(source, LARGE_BLOB_BYTES, LARGE_BLOB_ROWS)
    create_seconds = time.time() - started
    con = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    bloat_rows, bloat_bytes = con.execute("SELECT COUNT(*), SUM(LENGTH(data)) FROM bloat").fetchone()
    ledger_rows = con.execute("SELECT COUNT(*) FROM ledger").fetchone()[0]
    con.close()
    check("C: valid SQLite source fixture is above 2 GiB with independent integrity facts",
          created_size > 2147483648 and bloat_rows == LARGE_BLOB_ROWS
          and bloat_bytes == LARGE_BLOB_ROWS * LARGE_BLOB_BYTES and ledger_rows == len(ROWS),
          {"size": created_size, "bloatRows": bloat_rows, "bloatBytes": bloat_bytes,
           "ledgerRows": ledger_rows, "createSeconds": round(create_seconds, 2)})

    before = source_state(source)
    previous_publication = publication_state(cache)
    proc = run_mad(mad, ["refresh", "Doc.mad", "--json"], case, home)
    payload = payload_of(proc)
    after = source_state(source)
    check("C: refreshing a valid >2 GiB source succeeds",
          proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True,
          {"rc": proc.returncode, "stdout": proc.stdout[:600], "stderr": proc.stderr[:300]})
    ok, detail = file_content_unchanged(before, after)
    check("C: the valid >2 GiB source is preserved with identical length, content and identity",
          ok and after.get("size", 0) > 2147483648, {"detail": detail, "size": after.get("size")})
    check("C: the >2 GiB source refresh creates no SQLite sidecar files",
          not any(p.exists() for p in sidecar_paths(source)),
          [str(p) for p in sidecar_paths(source) if p.exists()])
    res_proc, res = result_rows(mad, case, home)
    check("C: the >2 GiB source refresh publishes the expected rows",
          res_proc.returncode == 0 and res.get("rows") == EXPECTED_ROWS, {"rows": res.get("rows")})
    check("C: the >2 GiB source refresh advances the generation",
          bool(res.get("generation")) and res.get("generation") != generation_before,
          {"before": generation_before, "after": res.get("generation")})
    con = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    ledger_after = con.execute("SELECT COUNT(*) FROM ledger").fetchone()[0]
    bloat_after = con.execute("SELECT COUNT(*), SUM(LENGTH(data)) FROM bloat").fetchone()
    con.close()
    check("C: the >2 GiB source remains a valid SQLite database after refresh",
          ledger_after == len(ROWS) and bloat_after == (LARGE_BLOB_ROWS, LARGE_BLOB_ROWS * LARGE_BLOB_BYTES),
          {"ledger": ledger_after, "bloat": bloat_after})

    # One failed refresh after the large publication keeps it intact.
    sentinel_state = publication_state(cache)
    generation_large = res.get("generation") or ""
    write_sparse_file(source, 2147483649)
    before_small = source_state(source)
    run_failed_refresh_checks(mad, case, home, source, cache, generation_large, "large-then-invalid",
                              ["not a database"], ["could not be found", "is empty"], before_small)
    check("C: previous large-source publication is unchanged", publication_state(cache) == sentinel_state,
          {"unchanged": publication_state(cache) == sentinel_state})


def main():
    global FAIL
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True, help="released public mad CLI binary")
    parser.add_argument("--hooks-mad", default=None, help="test-hooks mad CLI binary (MAD_TEST_HOOKS seam)")
    parser.add_argument("--work", required=True, help="fresh disposable work directory")
    parser.add_argument("--sections", default="ABC", help="subset of section letters to run (default ABC)")
    args = parser.parse_args()

    mad = Mad(Path(args.mad))
    hooks_mad = Mad(Path(args.hooks_mad)) if args.hooks_mad else None
    if hooks_mad is not None and not Path(args.hooks_mad).is_file():
        raise SystemExit(f"hooks binary not found: {args.hooks_mad}")
    work = Path(args.work).resolve()
    work.mkdir(parents=True, exist_ok=True)
    case = work / "case"
    if case.exists():
        shutil.rmtree(case)
    case.mkdir(parents=True)
    home = case / "home"
    (home / "tmp").mkdir(parents=True)
    (home / "Library" / "Caches").mkdir(parents=True)

    sections = args.sections.upper()
    if "A" in sections:
        section_state_matrix(mad, hooks_mad, case, home, work)
    if "B" in sections:
        section_size_boundary(mad, case, home, work)
    if "C" in sections:
        section_large_valid(mad, hooks_mad, case, home, work)

    print(f"\nBUG-112 source preservation: {PASS} passed, {FAIL} failed, {SKIP} skipped")
    if FAIL:
        sys.exit(1)


if __name__ == "__main__":
    main()
