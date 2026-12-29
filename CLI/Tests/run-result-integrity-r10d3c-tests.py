#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0D3C result compatibility acceptance tests (CLI, serve and harness).

The D3B fixture builder and test harness are reused with independent,
test-only trusted source/context tokens.  Engine-derived definition and
source facts come from the real MAD execution-definition projection through
the compiled test harness; expected rows, IDs, counts, columns and errors are
computed independently in Python.  The released public `mad` binary is used
for real fresh executions and ordinary v1/v2 controls.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location(
    "mad_d3b_acceptance", HERE / "run-result-integrity-r10d3b-tests.py")
d3b = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(d3b)

ROWS = d3b.ROWS
PLAIN_KEYS = d3b.PLAIN_KEYS
PLAIN_SCHEMA = d3b.PLAIN_SCHEMA
SENTINEL = d3b.SENTINEL
Fixture = d3b.Fixture
ServeHarnessSession = d3b.ServeHarnessSession
expected_plain_rows = d3b.expected_plain_rows
expected_plain_machine_rows = d3b.expected_plain_machine_rows
expected_plain_exact_rows = d3b.expected_plain_exact_rows
expected_csv_bytes = d3b.expected_csv_bytes

PASS = 0
FAIL = 0
SKIP = 0


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:2200]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


# Synthetic, non-secret profile tokens.  Valid SHA-256/key-shaped hex values,
# chosen so accidental publication in logs, output or artifacts is detectable.
CTX_KEY_A = "a1f0" * 16
CTX_BIND_A = "b1e0" * 16
SOURCE_KEY_A = "c1d0" * 16
CTX_KEY_B = "d1c0" * 16
CTX_BIND_B = "e1b0" * 16
SOURCE_KEY_B = "f1a0" * 16
TC_A = {"keyId": CTX_KEY_A, "binding": CTX_BIND_A, "sourceKey": SOURCE_KEY_A}
TC_B = {"keyId": CTX_KEY_B, "binding": CTX_BIND_B, "sourceKey": SOURCE_KEY_B}
PARAM_CANARY = "424242"
PUBLIC_CANARIES = [
    CTX_KEY_A, CTX_BIND_A, SOURCE_KEY_A,
    CTX_KEY_B, CTX_BIND_B, SOURCE_KEY_B,
    PARAM_CANARY,
]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def run_bytes(fixture: Fixture, args, timeout: int = 180):
    return subprocess.run(
        [str(fixture.mad.binary), *args], cwd=str(fixture.case),
        env=fixture.env(), input=b"", capture_output=True, timeout=timeout)


def check_public_clean(label: str, fixture_or_root, texts, extra_paths=()) -> None:
    """No synthetic identity or parameter canary in public output, logs, names, evidence."""
    root = Path(getattr(fixture_or_root, "case", fixture_or_root))
    blob = "\n".join(t if isinstance(t, str) else t.decode("utf-8", "replace") for t in texts)
    found = [token for token in PUBLIC_CANARIES if token in blob]
    for path in extra_paths:
        path = Path(path)
        if path.exists() and path.is_file():
            try:
                content = path.read_text(encoding="utf-8", errors="replace")
            except Exception:
                content = ""
            found.extend(token for token in PUBLIC_CANARIES if token in content)
    names = []
    for path in root.rglob("*"):
        if any(token in path.name for token in PUBLIC_CANARIES):
            names.append(str(path))
    check(label + " leaks no synthetic token or parameter canary",
          not found and not names, {"tokens": found, "names": names})


def relativize_document(harness: d3b.Harness, fixture: Fixture, source_doc: Path,
                        destination: Path, filename: str = "ledger.sqlite3"):
    spec_path = fixture.case / f"relativize-{destination.parent.name}-{uuid.uuid4().hex[:8]}.json"
    report_path = fixture.case / f"relativize-{destination.parent.name}-{uuid.uuid4().hex[:8]}.report.json"
    spec_path.write_text(json.dumps({
        "relativize": {
            "source": str(Path(source_doc).resolve()),
            "destination": str(Path(destination).resolve()),
            "filename": filename,
        },
    }), encoding="utf-8")
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(spec_path), "--report", str(report_path),
         "--relativize-document"],
        cwd=str(fixture.case), env=harness.env(fixture.home), input="",
        capture_output=True, text=True, timeout=180)
    return proc, d3b.report_data(report_path)


def rebind_leaf_database(harness: d3b.Harness, fixture: Fixture, source_doc: Path,
                         destination: Path, query: str, target_source_filename: str):
    spec_path = fixture.case / f"rebind-{destination.stem}-{uuid.uuid4().hex[:8]}.json"
    report_path = fixture.case / f"rebind-{destination.stem}-{uuid.uuid4().hex[:8]}.report.json"
    spec_path.write_text(json.dumps({
        "rebind": {
            "source": str(Path(source_doc).resolve()),
            "destination": str(Path(destination).resolve()),
            "query": query,
            "targetSourceFilename": target_source_filename,
        },
    }), encoding="utf-8")
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(spec_path), "--report", str(report_path),
         "--rebind-query-database"],
        cwd=str(fixture.case), env=harness.env(fixture.home), input="",
        capture_output=True, text=True, timeout=180)
    return proc, d3b.report_data(report_path)


def facts_for_doc(harness: d3b.Harness, fixture: Fixture, doc_path: Path,
                  trusted_context: dict, tag: str):
    spec_path = fixture.case / f"definition-{tag}.spec.json"
    report_path = fixture.case / f"definition-{tag}.report.json"
    spec_path.write_text(json.dumps({
        "document": str(Path(doc_path).resolve()),
        "trustedContext": trusted_context,
    }), encoding="utf-8")
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(spec_path), "--report", str(report_path), "--definition"],
        cwd=str(fixture.case), env=harness.env(fixture.home), input="",
        capture_output=True, text=True, timeout=180)
    report = d3b.report_data(report_path)
    return proc, report.get("facts") or {}, report


def sources_recipe(facts: dict):
    return [{
        "driver": source["driver"],
        "identity": {
            "scheme": source["identityScheme"],
            "algorithm": source["identityAlgorithm"],
            "keyId": source["identityKeyId"],
            "digest": source["identityDigest"],
        },
    } for source in facts.get("derivedSources") or []]


def derived_publication(fixture: Fixture, facts: dict, trusted_context: dict, **kwargs):
    extra = dict(kwargs.pop("evidence_extra", {}) or {})
    if (fixture.parameterized and "parameterValueFingerprint" not in extra
            and fixture.genuine_parameter_fingerprint):
        extra["parameterValueFingerprint"] = dict(fixture.genuine_parameter_fingerprint)
    return fixture.build_publication(
        "healthy",
        definition_digest=facts["definitionDigest"],
        sources=sources_recipe(facts),
        context_key=trusted_context["keyId"],
        context_binding=trusted_context["binding"],
        derive_evidence=True,
        trusted_context=trusted_context,
        evidence_extra=extra,
        **kwargs)


def fresh_selection_spec(pub, new_doc: Path, output_path: Path,
                         trusted_context=None, evidence_extra=None):
    spec = json.loads(Path(pub["spec"]).read_text(encoding="utf-8"))
    spec.pop("provision", None)
    spec["document"] = str(Path(new_doc).resolve())
    spec["documentSha256"] = sha256_file(new_doc)
    if trusted_context is not None:
        spec["trustedContext"] = trusted_context
    if evidence_extra:
        spec.setdefault("evidence", {}).update(evidence_extra)
    output_path.write_text(json.dumps(spec), encoding="utf-8")
    return output_path


def write_madql_in_case(fixture: Fixture, program: str, out_name: str) -> Path:
    program_name = f"input-{Path(out_name).stem}.madql"
    (fixture.case / program_name).write_text(program, encoding="utf-8")
    proc = fixture.run(["madql", "save", program_name, "--bindings", "bindings.json",
                        "--snapshot", "schema.json", "--out", out_name, "--json"])
    if proc.returncode != 0:
        raise RuntimeError(f"madql save {out_name} failed: {proc.stdout} {proc.stderr}")
    return fixture.case / out_name


FILTER_PROGRAM = (
    "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
    "  SELECT l.amount, l.entry_id, l.label, l.note, l.qty, l.region "
    "FROM ledger AS l {where} ORDER BY l.entry_id ASC;\nROOT ledger;\n"
)


def filtered_fixture(mad: d3b.Mad, work: Path, name: str, where: str,
                     rows_subset) -> Fixture:
    f = Fixture(mad, work, name)
    authored = write_madql_in_case(f, FILTER_PROGRAM.format(where=where), "filtered.mad")
    authored.replace(f.doc)
    proc = f.run(["refresh", f.doc.name, "--json"])
    if proc.returncode != 0:
        raise RuntimeError(f"filtered refresh failed: {proc.stdout} {proc.stderr}")
    f.rows = list(rows_subset)
    f._locate_cache()
    f._read_genuine_entries()
    return f


def cache_snapshot(cache_dir: Path):
    cache_dir = Path(cache_dir)
    snap = {}
    for path in sorted(cache_dir.iterdir()):
        if not path.is_file() or path.name == ".publication.lock":
            continue
        data = path.read_bytes()
        st = path.stat()
        snap[path.name] = {
            "sha256": hashlib.sha256(data).hexdigest(),
            "bytes": len(data),
            "inode": st.st_ino,
            "mtime_ns": st.st_mtime_ns,
        }
    return snap


def export_debris(fixture: Fixture):
    return [p.name for p in fixture.case.iterdir()
            if p.name.startswith(".mad-export-") or p.name.startswith(".mad-cli-stdout-")]


def open_error(report: dict, index: int = 0) -> dict:
    attempts = report.get("openAttempts") or []
    if index >= len(attempts):
        return {}
    return attempts[index].get("error") or {}


# ---------------------------------------------------------------------------
# Known-answer control
# ---------------------------------------------------------------------------

def expected_ids_for(predicate: str):
    result = []
    for row in sorted(ROWS, key=lambda r: r[0]):
        entry_id = row[0]
        if predicate == ">=" and entry_id >= 2:
            result.append(entry_id)
        elif predicate == "<=" and entry_id <= 5:
            result.append(entry_id)
    return result


def section_known_answer(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    ge1 = [1, 2, 3, 4, 5, 9007199254740993]
    ge2 = [2, 3, 4, 5, 9007199254740993]
    le5 = [1, 2, 3, 4, 5]
    check("K independent literal IDs: >=1 is six including exact unsafe integer",
          sorted(r[0] for r in ROWS if r[0] >= 1) == ge1 and len(ge1) == 6, ge1)
    check("K independent literal IDs: >=2 and <=5 both count five with different rows",
          expected_ids_for(">=") == ge2 and expected_ids_for("<=") == le5
          and len(ge2) == len(le5) == 5 and ge2 != le5, (ge2, le5))

    base = Fixture(mad, work, "K-ledger")
    con = sqlite3.connect(base.source)
    try:
        sql_ge2 = [row[0] for row in con.execute(
            "SELECT entry_id FROM ledger WHERE entry_id >= 2 ORDER BY entry_id ASC")]
        sql_le5 = [row[0] for row in con.execute(
            "SELECT entry_id FROM ledger WHERE entry_id <= 5 ORDER BY entry_id ASC")]
        sql_ge1 = [row[0] for row in con.execute(
            "SELECT entry_id FROM ledger WHERE entry_id >= 1 ORDER BY entry_id ASC")]
    finally:
        con.close()
    check("K external SQLite predicate expectations preserve exact large integer",
          sql_ge1 == ge1 and sql_ge2 == ge2 and sql_le5 == le5,
          {"ge1": sql_ge1, "ge2": sql_ge2, "le5": sql_le5})

    for name, where, rows_subset, expected_ids in [
        ("K-ge2", "WHERE l.entry_id >= 2", [r for r in ROWS if r[0] >= 2], ge2),
        ("K-le5", "WHERE l.entry_id <= 5", [r for r in ROWS if r[0] <= 5], le5),
    ]:
        f = filtered_fixture(mad, work, name, where, rows_subset)
        proc, payload = f.json(["result", f.doc.name])
        rows = payload.get("rows") or []
        machine = expected_plain_machine_rows(rows_subset)
        got_ids = [int(row[1]) for row in rows]
        check(f"{name} fresh MAD execution returns literal ordered IDs",
              proc.returncode == 0 and got_ids == expected_ids and payload.get("rowCount") == 5,
              {"rc": proc.returncode, "ids": got_ids, "payload": payload})
        check(f"{name} column order, count and exact distinguishing values match independent oracle",
              [c.get("name") for c in payload.get("columns", [])] ==
              ["amount", "entry_id", "label", "note", "qty", "region"]
              and rows == machine
              and rows[0][0] == ("-40.25" if name == "K-ge2" else "1250.00")
              and rows[-1][2] == ("omega" if name == "K-ge2" else "Z\u00fcrich"),
              {"rows": rows, "expected": machine})
        if name == "K-ge2":
            check("K >=2 machine JSON preserves exact large integer in established string encoding",
                  rows[-1][1] == "9007199254740993" and b'9007199254740993' in proc.stdout.encode("utf-8"),
                  rows[-1])
        else:
            check("K <=5 result excludes unsafe large integer and starts with exact row 1",
                  all("9007199254740993" not in str(cell) for row in rows for cell in row)
                  and rows[0][2] == "alpha" and rows[0][0] == "1250.00",
                  rows[0])
        plain_proc = run_bytes(f, ["export", f.doc.name, "--cached", "--format", "csv"])
        expected_csv = expected_csv_bytes(PLAIN_KEYS, machine)
        check(f"{name} cached CSV preserves column order and literal integer digits",
              plain_proc.returncode == 0 and plain_proc.stdout == expected_csv,
              {"rc": plain_proc.returncode, "out": plain_proc.stdout[:600],
               "expected": expected_csv[:600]})
        exact_path = f.case / "exact.json"
        exact_proc = f.run(["export", f.doc.name, "--cached", "--format", "json",
                            "--exact", "--out", str(exact_path)])
        exact = json.loads(exact_path.read_text(encoding="utf-8")) if exact_path.exists() else {}
        check(f"{name} exact JSON matches independent typed rows",
              exact_proc.returncode == 0 and exact.get("format") == "mad.report/2"
              and exact.get("rows") == expected_plain_exact_rows(rows_subset),
              {"rc": exact_proc.returncode, "exact": exact})
        check_public_clean(f"{name} CLI output", f, [
            proc.stdout, proc.stderr, plain_proc.stdout, plain_proc.stderr,
            exact_path.read_text(encoding="utf-8") if exact_path.exists() else "",
        ])


# ---------------------------------------------------------------------------
# A3 MADQL predicate edit and A4/A5 effective definition/source resolution
# ---------------------------------------------------------------------------

def section_a_madql_and_resolution(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    # A3: persisted MADQL predicate edit through the supported apply path.
    f = Fixture(mad, work, "A3-param", parameterized=True)
    proc = f.run(["refresh", f.doc.name, "--param", "minimum=2", "--json"])
    check("A3 parameterized document setup refresh with minimum=2 succeeds",
          proc.returncode == 0, {"rc": proc.returncode, "out": proc.stdout[:300],
                                 "err": proc.stderr[:200]})
    f.rows = [r for r in ROWS if r[0] >= 2]
    f._locate_cache()
    f._read_genuine_entries()
    original_doc_sha = sha256_file(f.doc)

    emit = f.run(["madql", "emit", f.doc.name, "--out", "orig.madql", "--json"])
    original_program = (f.case / "orig.madql").read_text(encoding="utf-8") if emit.returncode == 0 else ""
    check("A3 canonical stored program contains the >= minimum predicate and six typed outputs",
          emit.returncode == 0 and "l.entry_id >= :minimum" in original_program
          and "l.region AS region" in original_program
          and "PARAMETER minimum INTEGER;" in original_program,
          {"rc": emit.returncode, "program": original_program[:600]})
    edited_program = original_program.replace("l.entry_id >= :minimum", "l.entry_id <= :minimum")
    check("A3 edited program changes only the persisted predicate",
          edited_program != original_program and "l.entry_id <= :minimum" in edited_program
          and "l.region AS region" in edited_program,
          edited_program[:600])
    (f.case / "edited.madql").write_text(edited_program, encoding="utf-8")
    same = f.run(["madql", "apply", "edited.madql", "--against", f.doc.name,
                  "--out", f.doc.name, "--json"])
    same_payload = d3b.run_json(same)
    check("A3 madql apply refuses to overwrite the original document in place (authoring-path limit)",
          same.returncode != 0 and same_payload.get("ok") is False
          and same_payload.get("error", {}).get("code") == "E_USAGE"
          and "cannot be --against" in same_payload.get("error", {}).get("message", ""),
          same_payload)
    applied = f.run(["madql", "apply", "edited.madql", "--against", f.doc.name,
                     "--out", "Edited.mad", "--json"])
    edited_path = f.case / "Edited.mad"
    check("A3 madql apply writes the edited document to a new path",
          applied.returncode == 0 and edited_path.is_file()
          and sha256_file(edited_path) != original_doc_sha,
          {"rc": applied.returncode, "out": applied.stdout[:300], "err": applied.stderr[:200]})
    reopened_emit = f.run(["madql", "emit", "Edited.mad", "--out", "reopened.madql", "--json"])
    reopened_program = ((f.case / "reopened.madql").read_text(encoding="utf-8")
                        if reopened_emit.returncode == 0 else "")
    check("A3 reopened saved document stores the edited predicate and unchanged output types",
          reopened_emit.returncode == 0 and "l.entry_id <= :minimum" in reopened_program
          and "PARAMETER minimum INTEGER;" in reopened_program
          and "l.region AS region" in reopened_program,
          {"rc": reopened_emit.returncode, "program": reopened_program[:600]})
    query_before_refresh = f.run(["result", "Edited.mad", "--json", "--param", "minimum=5"])
    query_payload = d3b.run_json(query_before_refresh)
    check("A3 edited document starts without inherited result rows",
          query_before_refresh.returncode != 0 and query_payload.get("ok") is False
          and "rows" not in query_payload,
          {"rc": query_before_refresh.returncode, "payload": query_payload})

    iso_a3 = work / "A3-isolated-edited"
    iso_a3.mkdir(parents=True)
    shutil.copyfile(edited_path, iso_a3 / "Edited.mad")
    shutil.copyfile(f.source, iso_a3 / "ledger.sqlite3")
    home_a3 = iso_a3 / "home"
    env_a3 = mad.env(home_a3)
    ref = subprocess.run([str(mad.binary), "refresh", "Edited.mad", "--param", "minimum=5", "--json"],
                         cwd=str(iso_a3), env=env_a3, input="", capture_output=True, text=True, timeout=180)
    res_b = subprocess.run([str(mad.binary), "result", "Edited.mad", "--json", "--param", "minimum=5"],
                           cwd=str(iso_a3), env=env_a3, input="", capture_output=True, text=True, timeout=180)
    payload_b = d3b.run_json(res_b)
    rows_b = payload_b.get("rows") or []
    rows_b_ids = [int(row[1]) if isinstance(row[1], str) else row[1] for row in rows_b]
    le5_rows = [r for r in ROWS if r[0] <= 5]
    check("A3 isolated fresh execution of the edited predicate gives the five-row control B",
          ref.returncode == 0 and res_b.returncode == 0
          and rows_b == expected_plain_machine_rows(le5_rows)
          and rows_b_ids == [1, 2, 3, 4, 5] and payload_b.get("rowCount") == 5,
          {"refresh": ref.returncode, "rc": res_b.returncode, "ids": rows_b_ids,
           "rows": rows_b[:5], "err": ref.stderr[:300]})
    check("A3 original document bytes are unchanged by applying an edit to a new path",
          sha256_file(f.doc) == original_doc_sha, original_doc_sha)

    # Known-answer handle binding: a handle bound to minimum=2 must refuse a
    # minimum=5 request and never return the five-row <=5 control result.
    _, facts_a, _ = facts_for_doc(harness, f, f.doc, TC_A, "a3-param")
    pub_a = derived_publication(
        f, facts_a, TC_A,
        binding={"parameterDeclarationDigest": f.genuine_parameter_digest,
                 "normalizedParameterValues": {"minimum": 2}})
    expected_a_rows = expected_plain_machine_rows([r for r in ROWS if r[0] >= 2])
    proc_ok, report_ok = f.run_harness(
        harness, pub_a["spec"], f.case / "a3-param-ok.json",
        ["result", f.doc.name, "--json", "--param", "minimum=2"])
    ok_payload = json.loads(proc_ok.stdout or "{}")
    check("A3 matching parameter binding reads the five-row original A rows",
          proc_ok.returncode == 0 and ok_payload.get("rows") == expected_a_rows
          and [int(row[1]) for row in ok_payload.get("rows", [])] == [2, 3, 4, 5, 9007199254740993],
          {"rc": proc_ok.returncode, "payload": ok_payload})
    proc_changed, report_changed = f.run_harness(
        harness, pub_a["spec"], f.case / "a3-param-changed.json",
        ["result", f.doc.name, "--json", "--param", "minimum=5"])
    changed_payload = json.loads(proc_changed.stdout or "{}")
    check("A3 fresh request with changed runtime value refuses and never executes the B control",
          proc_changed.returncode == 4 and changed_payload.get("ok") is False
          and changed_payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in changed_payload,
          {"rc": proc_changed.returncode, "payload": changed_payload})
    sentinel_a3 = f.case / "a3-sentinel.csv"
    sentinel_a3.write_bytes(SENTINEL)
    serve_report_a3 = f.case / "a3-serve.json"
    with ServeHarnessSession(f, harness, pub_a["spec"], serve_report_a3) as serve:
        opened = serve.request("open", {"path": str(f.doc), "params": {"minimum": 2}})
        handle = (opened.get("result") or {}).get("handle")
        baseline = serve.node_result(handle, exact=True)
        generation = (baseline.get("result") or {}).get("generation")
        bad_rows = serve.request("node-result", {"handle": handle, "params": {"minimum": 5},
                                                 "exact": True})
        bad_summary = serve.request("node-result", {"handle": handle, "params": {"minimum": 5},
                                                    "summary": True})
        bad_export = serve.request("export", {"handle": handle, "format": "csv",
                                              "generation": generation, "params": {"minimum": 5},
                                              "path": "a3-sentinel.csv"})
        good_rows = serve.request("node-result", {"handle": handle, "params": {"minimum": 2},
                                                  "exact": True})
        closed = serve.request("close", {"handle": handle})
        shutdown = serve.request("shutdown", {})
    check("A3 serve handle bound to minimum=2 baseline returns exact A rows",
          opened.get("ok") is True and baseline.get("ok") is True
          and (baseline.get("result") or {}).get("rows") == expected_a_rows,
          {"open": opened, "baseline": baseline})
    check("A3 handle-bound changed minimum=5 refuses summary, rows and export without B substitution",
          bad_rows.get("ok") is False and bad_rows.get("error", {}).get("code") == 4
          and "result" not in bad_rows
          and bad_summary.get("ok") is False and "result" not in bad_summary
          and bad_export.get("ok") is False and "result" not in bad_export
          and sentinel_a3.read_bytes() == SENTINEL and not export_debris(f),
          {"rows": bad_rows, "summary": bad_summary, "export": bad_export})
    check("A3 corrected minimum=2 request still works on the same handle",
          good_rows.get("ok") is True
          and (good_rows.get("result") or {}).get("rows") == expected_a_rows
          and (good_rows.get("result") or {}).get("generation") == generation,
          good_rows)
    check("A3 serve close and shutdown succeed",
          closed.get("ok") is True and shutdown.get("ok") is True,
          {"close": closed, "shutdown": shutdown})
    check_public_clean("A3 CLI/serve outputs", f, [
        emit.stdout, emit.stderr, applied.stdout, applied.stderr,
        reopened_emit.stdout, reopened_emit.stderr, query_before_refresh.stdout,
        ref.stdout, ref.stderr, res_b.stdout, res_b.stderr,
        proc_ok.stdout, proc_ok.stderr, proc_changed.stdout, proc_changed.stderr,
    ])

    # A4: Save As to another directory where the same relative SQLite filename
    # resolves a distinct known dataset.
    f4 = Fixture(mad, work, "A4-source-plain")
    _, facts4_absolute, _ = facts_for_doc(harness, f4, f4.doc, TC_A, "a4-abs")
    rel_template = work / "A4-relative-template" / "Doc.mad"
    rel_template.parent.mkdir(parents=True)
    rel_proc, rel_report = relativize_document(harness, f4, f4.doc, rel_template,
                                               "ledger.sqlite3")
    check("A4 relative-source test input is written by the test-only document helper",
          rel_proc.returncode == 0 and rel_report.get("ok") is True
          and rel_report.get("credentialCount") == 1 and rel_template.is_file(),
          {"rc": rel_proc.returncode, "report": rel_report, "stderr": rel_proc.stderr[:300]})
    shutil.copyfile(rel_template, f4.doc)
    rel_refresh = f4.run(["refresh", f4.doc.name, "--json"])
    check("A4 relative-source document refreshes against its sibling SQLite file",
          rel_refresh.returncode == 0, {"rc": rel_refresh.returncode,
                                        "out": rel_refresh.stdout[:300],
                                        "err": rel_refresh.stderr[:200]})
    f4._locate_cache()
    f4._read_genuine_entries()
    _, facts4_a, _ = facts_for_doc(harness, f4, f4.doc, TC_A, "a4-a")
    check("A4 stored relative source path is distinguishable from the absolute-source document",
          facts4_a.get("sourceDescriptorDigests") != facts4_absolute.get("sourceDescriptorDigests")
          and facts4_a.get("sourceDrivers") == facts4_absolute.get("sourceDrivers") == ["sqlite3"],
          {"absolute": facts4_absolute.get("sourceDescriptorDigests"),
           "relative": facts4_a.get("sourceDescriptorDigests")})
    original_doc_bytes = f4.doc.read_bytes()
    original_csv_file = f4.case / "a4-original.csv"
    original_cached_csv = run_bytes(
        f4, ["export", f4.doc.name, "--cached", "--format", "csv", "--out", str(original_csv_file)])
    dest = work / "A4-destination"
    dest.mkdir(parents=True)
    dest_rows = [
        (10, "Destination", "beta-one", 1, "10.00", "d1"),
        (11, "Destination", "beta-two", 2, "20.50", "d2"),
    ]
    dest_db = dest / "ledger.sqlite3"
    con = sqlite3.connect(dest_db)
    con.executescript(PLAIN_SCHEMA)
    con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", dest_rows)
    con.commit()
    con.close()
    shutil.copyfile(f4.doc, dest / "Doc.mad")
    before_refresh_files = sorted(p.name for p in dest.iterdir())
    check("A4 destination starts with no inherited cache, receipt or result",
          before_refresh_files == ["Doc.mad", "ledger.sqlite3"], before_refresh_files)
    _, facts4_b, _ = facts_for_doc(harness, f4, dest / "Doc.mad", TC_A, "a4-b")
    check("A4 same relative SQLite filename resolves to a different effective source context",
          facts4_a.get("sourceContextDigest") != facts4_b.get("sourceContextDigest")
          and facts4_a.get("sourceDescriptorDigests") != facts4_b.get("sourceDescriptorDigests")
          and facts4_a.get("sourceDrivers") == facts4_b.get("sourceDrivers") == ["sqlite3"]
          and facts4_a.get("documentRevision") == facts4_b.get("documentRevision")
          and (facts4_a.get("derivedSources") or [{}])[0].get("identityDigest")
          != (facts4_b.get("derivedSources") or [{}])[0].get("identityDigest"),
          {"a": facts4_a, "b": facts4_b})
    home_dest = dest / "home"
    env_dest = mad.env(home_dest)
    no_result = subprocess.run([str(mad.binary), "result", "Doc.mad", "--json"],
                               cwd=str(dest), env=env_dest, input="", capture_output=True,
                               text=True, timeout=180)
    no_result_payload = d3b.run_json(no_result)
    check("A4 destination result before explicit refresh has no inherited current rows",
          no_result.returncode != 0 and no_result_payload.get("ok") is False
          and "rows" not in no_result_payload,
          {"rc": no_result.returncode, "payload": no_result_payload})
    dest_refresh = subprocess.run([str(mad.binary), "refresh", "Doc.mad", "--json"],
                                  cwd=str(dest), env=env_dest, input="", capture_output=True,
                                  text=True, timeout=180)
    dest_result = subprocess.run([str(mad.binary), "result", "Doc.mad", "--json"],
                                 cwd=str(dest), env=env_dest, input="", capture_output=True,
                                 text=True, timeout=180)
    dest_payload = d3b.run_json(dest_result)
    dest_expected = expected_plain_machine_rows(dest_rows)
    check("A4 explicit refresh resolves the destination dataset and returns exact B rows",
          dest_refresh.returncode == 0 and dest_result.returncode == 0
          and dest_payload.get("rows") == dest_expected
          and [int(row[1]) for row in dest_payload.get("rows", [])] == [10, 11],
          {"refresh": dest_refresh.returncode, "rc": dest_result.returncode,
           "payload": dest_payload, "expected": dest_expected})
    # Original report and its legacy publication remain usable offline.
    original_source = f4.source
    backup_source = f4.case / "ledger.offline"
    original_source.rename(backup_source)
    original_offline_file = f4.case / "a4-original-offline.csv"
    try:
        original_offline = run_bytes(
            f4, ["export", f4.doc.name, "--cached", "--format", "csv",
                 "--out", str(original_offline_file)])
    finally:
        backup_source.rename(original_source)
    check("A4 original report and publication remain usable offline unchanged",
          original_cached_csv.returncode == 0
          and original_offline.returncode == 0
          and original_offline_file.is_file()
          and original_offline_file.read_bytes() == original_csv_file.read_bytes()
          and f4.doc.read_bytes() == original_doc_bytes,
          {"cached_rc": original_offline.returncode,
           "present": original_offline_file.is_file()})
    dest_csv = dest / "destination.csv"
    dest_csv_proc = subprocess.run(
        [str(mad.binary), "export", "Doc.mad", "--cached", "--format", "csv",
         "--out", str(dest_csv)], cwd=str(dest), env=env_dest, input=b"",
        capture_output=True, timeout=180)
    check("A4 explicit destination export matches exact B CSV bytes",
          dest_csv_proc.returncode == 0 and dest_csv.is_file()
          and dest_csv.read_bytes() == expected_csv_bytes(
              PLAIN_KEYS, expected_plain_machine_rows(dest_rows)),
          {"rc": dest_csv_proc.returncode, "present": dest_csv.is_file()})
    check_public_clean("A4 CLI outputs", dest, [
        no_result.stdout, no_result.stderr, dest_refresh.stdout, dest_refresh.stderr,
        dest_result.stdout, dest_result.stderr,
    ], extra_paths=[dest / "Doc.mad", dest_csv])

    # A5: change an upstream link while retaining a compatible-looking root schema.
    f5 = Fixture(mad, work, "A5-composed", composed=True)
    _, facts5_a, _ = facts_for_doc(harness, f5, f5.doc, TC_A, "a5-original")
    desc5_a = json.loads(f5.run(["describe", f5.doc.name, "--json"]).stdout)
    manifest = json.loads((f5.case / "compose.json").read_text(encoding="utf-8"))
    for node in manifest.get("nodes", []):
        if node.get("name") == "joined":
            node["kind"] = "inner"
    changed_manifest = f5.case / "compose-changed.json"
    changed_manifest.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    compose_check = f5.run(["compose", "check", "compose-changed.json", "--json"])
    compose_build = f5.run(["compose", "build", "compose-changed.json",
                            "--out", "ComposedChanged.mad", "--json"])
    changed_doc = f5.case / "ComposedChanged.mad"
    changed_doc_sha_before = sha256_file(changed_doc) if changed_doc.is_file() else ""
    check("A5 changed upstream link composes with the same root schema",
          compose_check.returncode == 0 and compose_build.returncode == 0 and changed_doc.is_file(),
          {"check": compose_check.stdout[:300], "build": compose_build.stdout[:300],
           "err": compose_build.stderr[:300]})
    desc5_b = json.loads(f5.run(["describe", "ComposedChanged.mad", "--json"]).stdout)
    _, facts5_b, _ = facts_for_doc(harness, f5, changed_doc, TC_A, "a5-changed")
    check("A5 compatible-looking root schema still has the same required node plan",
          desc5_a.get("outputKeys") == desc5_b.get("outputKeys")
          and [c.get("type") for c in desc5_a.get("columns", [])]
          == [c.get("type") for c in desc5_b.get("columns", [])]
          and facts5_a.get("requiredNodeIdentifiers") == facts5_b.get("requiredNodeIdentifiers")
          and len(facts5_a.get("requiredNodeIdentifiers") or []) == 4,
          {"root_a": desc5_a.get("outputKeys"), "root_b": desc5_b.get("outputKeys"),
           "nodes_a": facts5_a.get("requiredNodeIdentifiers"),
           "nodes_b": facts5_b.get("requiredNodeIdentifiers")})
    check("A5 upstream link change changes the execution definition digest",
          facts5_a.get("definitionDigest") != facts5_b.get("definitionDigest")
          and len(facts5_a.get("definitionDigest") or "") == 64,
          {"a": facts5_a.get("definitionDigest"), "b": facts5_b.get("definitionDigest")})

    pub5_a = derived_publication(f5, facts5_a, TC_A)
    proc5_ok, rep5_ok = f5.run_harness(
        harness, pub5_a["spec"], f5.case / "a5-original-root.json",
        ["result", f5.doc.name, "--root", "--json"])
    payload5_ok = json.loads(proc5_ok.stdout or "{}")
    expected_root_rows = [list(r) for r in d3b.COMPOSED_ROLES["joined"]["rows"]]
    check("A5 original composed publication delivers the four-row joined result",
          proc5_ok.returncode == 0 and payload5_ok.get("rows") == expected_root_rows
          and payload5_ok.get("rowCount") == 4,
          {"rc": proc5_ok.returncode, "payload": payload5_ok})
    snapshot_f5 = cache_snapshot(f5.cache)
    staging_snapshot = {
        p.name: {"sha256": sha256_file(p), "inode": p.stat().st_ino,
                 "mtime_ns": p.stat().st_mtime_ns}
        for p in pub5_a["staging"].iterdir() if p.is_file()
    }
    changed_spec = json.loads(Path(pub5_a["spec"]).read_text(encoding="utf-8"))
    changed_spec["document"] = str(changed_doc.resolve())
    changed_spec["documentSha256"] = sha256_file(changed_doc)
    changed_spec_path = f5.case / "a5-changed-spec.json"
    changed_spec_path.write_text(json.dumps(changed_spec), encoding="utf-8")
    proc5_bad, rep5_bad = f5.run_harness(
        harness, changed_spec_path, f5.case / "a5-changed-refusal.json",
        ["result", "ComposedChanged.mad", "--root", "--summary", "--json"])
    payload5_bad = d3b.run_json(proc5_bad)
    err5 = open_error(rep5_bad)
    check("A5 healthy original sibling/node receipt does not authorize the changed upstream link",
          proc5_bad.returncode == 4 and payload5_bad.get("ok") is False
          and payload5_bad.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in payload5_bad
          and err5.get("category") == "definition_incompatible"
          and err5.get("reason") == "execution_definition_mismatch",
          {"rc": proc5_bad.returncode, "payload": payload5_bad, "error": err5})
    check("A5 refused changed link leaves original publication and document untouched",
          cache_snapshot(f5.cache) == snapshot_f5
          and staging_snapshot == {
              p.name: {"sha256": sha256_file(p), "inode": p.stat().st_ino,
                       "mtime_ns": p.stat().st_mtime_ns}
              for p in pub5_a["staging"].iterdir() if p.is_file()
          }
          and sha256_file(changed_doc) == changed_doc_sha_before,
          {"cache": cache_snapshot(f5.cache), "before": snapshot_f5,
           "staging": staging_snapshot, "changed_doc_sha": changed_doc_sha_before})

    # Real fresh execution of the changed composed definition in an isolated copy.
    iso_a5 = work / "A5-isolated-changed"
    iso_a5.mkdir(parents=True)
    for name in ("ComposedChanged.mad", "invoices.mad", "rates.mad", "inventory.mad",
                 "invoices.sqlite3", "rates.sqlite3", "inventory.sqlite3"):
        shutil.copyfile(f5.case / name, iso_a5 / name)
    env_a5 = mad.env(iso_a5 / "home")
    changed_refresh = subprocess.run([str(mad.binary), "refresh", "ComposedChanged.mad", "--json"],
                                     cwd=str(iso_a5), env=env_a5, input="",
                                     capture_output=True, text=True, timeout=180)
    changed_result = subprocess.run([str(mad.binary), "result", "ComposedChanged.mad",
                                     "--root", "--json"], cwd=str(iso_a5), env=env_a5,
                                    input="", capture_output=True, text=True, timeout=180)
    changed_payload = d3b.run_json(changed_result)
    expected_inner = [list(r) for r in d3b.COMPOSED_ROLES["joined"]["rows"][:3]]
    check("A5 real fresh execution of the changed inner link yields the dependent three-row result",
          changed_refresh.returncode == 0 and changed_result.returncode == 0
          and changed_payload.get("rows") == expected_inner
          and changed_payload.get("rowCount") == 3,
          {"refresh": changed_refresh.returncode, "rc": changed_result.returncode,
           "payload": changed_payload, "expected": expected_inner})
    check_public_clean("A5 CLI outputs", f5, [
        proc5_ok.stdout, proc5_ok.stderr, proc5_bad.stdout, proc5_bad.stderr,
        changed_refresh.stdout, changed_refresh.stderr,
        changed_result.stdout, changed_result.stderr,
    ])


# ---------------------------------------------------------------------------
# B1 presentation-only revision reuse on the internal v3 path
# ---------------------------------------------------------------------------

def section_b1_presentation_reuse(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    f = Fixture(mad, work, "B1")
    _, facts_before, _ = facts_for_doc(harness, f, f.doc, TC_A, "b1-before")
    pub = derived_publication(f, facts_before, TC_A)
    expected_rows = expected_plain_machine_rows()
    expected_csv = expected_csv_bytes(PLAIN_KEYS, expected_rows)
    doc_sha_before = sha256_file(f.doc)
    receipt_before = dict(pub["receipt"])

    summary_proc, summary_report = f.run_harness(
        harness, pub["spec"], f.case / "b1-summary-before.json",
        ["result", f.doc.name, "--summary", "--json"])
    rows_proc, rows_report = f.run_harness(
        harness, pub["spec"], f.case / "b1-rows-before.json",
        ["result", f.doc.name, "--json"])
    rows_payload = json.loads(rows_proc.stdout or "{}")
    check("B1 matching engine-derived facts selection returns summary and exact rows",
          summary_proc.returncode == 0 and rows_proc.returncode == 0
          and rows_payload.get("rows") == expected_rows
          and rows_payload.get("generation") == pub["receipt"]["generation"]
          and rows_payload.get("rowCount") == 6,
          {"summary": summary_proc.returncode, "rows": rows_payload})
    check_public_clean("B1 initial selection output", f, [
        summary_proc.stdout, summary_proc.stderr, rows_proc.stdout, rows_proc.stderr])

    # Snapshot protected publication files after provisioning.
    cache_before = cache_snapshot(f.cache)
    generation_files = [f.cache / "generation.json",
                        f.cache / pub["receipt"]["rowFile"],
                        f.cache / pub["receipt"]["columnMapFile"]]

    layout = f.run(["layout", "emit", f.doc.name, "--out", "layout.json", "--json"])
    layout_model = json.loads((f.case / "layout.json").read_text(encoding="utf-8"))
    static_label = next((element for element in layout_model.get("elements", [])
                         if element.get("kind") == "static-label"), None)
    label_id = static_label.get("id") if static_label else None
    check("B1 layout model exposes a presentation-only static label target",
          layout.returncode == 0 and label_id is not None,
          {"rc": layout.returncode, "layout": layout_model.get("elements", [])[:2]})

    sentinel = f.case / "b1-sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    serve_report_path = f.case / "b1-serve.json"
    serve_spec = fresh_selection_spec(pub, f.doc, f.case / "b1-serve.spec.json")
    with ServeHarnessSession(f, harness, serve_spec, serve_report_path) as serve:
        opened = serve.request("open", {"path": str(f.doc)})
        handle = (opened.get("result") or {}).get("handle")
        baseline = serve.node_result(handle, exact=True)
        generation_a = (baseline.get("result") or {}).get("generation")
        edited = serve.request("set-element-content", {
            "handle": handle, "element": label_id,
            "content": {"text": "Changed presentation title"}})
        wrote = serve.request("write", {"handle": handle, "out": str(f.doc)})
        retired_summary = serve.node_result(handle, summary=True)
        retired_rows = serve.node_result(handle, exact=True)
        retired_export = serve.request("export", {
            "handle": handle, "format": "csv", "generation": generation_a,
            "path": "b1-sentinel.csv"})
        closed = serve.request("close", {"handle": handle})
        shutdown = serve.request("shutdown", {})
    write_result = wrote.get("result") or {}
    check("B1 supported presentation-only edit and same-path write persist new archive bytes",
          opened.get("ok") is True and baseline.get("ok") is True
          and (baseline.get("result") or {}).get("rows") == expected_rows
          and edited.get("ok") is True and wrote.get("ok") is True
          and write_result.get("promoted") is False
          and sha256_file(f.doc) != doc_sha_before,
          {"open": opened, "edited": edited, "write": wrote})
    check("B1 old session selection retires explicitly on write (summary, rows, export refuse)",
          retired_summary.get("ok") is False and retired_summary.get("error", {}).get("code") == 4
          and "result" not in retired_summary
          and retired_rows.get("ok") is False and retired_rows.get("error", {}).get("code") == 4
          and "result" not in retired_rows
          and retired_export.get("ok") is False and retired_export.get("error", {}).get("code") == 4
          and "result" not in retired_export and sentinel.read_bytes() == SENTINEL
          and not export_debris(f) and closed.get("ok") is True and shutdown.get("ok") is True,
          {"summary": retired_summary, "rows": retired_rows, "export": retired_export,
           "close": closed, "shutdown": shutdown})
    check("B1 presentation-only write never restamps or rewrites the committed v3 publication",
          cache_snapshot(f.cache) == cache_before,
          {"after": cache_snapshot(f.cache), "before": cache_before})
    check("B1 committed receipt publication/generation/execution times unchanged",
          sha256_file(generation_files[0]) == cache_before["generation.json"]["sha256"]
          and json.loads((f.cache / "generation.json").read_text(encoding="utf-8")).get("publicationId")
          == receipt_before["publicationId"],
          {"receipt": receipt_before})

    _, facts_after, _ = facts_for_doc(harness, f, f.doc, TC_A, "b1-after")
    check("B1 presentation-only edit changes saved revision but not engine execution facts",
          facts_after.get("documentRevision") != facts_before.get("documentRevision")
          and facts_after.get("definitionDigest") == facts_before.get("definitionDigest")
          and facts_after.get("sourceContextDigest") == facts_before.get("sourceContextDigest")
          and facts_after.get("parameterDeclarationDigest") == facts_before.get("parameterDeclarationDigest"),
          {"before": facts_before, "after": facts_after})

    fresh_spec = fresh_selection_spec(pub, f.doc, f.case / "b1-fresh.spec.json")
    fresh_sum_proc, fresh_sum_report = f.run_harness(
        harness, fresh_spec, f.case / "b1-fresh-summary.json",
        ["result", f.doc.name, "--summary", "--json"])
    fresh_rows_proc, fresh_rows_report = f.run_harness(
        harness, fresh_spec, f.case / "b1-fresh-rows.json",
        ["result", f.doc.name, "--json"])
    fresh_export_proc, fresh_export_report = f.run_harness(
        harness, fresh_spec, f.case / "b1-fresh-export.json",
        ["export", f.doc.name, "--cached", "--format", "csv",
         "--out", str(f.case / "b1-fresh.csv")])
    fresh_rows = json.loads(fresh_rows_proc.stdout or "{}")
    fresh_handle = (fresh_rows_report.get("handles") or [{}])[0]
    fresh_summary = json.loads(fresh_sum_proc.stdout or "{}")
    check("B1 fresh trusted selection with independent equivalence reuses A with revision warning",
          fresh_sum_proc.returncode == 0 and fresh_rows_proc.returncode == 0
          and fresh_sum_report.get("openAttempts") == [{"opened": True}]
          and "presentation_only_revision_difference" in (fresh_handle.get("warnings") or [])
          and fresh_summary.get("generation") == receipt_before["generation"]
          and fresh_rows.get("rows") == expected_rows
          and fresh_rows.get("generation") == receipt_before["generation"],
          {"summary_rc": fresh_sum_proc.returncode, "rows": fresh_rows,
           "report": fresh_rows_report})
    check("B1 fresh selection preserves execution/publication identity and times",
          fresh_handle.get("publicationId") == receipt_before["publicationId"]
          and fresh_handle.get("generation") == receipt_before["generation"]
          and fresh_handle.get("publishedAt") == receipt_before["publishedAt"]
          and fresh_handle.get("executedAt") == receipt_before["execution"]["executedAt"]
          and fresh_handle.get("executedAt") != fresh_handle.get("publishedAt"),
          fresh_handle)
    fresh_csv = f.case / "b1-fresh.csv"
    check("B1 fresh selection compiled export matches independent CSV",
          fresh_export_proc.returncode == 0 and fresh_csv.is_file()
          and fresh_csv.read_bytes() == expected_csv,
          {"rc": fresh_export_proc.returncode, "err": fresh_export_proc.stderr[:300]})
    check("B1 receipt, map, row bytes/inodes/times stay unchanged after fresh selection",
          cache_snapshot(f.cache) == cache_before,
          {"after": cache_snapshot(f.cache), "before": cache_before})
    check_public_clean("B1 fresh selection output", f, [
        fresh_sum_proc.stdout, fresh_sum_proc.stderr,
        fresh_rows_proc.stdout, fresh_rows_proc.stderr,
        fresh_export_proc.stdout, fresh_export_proc.stderr,
    ], extra_paths=[fresh_csv])


# ---------------------------------------------------------------------------
# B2 changed definition with equal shape and count
# ---------------------------------------------------------------------------

def section_b2_changed_definition(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    ge2_rows = [r for r in ROWS if r[0] >= 2]
    le5_rows = [r for r in ROWS if r[0] <= 5]
    f = filtered_fixture(mad, work, "B2-ge2", "WHERE l.entry_id >= 2", ge2_rows)
    _, facts_a, _ = facts_for_doc(harness, f, f.doc, TC_A, "b2-a")
    pub_a = derived_publication(f, facts_a, TC_A)
    expected_a = expected_plain_machine_rows(ge2_rows)
    expected_b = expected_plain_machine_rows(le5_rows)
    expected_b_csv = expected_csv_bytes(PLAIN_KEYS, expected_b)
    check("B2 changed-definition controls have same column shape and equal five-row count",
          len(expected_a) == len(expected_b) == 5
          and [r[1] for r in expected_a] == [2, 3, 4, 5, "9007199254740993"]
          and [r[1] for r in expected_b] == [1, 2, 3, 4, 5]
          and expected_a != expected_b,
          {"a": expected_a, "b": expected_b})

    proc_a, report_a = f.run_harness(
        harness, pub_a["spec"], f.case / "b2-a.json",
        ["result", f.doc.name, "--json"])
    payload_a = json.loads(proc_a.stdout or "{}")
    check("B2 baseline publication A delivers exact filtered rows",
          proc_a.returncode == 0 and payload_a.get("rows") == expected_a,
          {"rc": proc_a.returncode, "payload": payload_a})
    cache_before = cache_snapshot(f.cache)
    doc_sha_before = sha256_file(f.doc)

    serve_report_path = f.case / "b2-serve.json"
    serve_spec = fresh_selection_spec(pub_a, f.doc, f.case / "b2-serve.spec.json")
    with ServeHarnessSession(f, harness, serve_spec, serve_report_path) as serve:
        opened = serve.request("open", {"path": str(f.doc)})
        handle = (opened.get("result") or {}).get("handle")
        baseline = serve.node_result(handle, exact=True)
        query_model = serve.request("query-model", {"handle": handle})
        model = query_model.get("result") or {}
        predicate_id = (model.get("predicates") or [{}])[0].get("id")
        entry_field_id = None
        for table in model.get("tables") or []:
            for field in table.get("fields") or []:
                if field.get("name") == "entry_id":
                    entry_field_id = field.get("id")
                    break
        removed = serve.request("remove-predicate", {"handle": handle, "predicate": predicate_id})
        added = serve.request("add-predicate", {
            "handle": handle, "leftField": entry_field_id, "operator": 5, "value": "5"})
        wrote = serve.request("write", {"handle": handle, "out": str(f.doc)})
        retired_summary = serve.node_result(handle, summary=True)
        retired_rows = serve.node_result(handle, exact=True)
        closed = serve.request("close", {"handle": handle})
        shutdown = serve.request("shutdown", {})
    check("B2 supported classic predicate edit persists through same-path write",
          opened.get("ok") is True and baseline.get("ok") is True
          and (baseline.get("result") or {}).get("rows") == expected_a
          and predicate_id is not None and entry_field_id is not None
          and removed.get("ok") is True and added.get("ok") is True
          and wrote.get("ok") is True
          and sha256_file(f.doc) != doc_sha_before,
          {"open": opened, "query": query_model, "remove": removed, "add": added,
           "write": wrote})
    check("B2 old handle retires after definition edit (no stale summary or rows)",
          retired_summary.get("ok") is False and "result" not in retired_summary
          and retired_rows.get("ok") is False and "result" not in retired_rows
          and closed.get("ok") is True and shutdown.get("ok") is True,
          {"summary": retired_summary, "rows": retired_rows})
    query_after = json.loads(f.run(["query", f.doc.name, "--json"]).stdout)
    sql_after = query_after.get("sql") or ""
    check("B2 persisted classic query compiler sees the changed filter",
          "entry_id" in sql_after and "<= 5" in sql_after and ">= 2" not in sql_after,
          {"sql": sql_after})
    check("B2 changed-definition write leaves the original v3 publication files untouched",
          cache_snapshot(f.cache) == cache_before,
          {"after": cache_snapshot(f.cache), "before": cache_before})

    fresh_spec = fresh_selection_spec(pub_a, f.doc, f.case / "b2-fresh.spec.json")
    refusal_proc, refusal_report = f.run_harness(
        harness, fresh_spec, f.case / "b2-refusal.json",
        ["result", f.doc.name, "--summary", "--json"])
    refusal_payload = json.loads(refusal_proc.stdout or "{}")
    err = open_error(refusal_report)
    check("B2 changed definition with same shape/count refuses summary before output",
          refusal_proc.returncode == 4 and refusal_payload.get("ok") is False
          and refusal_payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in refusal_payload and "rowCount" not in refusal_payload
          and err.get("category") == "definition_incompatible"
          and err.get("reason") == "execution_definition_mismatch",
          {"rc": refusal_proc.returncode, "payload": refusal_payload, "error": err})
    sentinel = f.case / "b2-sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    rows_proc, rows_report = f.run_harness(
        harness, fresh_spec, f.case / "b2-refusal-rows.json",
        ["result", f.doc.name, "--json"])
    export_proc, export_report = f.run_harness(
        harness, fresh_spec, f.case / "b2-refusal-export.json",
        ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(sentinel)])
    rows_refusal = json.loads(rows_proc.stdout or "{}")
    check("B2 changed definition refuses rows and export, preserving sentinel and no debris",
          rows_proc.returncode == 4 and rows_refusal.get("ok") is False
          and "rows" not in rows_refusal
          and export_proc.returncode == 4 and sentinel.read_bytes() == SENTINEL
          and not export_debris(f),
          {"rows": rows_refusal, "export": (export_proc.returncode, export_proc.stdout[:200])})
    check("B2 refusal leaves new document bytes, receipt/map/row files untouched",
          cache_snapshot(f.cache) == cache_before, cache_snapshot(f.cache))

    # Real fresh execution of the edited definition in an isolated control copy.
    iso = work / "B2-isolated-edited"
    iso.mkdir(parents=True)
    shutil.copyfile(f.doc, iso / "Doc.mad")
    shutil.copyfile(f.source, iso / "ledger.sqlite3")
    env_iso = mad.env(iso / "home")
    ref = subprocess.run([str(mad.binary), "refresh", "Doc.mad", "--json"],
                         cwd=str(iso), env=env_iso, input="", capture_output=True,
                         text=True, timeout=180)
    result_b = subprocess.run([str(mad.binary), "result", "Doc.mad", "--json"],
                              cwd=str(iso), env=env_iso, input="", capture_output=True,
                              text=True, timeout=180)
    payload_b = d3b.run_json(result_b)
    csv_b_path = iso / "b.csv"
    csv_b = subprocess.run([str(mad.binary), "export", "Doc.mad", "--cached",
                            "--format", "csv", "--out", str(csv_b_path)],
                           cwd=str(iso), env=env_iso, input=b"", capture_output=True,
                           timeout=180)
    check("B2 isolated fresh execution returns B rows and CSV, not old A",
          ref.returncode == 0 and result_b.returncode == 0
          and payload_b.get("rows") == expected_b and payload_b.get("rowCount") == 5
          and csv_b.returncode == 0 and csv_b_path.is_file()
          and csv_b_path.read_bytes() == expected_b_csv
          and payload_b.get("rows") != expected_a,
          {"refresh": ref.returncode, "rc": result_b.returncode,
           "rows": payload_b.get("rows"), "csv_rc": csv_b.returncode})
    check_public_clean("B2 CLI outputs", f, [
        proc_a.stdout, proc_a.stderr, refusal_proc.stdout, refusal_proc.stderr,
        rows_proc.stdout, rows_proc.stderr, export_proc.stdout, export_proc.stderr,
        ref.stdout, ref.stderr, result_b.stdout, result_b.stderr,
    ], extra_paths=[sentinel, csv_b_path])


# ---------------------------------------------------------------------------
# B3 context/source mismatches, unavailable evidence and corruption
# ---------------------------------------------------------------------------

def section_b3_context_sources(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    f = Fixture(mad, work, "B3")
    _, facts_a, _ = facts_for_doc(harness, f, f.doc, TC_A, "b3-a")
    _, facts_b, _ = facts_for_doc(harness, f, f.doc, TC_B, "b3-b")
    check("B3 trusted profiles inject distinct tokens while observed engine facts stay identical",
          facts_a.get("definitionDigest") == facts_b.get("definitionDigest")
          and facts_a.get("sourceContextDigest") == facts_b.get("sourceContextDigest")
          and facts_a.get("sourceDescriptorDigests") == facts_b.get("sourceDescriptorDigests")
          and facts_a.get("documentRevision") == facts_b.get("documentRevision")
          and (facts_a.get("derivedSources") or [{}])[0].get("identityKeyId") == CTX_KEY_A
          and (facts_b.get("derivedSources") or [{}])[0].get("identityKeyId") == CTX_KEY_B
          and (facts_a.get("derivedSources") or [{}])[0].get("identityDigest")
          != (facts_b.get("derivedSources") or [{}])[0].get("identityDigest")
          and "definitionDigest" in (facts_a.get("observedFacts") or "")
          and "sourceContextDigest" in (facts_a.get("observedFacts") or "")
          and "documentRevision" in (facts_a.get("observedFacts") or "")
          and "trustedContext" in (facts_a.get("injectedFacts") or "")
          and facts_a.get("observedSessionOverride") is False,
          {"a": facts_a, "b": facts_b})
    pub = derived_publication(f, facts_a, TC_A)

    # Make the source unavailable: any provider contact, credential prompt,
    # silent refresh or recreation would be visible.
    source = f.source
    backup = f.case / "ledger.offline"
    source.rename(backup)
    try:
        # Provision through a harness read to have the cache populated first.
        base_proc, base_rep = f.run_harness(
            harness, pub["spec"], f.case / "b3-base-read.json",
            ["result", f.doc.name, "--summary", "--json"])
        check("B3 offline baseline summary works without contacting the missing source",
              base_proc.returncode == 0, {"rc": base_proc.returncode, "out": base_proc.stdout[:200]})
        cache_before = cache_snapshot(f.cache)
        doc_before = f.doc.read_bytes()

        def variant_spec(tag, trusted_context=None, evidence_extra=None):
            spec = json.loads(Path(pub["spec"]).read_text(encoding="utf-8"))
            spec.pop("provision", None)
            if trusted_context is not None:
                spec["trustedContext"] = trusted_context
            if evidence_extra:
                spec.setdefault("evidence", {}).update(evidence_extra)
            path = f.case / f"b3-{tag}-spec.json"
            path.write_text(json.dumps(spec), encoding="utf-8")
            return path

        def expect_refusal(tag, category, reason, code=None, trusted_context=None,
                           evidence_extra=None, include_export=True):
            spec = variant_spec(tag, trusted_context, evidence_extra)
            report_path = f.case / f"b3-{tag}-report.json"
            proc, report = f.run_harness(
                harness, spec, report_path, ["result", f.doc.name, "--summary", "--json"])
            payload = d3b.run_json(proc)
            err = open_error(report)
            sentinel = f.case / f"b3-{tag}-sentinel.csv"
            sentinel.write_bytes(SENTINEL)
            export_proc, export_report = (None, {})
            if include_export:
                export_proc, export_report = f.run_harness(
                    harness, spec, f.case / f"b3-{tag}-export.json",
                    ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(sentinel)])
            api_error = (proc.returncode == 4 and payload.get("ok") is False
                         and payload.get("error", {}).get("code") == "E_GENERATION"
                         and "rows" not in payload and "rowCount" not in payload)
            category_ok = (err.get("category") == category if category is not None
                           else "category" not in err)
            reason_ok = err.get("reason") == reason
            if code is not None:
                category_ok = category_ok and err.get("code") == code
            export_ok = True
            if include_export:
                export_ok = (export_proc.returncode == 4 and sentinel.read_bytes() == SENTINEL
                             and not export_debris(f))
            check(f"B3 {tag} refuses with {category or 'unavailable evidence'}/{reason}",
                  api_error and category_ok and reason_ok and export_ok,
                  {"api": api_error, "category": category_ok, "reason": reason_ok,
                   "export": export_ok, "payload": payload, "error": err,
                   "export_rc": export_proc.returncode if export_proc else None})
            check(f"B3 {tag} leaves cache, document and source absence untouched",
                  cache_snapshot(f.cache) == cache_before and f.doc.read_bytes() == doc_before
                  and not source.exists(),
                  {"cache": cache_snapshot(f.cache), "source_exists": source.exists()})
            check_public_clean(f"B3 {tag} output", f, [
                proc.stdout, proc.stderr,
                export_proc.stdout if export_proc else "",
                export_proc.stderr if export_proc else "",
                report_path.read_text(encoding="utf-8") if report_path.exists() else "",
            ], extra_paths=[sentinel] if include_export else [])
            return err

        err_b = expect_refusal("profile-B", "context_incompatible", "context_key_mismatch",
                               trusted_context=TC_B)
        err_bind = expect_refusal("profile-binding-B", "context_incompatible",
                                  "context_binding_mismatch",
                                  trusted_context={"keyId": CTX_KEY_A,
                                                   "binding": CTX_BIND_B,
                                                   "sourceKey": SOURCE_KEY_A})
        err_src = expect_refusal("source-key-B", "inconsistent_metadata",
                                 "source_identity_mismatch",
                                 trusted_context={"keyId": CTX_KEY_A,
                                                  "binding": CTX_BIND_A,
                                                  "sourceKey": SOURCE_KEY_B})
        err_key = expect_refusal("profile-key-B", "context_incompatible",
                                 "context_key_mismatch",
                                 trusted_context={"keyId": CTX_KEY_B,
                                                  "binding": CTX_BIND_A,
                                                  "sourceKey": SOURCE_KEY_A})
        err_missing_src = expect_refusal("missing-sources", None, "sources_evidence_unavailable",
                                         code=5, evidence_extra={"expectedSources": None})
        err_missing_bind = expect_refusal(
            "missing-binding", None, "execution_context_binding_evidence_unavailable",
            code=5, evidence_extra={"executionContextBinding": None})
        bad_pub = f.build_publication(
            "same_count_damage",
            definition_digest=facts_a["definitionDigest"],
            sources=sources_recipe(facts_a),
            context_key=CTX_KEY_A, context_binding=CTX_BIND_A,
            derive_evidence=True, trusted_context=TC_A,
            options_overrides={"verificationDepth": "content-verified"})
        spec_corrupt = json.loads(Path(bad_pub["spec"]).read_text(encoding="utf-8"))
        # Use the already-populated offline cache's receipt for corruption refusal
        # (provisioning is test-only and leaves the original source absent).
        corrupt_spec_path = f.case / "b3-corruption-spec.json"
        corrupt_spec_path.write_text(json.dumps(spec_corrupt), encoding="utf-8")
        corrupt_proc, corrupt_report = f.run_harness(
            harness, corrupt_spec_path, f.case / "b3-corruption-report.json",
            ["result", f.doc.name, "--json"])
        corrupt_payload = d3b.run_json(corrupt_proc)
        corrupt_err = open_error(corrupt_report)
        check("B3 confirmed corruption is distinct from missing evidence and incompatible facts",
              corrupt_proc.returncode == 4 and corrupt_payload.get("ok") is False
              and "rows" not in corrupt_payload
              and corrupt_err.get("category") == "content_digest_mismatch"
              and corrupt_err.get("reason") == "row_file_digest_mismatch"
              and err_b.get("category") == "context_incompatible"
              and err_src.get("category") == "inconsistent_metadata"
              and "category" not in err_missing_src and err_missing_src.get("code") == 5
              and "category" not in err_missing_bind and err_missing_bind.get("code") == 5
              and len({None, err_b.get("category"), err_src.get("category"),
                       corrupt_err.get("category")}) == 4
              and not source.exists() and not export_debris(f),
              {"corrupt": corrupt_err, "profile_b": err_b, "source": err_src,
               "missing_src": err_missing_src, "missing_bind": err_missing_bind,
               "payload": corrupt_payload, "source_exists": source.exists()})
        check_public_clean("B3 corruption output", f, [
            corrupt_proc.stdout, corrupt_proc.stderr,
        ])
    finally:
        if backup.exists():
            backup.rename(source)


# ---------------------------------------------------------------------------
# B4 parameters, node plan, source resolution, observed/injected facts
# ---------------------------------------------------------------------------

def section_b4_parameters_nodes_sources(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    f = Fixture(mad, work, "B4-param", parameterized=True)
    _, facts_a, _ = facts_for_doc(harness, f, f.doc, TC_A, "b4-param")
    pub = derived_publication(f, facts_a, TC_A)
    expected = expected_plain_machine_rows()
    expected_csv = expected_csv_bytes(PLAIN_KEYS, expected)

    ok_proc, ok_report = f.run_harness(
        harness, pub["spec"], f.case / "b4-ok.json",
        ["result", f.doc.name, "--summary", "--json", "--param", "minimum=1"])
    check("B4 matching parameter binding and engine-derived declaration/fingerprint succeeds",
          ok_proc.returncode == 0 and d3b.run_json(ok_proc).get("rowCount") == 6,
          {"rc": ok_proc.returncode, "payload": d3b.run_json(ok_proc)})
    changed_proc, changed_report = f.run_harness(
        harness, pub["spec"], f.case / "b4-changed.json",
        ["result", f.doc.name, "--summary", "--json", "--param", f"minimum={PARAM_CANARY}"])
    changed_payload = d3b.run_json(changed_proc)
    check("B4 changed runtime parameter value refuses before rows and never leaks its canary",
          changed_proc.returncode == 4 and changed_payload.get("ok") is False
          and changed_payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in changed_payload
          and PARAM_CANARY not in changed_proc.stdout
          and PARAM_CANARY not in changed_proc.stderr
          and PARAM_CANARY not in json.dumps(changed_report),
          {"rc": changed_proc.returncode, "payload": changed_payload,
           "stderr": changed_proc.stderr[:300]})
    alias_proc, alias_report = f.run_harness(
        harness, pub["spec"], f.case / "b4-alias.json",
        ["result", f.doc.name, "--summary", "--json", "--param", "min=1"])
    alias_payload = d3b.run_json(alias_proc)
    check("B4 typed parameter alias remains rejected before provider work",
          alias_proc.returncode == 6 and alias_payload.get("ok") is False
          and alias_payload.get("error", {}).get("reason") == "unknown_parameter"
          and alias_report.get("openAttempts") == []
          and "rows" not in alias_payload,
          {"rc": alias_proc.returncode, "payload": alias_payload, "report": alias_report})
    typed_proc, typed_report = f.run_harness(
        harness, pub["spec"], f.case / "b4-typed.json",
        ["result", f.doc.name, "--summary", "--json", "--param", "minimum=notanint"])
    typed_payload = d3b.run_json(typed_proc)
    check("B4 malformed typed parameter value remains rejected before open",
          typed_proc.returncode == 2 and typed_payload.get("ok") is False
          and typed_payload.get("error", {}).get("code") == "E_INPUT"
          and typed_report.get("openAttempts") == [],
          {"rc": typed_proc.returncode, "payload": typed_payload})

    # Changed parameter declaration: document with the same SELECT and parameter
    # type but a different declared parameter name.
    original_program = (f.case / "program.madql").read_text(encoding="utf-8")
    # Use the canonical emitted program as the base for the declaration edit.
    f.run(["madql", "emit", f.doc.name, "--out", "b4-orig.madql", "--json"])
    orig_emitted = (f.case / "b4-orig.madql").read_text(encoding="utf-8")
    decl_program = orig_emitted.replace("PARAMETER minimum INTEGER;", "PARAMETER floor INTEGER;") \
        .replace(":minimum", ":floor")
    check("B4 declaration edit changes the declared parameter name only",
          decl_program != orig_emitted and "PARAMETER floor INTEGER;" in decl_program
          and "l.region AS region" in decl_program,
          decl_program[:400])
    decl_doc = write_madql_in_case(f, decl_program, "Declared.mad")
    refresh_decl = f.run(["refresh", "Declared.mad", "--param", "floor=1", "--json"])
    decl_inspect = json.loads(f.run(["inspect", "Declared.mad", "--json"]).stdout or "{}")
    decl_cache_path = (decl_inspect.get("cache") or {}).get("path")
    decl_receipt_path = (Path(decl_cache_path).parent / "generation.json"
                         if decl_cache_path else None)
    decl_receipt = (json.loads(decl_receipt_path.read_text(encoding="utf-8"))
                    if decl_receipt_path and decl_receipt_path.is_file() else {})
    _, facts_decl, _ = facts_for_doc(harness, f, decl_doc, TC_A, "b4-decl")
    decl_binding = {
        "parameterDeclarationDigest": facts_decl.get("parameterDeclarationDigest"),
        "normalizedParameterValues": {"floor": 1},
    }
    decl_result = f.run(["result", "Declared.mad", "--json", "--param", "floor=1"])
    decl_payload = d3b.run_json(decl_result)
    check("B4 changed declaration is a valid document with distinct digest and real execution",
          refresh_decl.returncode == 0 and decl_result.returncode == 0
          and decl_payload.get("rows") == expected
          and facts_decl.get("parameterDeclared") is True
          and facts_decl.get("parameterDeclarationDigest") != facts_a.get("parameterDeclarationDigest")
          and facts_decl.get("definitionDigest") != facts_a.get("definitionDigest")
          and len(facts_decl.get("parameterDeclarationDigest") or "") == 64,
          {"rc": decl_result.returncode, "facts": facts_decl,
           "decl_fp": decl_receipt.get("parameterValueFingerprint")})
    decl_spec = json.loads(Path(pub["spec"]).read_text(encoding="utf-8"))
    decl_spec["document"] = str(decl_doc.resolve())
    decl_spec["documentSha256"] = sha256_file(decl_doc)
    decl_spec["binding"] = decl_binding
    if isinstance(decl_receipt.get("parameterValueFingerprint"), dict):
        decl_spec["evidence"]["parameterValueFingerprint"] = decl_receipt["parameterValueFingerprint"]
    decl_spec_path = f.case / "b4-decl-spec.json"
    decl_spec_path.write_text(json.dumps(decl_spec), encoding="utf-8")
    decl_refuse_proc, decl_refuse_report = f.run_harness(
        harness, decl_spec_path, f.case / "b4-decl-refusal.json",
        ["result", "Declared.mad", "--summary", "--json", "--param", "floor=1"])
    decl_refuse_payload = d3b.run_json(decl_refuse_proc)
    decl_err = open_error(decl_refuse_report)
    check("B4 changed declaration cannot reuse the fixed receipt made for the original declaration",
          decl_refuse_proc.returncode == 4 and decl_refuse_payload.get("ok") is False
          and "rows" not in decl_refuse_payload
          and decl_err.get("category") == "inconsistent_metadata"
          and decl_err.get("reason") == "parameter_mismatch",
          {"rc": decl_refuse_proc.returncode, "payload": decl_refuse_payload, "error": decl_err})

    # Omitted required node on a composed document: positive control then one
    # required node omitted from the receipt while engine facts still require it.
    fcomp = Fixture(mad, work, "B4-composed", composed=True)
    _, facts_comp, _ = facts_for_doc(harness, fcomp, fcomp.doc, TC_A, "b4-comp")
    required_nodes = facts_comp.get("requiredNodeIdentifiers") or []
    check("B4 composed engine facts expose all four required non-root nodes",
          len(required_nodes) == 4, facts_comp)
    pub_comp = derived_publication(fcomp, facts_comp, TC_A)
    comp_ok_proc, comp_ok_report = fcomp.run_harness(
        harness, pub_comp["spec"], fcomp.case / "b4-comp-ok.json",
        ["result", fcomp.doc.name, "--root", "--summary", "--json"])
    check("B4 composed publication with complete node plan succeeds",
          comp_ok_proc.returncode == 0
          and d3b.run_json(comp_ok_proc).get("rowCount") == 4,
          {"rc": comp_ok_proc.returncode, "payload": d3b.run_json(comp_ok_proc)})
    omitted_node = required_nodes[0]
    pub_omit = derived_publication(fcomp, facts_comp, TC_A, omit_node_qids=[omitted_node])
    omit_proc, omit_report = fcomp.run_harness(
        harness, pub_omit["spec"], fcomp.case / "b4-comp-omit.json",
        ["result", fcomp.doc.name, "--root", "--summary", "--json"])
    omit_payload = d3b.run_json(omit_proc)
    omit_err = open_error(omit_report)
    check("B4 omitted required node refuses with incomplete_publication missing_required_nodes",
          omit_proc.returncode == 4 and omit_payload.get("ok") is False
          and "rows" not in omit_payload
          and omit_err.get("category") == "incomplete_publication"
          and omit_err.get("reason") == "missing_required_nodes",
          {"rc": omit_proc.returncode, "payload": omit_payload, "error": omit_err,
           "omitted": omitted_node})
    missing_plan_spec = json.loads(Path(pub_comp["spec"]).read_text(encoding="utf-8"))
    missing_plan_spec["evidence"]["requiredNodeIdentifiers"] = None
    missing_plan_path = fcomp.case / "b4-comp-missing-plan.json"
    missing_plan_path.write_text(json.dumps(missing_plan_spec), encoding="utf-8")
    plan_proc, plan_report = fcomp.run_harness(
        harness, missing_plan_path, fcomp.case / "b4-comp-missing-plan-report.json",
        ["result", fcomp.doc.name, "--root", "--summary", "--json"])
    plan_err = open_error(plan_report)
    check("B4 missing required-node plan evidence is unavailable, never fabricated",
          plan_proc.returncode == 4 and plan_err.get("code") == 5
          and plan_err.get("reason") == "node_plan_evidence_unavailable"
          and "category" not in plan_err,
          {"rc": plan_proc.returncode, "error": plan_err})

    # Same logical source name resolving to a different database file/location.
    frel = Fixture(mad, work, "B4-source-rel", parameterized=True)
    rel_template = work / "B4-source-rel-template" / "Doc.mad"
    rel_template.parent.mkdir(parents=True)
    rel_proc, rel_report = relativize_document(harness, frel, frel.doc, rel_template,
                                               "ledger.sqlite3")
    check("B4 relative-source fixture input is written by the test-only helper",
          rel_proc.returncode == 0 and rel_report.get("ok") is True,
          {"rc": rel_proc.returncode, "report": rel_report})
    shutil.copyfile(rel_template, frel.doc)
    rel_refresh = frel.run(["refresh", frel.doc.name, "--param", "minimum=1", "--json"])
    check("B4 relative-source parameterized document refreshes against its sibling dataset",
          rel_refresh.returncode == 0,
          {"rc": rel_refresh.returncode, "out": rel_refresh.stdout[:300],
           "err": rel_refresh.stderr[:200]})
    frel._locate_cache()
    frel._read_genuine_entries()
    _, facts_rel_a, _ = facts_for_doc(harness, frel, frel.doc, TC_A, "b4-rel-a")
    pub_rel = derived_publication(frel, facts_rel_a, TC_A)
    rel_ok_proc, rel_ok_report = frel.run_harness(
        harness, pub_rel["spec"], frel.case / "b4-rel-ok.json",
        ["result", frel.doc.name, "--summary", "--json", "--param", "minimum=1"])
    check("B4 relative-source original publication baseline reads exact rows",
          rel_ok_proc.returncode == 0
          and d3b.run_json(rel_ok_proc).get("rowCount") == 6,
          {"rc": rel_ok_proc.returncode, "payload": d3b.run_json(rel_ok_proc)})
    dest = work / "B4-source-destination"
    dest.mkdir(parents=True)
    dest_db = dest / "ledger.sqlite3"
    con = sqlite3.connect(dest_db)
    con.executescript(PLAIN_SCHEMA)
    con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)",
                    [(20, "Other", "other-row", 1, "1.00", "o1")])
    con.commit()
    con.close()
    shutil.copyfile(rel_template, dest / "Doc.mad")
    _, facts_source_b, _ = facts_for_doc(harness, frel, dest / "Doc.mad", TC_A, "b4-source-b")
    check("B4 same logical source name resolves a distinct observed source context descriptor",
          facts_source_b.get("definitionDigest") == facts_rel_a.get("definitionDigest")
          and facts_source_b.get("parameterDeclarationDigest") == facts_rel_a.get("parameterDeclarationDigest")
          and facts_source_b.get("sourceDrivers") == facts_rel_a.get("sourceDrivers") == ["sqlite3"]
          and facts_source_b.get("sourceContextDigest") != facts_rel_a.get("sourceContextDigest")
          and facts_source_b.get("sourceDescriptorDigests") != facts_rel_a.get("sourceDescriptorDigests")
          and facts_source_b.get("documentRevision") == facts_rel_a.get("documentRevision"),
          {"a": facts_rel_a, "b": facts_source_b})
    source_spec = json.loads(Path(pub_rel["spec"]).read_text(encoding="utf-8"))
    source_spec["document"] = str((dest / "Doc.mad").resolve())
    source_spec["documentSha256"] = sha256_file(dest / "Doc.mad")
    source_spec_path = frel.case / "b4-source-spec.json"
    source_spec_path.write_text(json.dumps(source_spec), encoding="utf-8")
    # Provision the fixed receipt A files into the copied document's cache.
    source_proc, source_report = frel.run_harness(
        harness, source_spec_path, frel.case / "b4-source-refusal.json",
        ["result", str(dest / "Doc.mad"), "--summary", "--json", "--param", "minimum=1"])
    source_payload = d3b.run_json(source_proc)
    source_err = open_error(source_report)
    check("B4 same logical source name with changed resolution refuses source identity mismatch",
          source_proc.returncode == 4 and source_payload.get("ok") is False
          and "rows" not in source_payload
          and source_err.get("category") == "inconsistent_metadata"
          and source_err.get("reason") == "source_identity_mismatch",
          {"rc": source_proc.returncode, "payload": source_payload, "error": source_err})
    check_public_clean("B4 CLI outputs", f, [
        ok_proc.stdout, ok_proc.stderr, changed_proc.stdout, changed_proc.stderr,
        alias_proc.stdout, alias_proc.stderr, typed_proc.stdout, typed_proc.stderr,
        decl_result.stdout, decl_result.stderr, decl_refuse_proc.stdout, decl_refuse_proc.stderr,
        comp_ok_proc.stdout, comp_ok_proc.stderr, omit_proc.stdout, omit_proc.stderr,
        plan_proc.stdout, plan_proc.stderr, rel_ok_proc.stdout, rel_ok_proc.stderr,
        source_proc.stdout, source_proc.stderr,
    ])


# ---------------------------------------------------------------------------
# D/C3: owning database association for reachable leaf queries
# ---------------------------------------------------------------------------

def section_database_rebinding(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    f = Fixture(mad, work, "DR-rebind", composed=True)
    doc_sha_before = sha256_file(f.doc)
    probe = f.run(["inspect", f.doc.name, "--json"])
    inspect_before = json.loads(probe.stdout or "{}")
    queries_before = {q.get("name"): q.get("id")
                      for q in (inspect_before.get("document") or {}).get("queries", [])}
    describe_before = json.loads(f.run(["describe", f.doc.name, "--json"]).stdout or "{}")

    def independent_expected(invoice_source: str):
        con = sqlite3.connect(f.case / "invoices.sqlite3")
        invoices = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        con = sqlite3.connect(f.case / "rates.sqlite3")
        rates = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        con = sqlite3.connect(f.case / "inventory.sqlite3")
        inventory = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        first = invoices if invoice_source == "invoices" else rates
        rows = []
        for rid in sorted(first):
            inv = first.get(rid)
            rat = rates.get(rid)
            rows.append([
                rid,
                format(Decimal(inv), ".2f") if inv is not None else None,
                format(Decimal(rat), ".2f") if rat is not None else None,
                inventory.get(rid),
            ])
        return rows

    def independent_role_rows(left_source: str):
        con = sqlite3.connect(f.case / "invoices.sqlite3")
        invoices = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        con = sqlite3.connect(f.case / "rates.sqlite3")
        rates = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        con = sqlite3.connect(f.case / "inventory.sqlite3")
        inventory = dict(con.execute("SELECT id, amount FROM amounts").fetchall())
        con.close()
        left = invoices if left_source == "invoices" else rates

        def dec(value):
            return None if value is None else format(Decimal(value), ".2f")

        return {
            "joined": [
                {"id": rid, "invoice_amount": dec(left.get(rid)),
                 "rate_amount": dec(rates.get(rid)), "stock_amount": inventory.get(rid)}
                for rid in sorted(left)
            ],
            "invoice_rates": [
                {"id": rid, "invoice_amount": dec(left.get(rid)),
                 "rate_amount": dec(rates.get(rid))}
                for rid in sorted(left)
            ],
            "invoices": [
                {"id": rid, "amount": dec(left.get(rid))} for rid in sorted(left)
            ],
            "rates": [
                {"id": rid, "amount": dec(rates.get(rid))} for rid in sorted(rates)
            ],
            "inventory": [
                {"id": rid, "amount": inventory.get(rid)} for rid in sorted(inventory)
            ],
        }

    expected_a = independent_expected("invoices")
    expected_b = independent_expected("rates")
    role_rows_a = independent_role_rows("invoices")
    role_rows_b = independent_role_rows("rates")
    check("DR independent SQLite oracle gives distinguishable original and rebound rows",
          expected_a == [[1, "100.00", "2.00", 5], [2, "250.00", "3.00", -2],
                         [3, "50.00", "4.00", 10]]
          and expected_b == [[1, "2.00", "2.00", 5], [2, "3.00", "3.00", -2],
                             [3, "4.00", "4.00", 10]]
          and expected_a != expected_b,
          {"a": expected_a, "b": expected_b})

    # Real executed rows of the original composed definition before any v3
    # publication provisioning touches the cache.
    orig_result = f.run(["result", f.doc.name, "--root", "--json"])
    orig_payload = d3b.run_json(orig_result)
    check("DR original composed execution returns independent expected rows",
          orig_result.returncode == 0 and orig_payload.get("rows") == expected_a
          and orig_payload.get("rowCount") == len(expected_a),
          {"rc": orig_result.returncode, "payload": orig_payload, "expected": expected_a})

    _, facts_orig, _ = facts_for_doc(harness, f, f.doc, TC_A, "dr-orig")
    check("DR original composed engine facts expose three sqlite sources and four nodes",
          facts_orig.get("mode") == "composed"
          and facts_orig.get("sourceCount") == 3
          and facts_orig.get("sourceDrivers") == ["sqlite3", "sqlite3", "sqlite3"]
          and len(facts_orig.get("requiredNodeIdentifiers") or []) == 4
          and len(facts_orig.get("definitionDigest") or "") == 64,
          facts_orig)
    pub_orig = derived_publication(f, facts_orig, TC_A, rows_by_role=role_rows_a)
    orig_sel_proc, orig_sel_report = f.run_harness(
        harness, pub_orig["spec"], f.case / "dr-orig-select.json",
        ["result", f.doc.name, "--root", "--json"])
    orig_sel = json.loads(orig_sel_proc.stdout or "{}")
    check("DR A injected v3 publication (independent SQLite A rows; injected receipt evidence) selects A rows",
          orig_sel_proc.returncode == 0 and orig_sel.get("rows") == expected_a
          and orig_sel.get("rowCount") == len(expected_a)
          and orig_sel.get("rows") != expected_b
          and orig_sel_report.get("openAttempts") == [{"opened": True}],
          {"rc": orig_sel_proc.returncode, "payload": orig_sel, "report": orig_sel_report,
           "expected_a": expected_a, "expected_b": expected_b})
    orig_csv_path = f.case / "dr-orig-a.csv"
    orig_csv_proc, _ = f.run_harness(
        harness, pub_orig["spec"], f.case / "dr-orig-csv.json",
        ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(orig_csv_path)])
    expected_root_keys = ["id", "invoice_amount", "rate_amount", "stock_amount"]
    expected_a_csv = expected_csv_bytes(expected_root_keys, expected_a)
    expected_b_csv = expected_csv_bytes(expected_root_keys, expected_b)
    check("DR A verified CSV export matches independent A rows byte-for-byte",
          orig_csv_proc.returncode == 0 and orig_csv_path.is_file()
          and orig_csv_path.read_bytes() == expected_a_csv
          and expected_a_csv != expected_b_csv,
          {"rc": orig_csv_proc.returncode,
           "got": orig_csv_path.read_bytes() if orig_csv_path.exists() else None,
           "expected": expected_a_csv})

    rebound = f.case / "Rebound.mad"
    rebind_proc, rebind_report = rebind_leaf_database(
        harness, f, f.doc, rebound, "invoices", "rates.sqlite3")
    check("DR test-only rebind mutates a reachable leaf while inventory and IDs stay fixed",
          rebind_proc.returncode == 0 and rebind_report.get("ok") is True
          and rebind_report.get("query") == "invoices"
          and str(rebind_report.get("queryIdentifier")) == str(queries_before.get("invoices"))
          and rebind_report.get("databaseCount") == 3
          and rebind_report.get("queryCount") == 5
          and rebind_report.get("sameDriver") in (True, 1)
          and rebind_report.get("previousDatabaseIdentifier")
          != rebind_report.get("targetDatabaseIdentifier")
          and rebound.is_file() and sha256_file(f.doc) == doc_sha_before,
          {"rc": rebind_proc.returncode, "report": rebind_report,
           "source_sha": sha256_file(f.doc), "before": doc_sha_before})
    rebound_sha_after_rebind = sha256_file(rebound) if rebound.is_file() else ""

    inspect_after = json.loads(f.run(["inspect", "Rebound.mad", "--json"]).stdout or "{}")
    queries_after = {q.get("name"): q.get("id")
                     for q in (inspect_after.get("document") or {}).get("queries", [])}
    describe_after = json.loads(f.run(["describe", "Rebound.mad", "--json"]).stdout or "{}")
    check("DR rebind keeps query identifiers, database inventory and root projection shape fixed",
          queries_after == queries_before
          and len(queries_after) == 5
          and (inspect_after.get("document") or {}).get("type")
          == (inspect_before.get("document") or {}).get("type") == "composed"
          and describe_after.get("outputKeys") == describe_before.get("outputKeys")
          and [(c.get("table"), c.get("key"), c.get("type"), c.get("name"))
               for c in describe_after.get("columns", [])]
          == [(c.get("table"), c.get("key"), c.get("type"), c.get("name"))
              for c in describe_before.get("columns", [])],
          {"queries_before": queries_before, "queries_after": queries_after,
           "columns_before": describe_before.get("columns"),
           "columns_after": describe_after.get("columns")})

    _, facts_reb, _ = facts_for_doc(harness, f, rebound, TC_A, "dr-reb")
    check("DR rebound leaf changes definition identity while source context and node plan stay fixed",
          facts_reb.get("mode") == "composed"
          and facts_reb.get("definitionDigest") != facts_orig.get("definitionDigest")
          and len(facts_reb.get("definitionDigest") or "") == 64
          and facts_reb.get("sourceContextDigest") == facts_orig.get("sourceContextDigest")
          and facts_reb.get("requiredNodeIdentifiers") == facts_orig.get("requiredNodeIdentifiers")
          and facts_reb.get("parameterDeclarationDigest")
          == facts_orig.get("parameterDeclarationDigest")
          and facts_reb.get("sourceContextScheme") == facts_orig.get("sourceContextScheme")
          and facts_reb.get("sourceDrivers") == facts_orig.get("sourceDrivers") ==
          ["sqlite3", "sqlite3", "sqlite3"],
          {"orig": facts_orig, "rebound": facts_reb})

    # Real execution of the rebound definition runs the leaf against the other
    # stored database and returns its distinguishable rows.
    reb_refresh = f.run(["refresh", "Rebound.mad", "--json"])
    reb_result = f.run(["result", "Rebound.mad", "--root", "--json"])
    reb_payload = d3b.run_json(reb_result)
    check("DR rebound leaf executes rows from the other stored database",
          reb_refresh.returncode == 0 and reb_result.returncode == 0
          and reb_payload.get("rows") == expected_b
          and reb_payload.get("rowCount") == len(expected_b),
          {"refresh": reb_refresh.returncode, "rc": reb_result.returncode,
           "payload": reb_payload, "expected": expected_b})

    # Old publication facts must not authorize a fresh selection against the
    # rebound document; the original publication and documents stay untouched.
    cache_before_stale = cache_snapshot(f.cache)
    stale_spec = json.loads(Path(pub_orig["spec"]).read_text(encoding="utf-8"))
    stale_spec["document"] = str(rebound.resolve())
    stale_spec["documentSha256"] = sha256_file(rebound)
    stale_spec_path = f.case / "dr-stale.spec.json"
    stale_spec_path.write_text(json.dumps(stale_spec), encoding="utf-8")
    stale_proc, stale_report = f.run_harness(
        harness, stale_spec_path, f.case / "dr-stale.report.json",
        ["result", "Rebound.mad", "--root", "--json"])
    stale_payload = d3b.run_json(stale_proc)
    stale_err = open_error(stale_report)
    check("DR old publication cannot authorize rows for the rebound leaf definition",
          stale_proc.returncode == 4 and stale_payload.get("ok") is False
          and stale_payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in stale_payload
          and stale_err.get("category") == "definition_incompatible"
          and stale_err.get("reason") == "execution_definition_mismatch",
          {"rc": stale_proc.returncode, "payload": stale_payload, "error": stale_err})
    check("DR refusal leaves the original publication, source document and rebound document untouched",
          cache_snapshot(f.cache) == cache_before_stale
          and sha256_file(f.doc) == doc_sha_before
          and sha256_file(rebound) == rebound_sha_after_rebind,
          {"cache_unchanged": cache_snapshot(f.cache) == cache_before_stale,
           "source_unchanged": sha256_file(f.doc) == doc_sha_before,
           "rebound_unchanged": sha256_file(rebound) == rebound_sha_after_rebind})

    # Positive control: a fresh publication made from the rebound document's
    # own engine facts selects under its distinct identity.
    pub_reb = derived_publication(f, facts_reb, TC_A, rows_by_role=role_rows_b)
    reb_spec = json.loads(Path(pub_reb["spec"]).read_text(encoding="utf-8"))
    reb_spec["document"] = str(rebound.resolve())
    reb_spec["documentSha256"] = sha256_file(rebound)
    reb_spec_path = f.case / "dr-reb.spec.json"
    reb_spec_path.write_text(json.dumps(reb_spec), encoding="utf-8")
    reb_sel_proc, reb_sel_report = f.run_harness(
        harness, reb_spec_path, f.case / "dr-reb-select.json",
        ["result", "Rebound.mad", "--root", "--json"])
    reb_sel = json.loads(reb_sel_proc.stdout or "{}")
    check("DR B injected v3 publication (independent SQLite B rows; injected receipt evidence) selects B rows",
          reb_sel_proc.returncode == 0
          and reb_sel.get("rows") == expected_b
          and reb_sel.get("rowCount") == len(expected_b)
          and reb_sel.get("rows") != expected_a
          and reb_sel.get("generation") == pub_reb["receipt"]["generation"]
          and pub_reb["receipt"]["generation"] != pub_orig["receipt"]["generation"]
          and reb_sel_report.get("openAttempts") == [{"opened": True}],
          {"rc": reb_sel_proc.returncode, "payload": reb_sel,
           "expected_generation": pub_reb["receipt"]["generation"],
           "report": reb_sel_report,
           "expected_b": expected_b, "expected_a": expected_a})
    reb_csv_path = f.case / "dr-reb-b.csv"
    reb_csv_proc, _ = f.run_harness(
        harness, reb_spec_path, f.case / "dr-reb-csv.json",
        ["export", "Rebound.mad", "--cached", "--format", "csv", "--out", str(reb_csv_path)])
    check("DR B verified CSV export matches independent B rows byte-for-byte and differs from A",
          reb_csv_proc.returncode == 0 and reb_csv_path.is_file()
          and reb_csv_path.read_bytes() == expected_b_csv
          and expected_b_csv != expected_a_csv,
          {"rc": reb_csv_proc.returncode,
           "got": reb_csv_path.read_bytes() if reb_csv_path.exists() else None,
           "expected": expected_b_csv})
    check_public_clean("DR CLI outputs", f, [
        probe.stdout, probe.stderr, orig_result.stdout, orig_result.stderr,
        orig_sel_proc.stdout, orig_sel_proc.stderr,
        orig_csv_proc.stdout, orig_csv_proc.stderr,
        rebind_proc.stdout, rebind_proc.stderr,
        reb_refresh.stdout, reb_refresh.stderr,
        reb_result.stdout, reb_result.stderr,
        stale_proc.stdout, stale_proc.stderr,
        reb_sel_proc.stdout, reb_sel_proc.stderr,
        reb_csv_proc.stdout, reb_csv_proc.stderr,
    ])


# ---------------------------------------------------------------------------
# B5 receipt protection note; portable preview eligibility is in shared tests
# ---------------------------------------------------------------------------

def section_b5_receipt_protection(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    # The real UIKit legacy-restamp write path (v3, unknown and malformed receipt
    # variants preserving inode/mtime/bytes) is exercised by MADDocumentTests
    # testRestampNeverRewritesV3UnknownOrMalformedReceipt; the shared portable
    # preview eligibility test is in MADExecutionDefinitionTestBody.h.  Here we
    # confirm a committed v3 receipt survives a same-path presentation write and
    # that no public flags or execution-time wire fields were added.
    f = Fixture(mad, work, "B5")
    _, facts_a, _ = facts_for_doc(harness, f, f.doc, TC_A, "b5-a")
    pub = derived_publication(f, facts_a, TC_A)
    proc, report = f.run_harness(harness, pub["spec"], f.case / "b5-sum.json",
                                 ["result", f.doc.name, "--summary", "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("B5 public v3 result shape adds no execution-time or v3 wire fields",
          proc.returncode == 0 and "executedAt" not in payload and "publishedAt" not in payload
          and "v3" not in payload and payload.get("verification") == {
              "structure": "verified", "content": "verified", "rows": "not-read"},
          payload)
    check("B5 harness reports actual execution and publication times separately",
          (report.get("handles") or [{}])[0].get("executedAt") == pub["executed_at"]
          and (report.get("handles") or [{}])[0].get("publishedAt") == pub["published_at"],
          report.get("handles"))
    check_public_clean("B5 output", f, [proc.stdout, proc.stderr])


# ---------------------------------------------------------------------------
# C: which clock measures data age?
# ---------------------------------------------------------------------------

def section_c_age_clock(mad: d3b.Mad, harness: d3b.Harness, work: Path):
    f = Fixture(mad, work, "C-age")
    expected_rows = expected_plain_machine_rows()
    expected_csv = expected_csv_bytes(PLAIN_KEYS, expected_rows)

    def stamp(seconds_ago: float) -> str:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - seconds_ago))

    def run(limit, pub, tag):
        summary_proc, summary_report = f.run_harness(
            harness, pub["spec"], f.case / f"c-{tag}-summary.json",
            ["result", f.doc.name, "--summary", "--json", "--max-age-seconds", str(limit)])
        rows_proc, rows_report = f.run_harness(
            harness, pub["spec"], f.case / f"c-{tag}-rows.json",
            ["result", f.doc.name, "--json", "--max-age-seconds", str(limit)])
        cached_sentinel = f.case / f"c-{tag}-cached.csv"
        cached_sentinel.write_bytes(SENTINEL)
        cached_proc, cached_report = f.run_harness(
            harness, pub["spec"], f.case / f"c-{tag}-cached.json",
            ["export", f.doc.name, "--cached", "--format", "csv",
             "--max-age-seconds", str(limit), "--out", str(cached_sentinel)])
        pinned_sentinel = f.case / f"c-{tag}-pinned.csv"
        pinned_sentinel.write_bytes(SENTINEL)
        pinned_proc, pinned_report = f.run_harness(
            harness, pub["spec"], f.case / f"c-{tag}-pinned.json",
            ["export", f.doc.name, "--generation", pub["receipt"]["generation"],
             "--format", "csv", "--max-age-seconds", str(limit), "--out", str(pinned_sentinel)])
        inspect_proc, inspect_report = f.run_harness(
            harness, pub["spec"], f.case / f"c-{tag}-inspect.json",
            ["inspect", f.doc.name, "--json"])
        inspect_payload = json.loads(inspect_proc.stdout or "{}")
        return {
            "summary": (summary_proc, summary_report, json.loads(summary_proc.stdout or "{}")),
            "rows": (rows_proc, rows_report, json.loads(rows_proc.stdout or "{}")),
            "cached": (cached_proc, cached_report, cached_sentinel),
            "pinned": (pinned_proc, pinned_report, pinned_sentinel),
            "inspect": (inspect_proc, inspect_report, inspect_payload),
        }

    # 1. execution 360s, publication 60s, limit 180 -> stale on all surfaces.
    pub1 = f.build_publication("healthy", executed_at=stamp(360), published_at=stamp(60))
    r1 = run(180, pub1, "stale180")
    summary_proc, summary_report, summary_payload = r1["summary"]
    rows_proc, rows_report, rows_payload = r1["rows"]
    cached_proc, cached_report, cached_sentinel = r1["cached"]
    pinned_proc, pinned_report, pinned_sentinel = r1["pinned"]
    check("C execution 360s/publication 60s limit 180 refuses summary and rows with E_STALE",
          summary_proc.returncode == 4 and summary_payload.get("ok") is False
          and summary_payload.get("error", {}).get("code") == "E_STALE"
          and rows_proc.returncode == 4 and rows_payload.get("ok") is False
          and rows_payload.get("error", {}).get("code") == "E_STALE"
          and "rows" not in rows_payload
          and "rowCount" not in summary_payload,
          {"summary": summary_payload, "rows": rows_payload})
    check("C execution 360s limit 180 refuses cached and pinned export preserving sentinels",
          cached_proc.returncode == 4 and cached_sentinel.read_bytes() == SENTINEL
          and pinned_proc.returncode == 4 and pinned_sentinel.read_bytes() == SENTINEL
          and not export_debris(f),
          {"cached": cached_proc.returncode, "pinned": pinned_proc.returncode})
    check_public_clean("C stale180 output", f, [
        summary_proc.stdout, summary_proc.stderr, rows_proc.stdout, rows_proc.stderr,
        cached_proc.stdout, cached_proc.stderr, pinned_proc.stdout, pinned_proc.stderr,
    ])

    # 2. execution 360s, publication 60s, limit 3600 -> accept and preserve publication time.
    pub2 = f.build_publication("healthy", executed_at=stamp(360), published_at=stamp(60))
    r2 = run(3600, pub2, "accept3600")
    summary_proc, summary_report, summary_payload = r2["summary"]
    rows_proc, rows_report, rows_payload = r2["rows"]
    cached_proc, cached_report, cached_sentinel = r2["cached"]
    pinned_proc, pinned_report, pinned_sentinel = r2["pinned"]
    inspect_proc, inspect_report, inspect_payload = r2["inspect"]
    handle_record = (rows_report.get("handles") or [{}])[0]
    check("C execution 360s limit 3600 accepts summary and rows with exact verified data",
          summary_proc.returncode == 0 and summary_payload.get("rowCount") == 6
          and summary_payload.get("generation") == pub2["receipt"]["generation"]
          and rows_proc.returncode == 0 and rows_payload.get("rows") == expected_rows,
          {"summary": summary_payload, "rows_rc": rows_proc.returncode})
    check("C accepted cached and pinned exports match independent bytes",
          cached_proc.returncode == 0 and cached_sentinel.read_bytes() == expected_csv
          and pinned_proc.returncode == 0 and pinned_sentinel.read_bytes() == expected_csv,
          {"cached": cached_proc.returncode, "pinned": pinned_proc.returncode})
    check("C accepted case preserves actual publication timestamp, not execution timestamp",
          handle_record.get("publishedAt") == pub2["receipt"]["publishedAt"]
          and handle_record.get("executedAt") == pub2["receipt"]["execution"]["executedAt"]
          and (inspect_payload.get("cache") or {}).get("publishedAt") == pub2["receipt"]["publishedAt"]
          and pub2["receipt"]["publishedAt"] != pub2["receipt"]["execution"]["executedAt"],
          {"handle": handle_record, "cache": inspect_payload.get("cache")})
    check_public_clean("C accept3600 output", f, [
        summary_proc.stdout, summary_proc.stderr, rows_proc.stdout, rows_proc.stderr,
        cached_proc.stdout, cached_proc.stderr, pinned_proc.stdout, pinned_proc.stderr,
    ])

    # 3. execution 360s, publication 60s, limit 1 -> stale on all surfaces.
    pub3 = f.build_publication("healthy", executed_at=stamp(360), published_at=stamp(60))
    r3 = run(1, pub3, "stale1")
    summary_proc, summary_report, summary_payload = r3["summary"]
    rows_proc, rows_report, rows_payload = r3["rows"]
    cached_proc, cached_report, cached_sentinel = r3["cached"]
    pinned_proc, pinned_report, pinned_sentinel = r3["pinned"]
    check("C execution 360s limit 1 refuses summary, rows, cached and pinned export with E_STALE",
          summary_proc.returncode == 4 and summary_payload.get("error", {}).get("code") == "E_STALE"
          and rows_proc.returncode == 4 and rows_payload.get("error", {}).get("code") == "E_STALE"
          and "rows" not in rows_payload
          and cached_proc.returncode == 4 and cached_sentinel.read_bytes() == SENTINEL
          and pinned_proc.returncode == 4 and pinned_sentinel.read_bytes() == SENTINEL
          and not export_debris(f),
          {"summary": summary_payload, "rows": rows_payload,
           "cached": cached_proc.returncode, "pinned": pinned_proc.returncode})

    # 4. execution 60s, publication 360s -> invalid ordering refuses metadata validation.
    pub4 = f.build_publication("healthy", executed_at=stamp(60), published_at=stamp(360))
    summary_proc, summary_report = f.run_harness(
        harness, pub4["spec"], f.case / "c-order-summary.json",
        ["result", f.doc.name, "--summary", "--json"])
    summary_payload = json.loads(summary_proc.stdout or "{}")
    ordering_err = open_error(summary_report)
    sentinel = f.case / "c-order-sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    export_proc, export_report = f.run_harness(
        harness, pub4["spec"], f.case / "c-order-export.json",
        ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(sentinel)])
    check("C execution later than publication refuses metadata validation before age check",
          summary_proc.returncode == 4 and summary_payload.get("ok") is False
          and "rows" not in summary_payload
          and ordering_err.get("category") == "inconsistent_metadata"
          and ordering_err.get("reason") == "executed_after_published"
          and export_proc.returncode == 4 and sentinel.read_bytes() == SENTINEL
          and not export_debris(f),
          {"rc": summary_proc.returncode, "payload": summary_payload,
           "ordering": ordering_err, "export": export_proc.returncode})
    check_public_clean("C invalid ordering output", f, [
        summary_proc.stdout, summary_proc.stderr, export_proc.stdout, export_proc.stderr,
    ])

    # 5. Ordinary v1/v2 publication-time control.
    legacy = Fixture(mad, work, "C-legacy")
    receipt_path = legacy.cache / "generation.json"
    original_receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
    old_receipt = dict(original_receipt)
    old_receipt["publishedAt"] = stamp(360)
    receipt_path.write_text(json.dumps(old_receipt), encoding="utf-8")
    stale_proc, stale_payload = legacy.json(
        ["result", legacy.doc.name, "--summary", "--max-age-seconds", "180"])
    fresh_receipt = dict(original_receipt)
    fresh_receipt["publishedAt"] = stamp(60)
    receipt_path.write_text(json.dumps(fresh_receipt), encoding="utf-8")
    fresh_proc, fresh_payload = legacy.json(
        ["result", legacy.doc.name, "--summary", "--max-age-seconds", "180"])
    check("C ordinary v1/v2 age control still uses publication time",
          original_receipt.get("version") in (1, 2)
          and stale_proc.returncode == 4
          and stale_payload.get("error", {}).get("code") == "E_STALE"
          and fresh_proc.returncode == 0 and fresh_payload.get("rowCount") == 6,
          {"version": original_receipt.get("version"), "stale": stale_payload,
           "fresh_rc": fresh_proc.returncode})
    check_public_clean("C legacy control output", legacy, [
        stale_proc.stdout, stale_proc.stderr, fresh_proc.stdout, fresh_proc.stderr,
    ])


# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN"))
    parser.add_argument("--harness", default=os.environ.get("MAD_HARNESS"))
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    if not args.mad or not args.harness:
        print("usage: run-result-integrity-r10d3c-tests.py --mad PATH --harness PATH",
              file=sys.stderr)
        return 2
    mad = d3b.Mad(Path(args.mad))
    harness = d3b.Harness(Path(args.harness))
    work = Path(tempfile.mkdtemp(prefix="mad-r10d3c-tests-"))
    try:
        section_known_answer(mad, harness, work)
        section_a_madql_and_resolution(mad, harness, work)
        section_b1_presentation_reuse(mad, harness, work)
        section_b2_changed_definition(mad, harness, work)
        section_b3_context_sources(mad, harness, work)
        section_b4_parameters_nodes_sources(mad, harness, work)
        section_database_rebinding(mad, harness, work)
        section_b5_receipt_protection(mad, harness, work)
        section_c_age_clock(mad, harness, work)
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)
        else:
            print(f"work dir kept: {work}")
    print(f"\nR10D3C: {PASS} passed, {FAIL} failed, {SKIP} skipped")
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
