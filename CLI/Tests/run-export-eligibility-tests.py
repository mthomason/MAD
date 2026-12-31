#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Export eligibility contract acceptance tests.

A report that has never successfully executed has no exportable result; a
successful zero-row execution is a valid, exportable result; a populated result
exports its actual values and structure.  Applied consistently to the data and
rendered formats through the CLI, `serve`, and composed node selection.

Synthetic SQLite fixtures only.  Every command is a separate compiled ``mad``
process (plus ``mad serve`` sessions) in isolated HOME/cache namespaces, and the
expected values are computed independently in Python (sqlite3, Decimal), never
by the implementation under test.

Coverage:
  A  never-run direct exports (CLI cached and serve) refuse for every format
     (csv, tsv, text, json, json-report, html, html-flow, pdf), including exact
     JSON modes, preserving an existing destination and leaving no staging files;
     describe/describe-query/layout-model/node-result first-use probes still work
  B  successful zero-row execution exports normally for every format with headers,
     schema, empty rows and rendered layout, and reads an existing destination
  C  successful populated execution preserves exact values, column keys and
     structure across every format, including exact JSON
  D  source-access trace: never-run refusal and cache-only exports record no
     source-open/secret-acquire; an explicit refresh is the positive control
  E  composed root and child selection: never-run root, never-run child, child
     json-report restriction before and after refresh, populated root/child
  F  session-only result (rows-capped preview) exports from memory without a
     publication; supported legacy cache (modern metadata stripped) exports
  G  known-damaged modern publication keeps its refusal and preserves the sentinel
  H  unsupported combinations (inline PDF, exact on csv, exact node json-report)
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from decimal import Decimal
from pathlib import Path

PASS = 0
FAIL = 0

ROWS = [
    (1001, "North", "Alpha", 5, "1250.00", "first"),
    (1002, "South", "Café", -2, "-40.25", None),
    (1003, "East", "日本", 0, "100.00", "unicode"),
]
FORMATS = ["csv", "tsv", "text", "json", "json-report", "html", "html-flow", "pdf"]
SENTINEL = b"existing destination bytes\n"
COLUMN_NAMES = ["entry_id", "region", "label", "qty", "amount", "note"]


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1500]}")


class Mad:
    def __init__(self, binary: Path):
        self.binary = binary.resolve()
        self.messages = self.binary.parent / "Resources" / "Messages.json"
        if not self.messages.is_file():
            candidate = self.binary.parent.parent / "share" / "mad" / "messages" / "Messages.json"
            if candidate.is_file():
                self.messages = candidate
            else:
                repo_messages = Path(__file__).resolve().parents[1] / "Resources" / "Messages.json"
                self.messages = repo_messages if repo_messages.is_file() else None

    def env(self, home: Path, extra: dict | None = None) -> dict:
        home.mkdir(parents=True, exist_ok=True)
        (home / "tmp").mkdir(exist_ok=True)
        (home / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.update({
            "HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(home / "tmp"), "TMP": str(home / "tmp"), "TEMP": str(home / "tmp"),
            "NO_COLOR": "1", "MAD_LOCALE": "en",
        })
        if self.messages is not None:
            env["MAD_CLI_MESSAGES"] = str(self.messages)
        if extra:
            env.update(extra)
        return env

    def run(self, args, cwd: Path, home: Path, timeout: int = 120, extra_env=None):
        return subprocess.run([str(self.binary), *args], cwd=str(cwd),
                              env=self.env(home, extra_env),
                              input="", capture_output=True, text=True, timeout=timeout)

    def json(self, args, cwd: Path, home: Path, timeout: int = 120, extra_env=None):
        proc = self.run([*args, "--json"], cwd, home, timeout, extra_env)
        try:
            payload = json.loads(proc.stdout)
        except Exception:
            payload = {"__raw__": proc.stdout[:800], "__stderr__": proc.stderr[:400]}
        return proc, payload


def author_case(case: Path, populated: bool) -> Path:
    if case.exists():
        shutil.rmtree(case)
    case.mkdir(parents=True, exist_ok=True)
    home = case / "home"
    source = case / "ledger.sqlite3"
    con = sqlite3.connect(source)
    con.execute("""CREATE TABLE ledger(
        entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
        amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT)""")
    if populated:
        con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", ROWS)
    con.commit()
    con.close()
    bindings = {"ledger": {"driver": "sqlite3", "file": source.name}}
    (case / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
    (case / "program.madql").write_text(
        "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
        "  SELECT l.entry_id, l.region, l.label, l.qty, l.amount, l.note "
        "FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n", encoding="utf-8")
    return home


def save_document(mad: Mad, case: Path, home: Path, doc_name: str = "Doc.mad") -> None:
    proc = mad.run(["sources", "capture", "--bindings", "bindings.json", "--source", "ledger",
                    "--out", "schema.json", "--json"], case, home)
    if proc.returncode != 0:
        raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
    proc = mad.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                    "--snapshot", "schema.json", "--out", doc_name, "--json"], case, home)
    if proc.returncode != 0:
        raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")


def describe_columns(mad: Mad, case: Path, home: Path, doc: str, query: int | None = None):
    args = ["describe", doc]
    if query is not None:
        args += ["--query", str(query)]
    proc, payload = mad.json(args, case, home)
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"describe failed: {proc.stdout} {proc.stderr}")
    return payload


def find_cache(mad: Mad, case: Path, home: Path, doc: str) -> tuple[Path, dict]:
    proc, inspected = mad.json(["inspect", doc], case, home)
    if proc.returncode != 0:
        raise RuntimeError(f"inspect failed: {proc.stdout} {proc.stderr}")
    cache_path = (inspected.get("cache") or {}).get("path")
    directory = Path(cache_path).parent if isinstance(cache_path, str) and cache_path else None
    if directory is None or not (directory / "generation.json").is_file():
        receipt_paths = list(home.rglob("generation.json"))
        if receipt_paths:
            directory = receipt_paths[0].parent
    if directory is None:
        raise RuntimeError(f"no modern cache found: {inspected}")
    receipt = json.loads((directory / "generation.json").read_text(encoding="utf-8"))
    return directory, receipt


def staging_files(directory: Path) -> list[str]:
    if not directory.is_dir():
        return []
    return sorted(p.name for p in directory.iterdir()
                  if p.name.startswith(".mad-export-") or p.name.startswith(".mad-pdf-"))


def serve_session(mad: Mad, case: Path, home: Path, requests, extra_env=None):
    env = mad.env(home, extra_env)
    # stderr is not consumed here; leaving it as a pipe can fill the small
    # Windows pipe buffer with serve debug diagnostics and deadlock the next
    # response.  Discard it so protocol reads only depend on stdout.
    proc = subprocess.Popen([str(mad.binary), "serve"], cwd=str(case), env=env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True, bufsize=1)
    responses = []
    try:
        for index, (method, params) in enumerate(requests, start=1):
            proc.stdin.write(json.dumps({"id": index, "method": method, "params": params}) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            responses.append(json.loads(line) if line else {"__no_response__": True})
        proc.stdin.write(json.dumps({"id": len(requests) + 1, "method": "shutdown", "params": {}}) + "\n")
        proc.stdin.flush()
        proc.stdout.readline()
        proc.wait(timeout=10)
    finally:
        if proc.poll() is None:
            proc.kill()
    return responses


def csv_field(value: str) -> str:
    if any(ch in value for ch in ',"\r\n'):
        return '"' + value.replace('"', '""') + '"'
    return value


def tsv_field(value: str) -> str:
    if any(ch in value for ch in '\t\r\n"'):
        return '"' + value.replace('"', '""') + '"'
    return value


def expected_records(describe: dict) -> tuple[list[str], dict]:
    keys = [c["key"] for c in describe["columns"]]
    key_by_name = {c["name"]: c["key"] for c in describe["columns"]}
    records = []
    for row in sorted(ROWS, key=lambda r: r[0]):
        fields = dict(zip(COLUMN_NAMES, row))
        records.append({
            key_by_name["entry_id"]: fields["entry_id"],
            key_by_name["region"]: fields["region"],
            key_by_name["label"]: fields["label"],
            key_by_name["qty"]: fields["qty"],
            key_by_name["amount"]: format(Decimal(fields["amount"]), ".2f"),
            key_by_name["note"]: fields["note"],
        })
    return keys, {"keys": keys, "records": records, "key_by_name": key_by_name}


def expect_not_refreshed_error(error: object, name: str, expected_code: int = 5,
                               expected_reason: str = "not_refreshed") -> None:
    if not isinstance(error, dict):
        check(f"{name} refusal error object", False, error)
        return
    check(f"{name} refusal stable category",
          error.get("code") == expected_code and error.get("reason") == expected_reason, error)
    message = str(error.get("message", ""))
    if expected_reason == "node_unsupported":
        check(f"{name} refusal names the node restriction",
              "specific node" in message.lower() and "File does not exist" not in message, message)
    else:
        check(f"{name} refusal refresh guidance",
              "refresh" in message.lower() and "File does not exist" not in message, message)


def expect_never_run_cli(mad: Mad, case: Path, home: Path, doc: str, name: str) -> None:
    sentinel_dir = case / f"never-{name}"
    sentinel_dir.mkdir(exist_ok=True)
    variants = [(fmt, False) for fmt in FORMATS] + [("json", True), ("json-report", True)]
    for fmt, exact in variants:
        label = f"{name} cli {fmt}{'-exact' if exact else ''}"
        dest = sentinel_dir / f"out.{fmt}"
        dest.write_bytes(SENTINEL)
        args = ["export", doc, "--cached", "--format", fmt, "--out", str(dest)]
        if exact:
            args.append("--exact")
        proc, payload = mad.json(args, case, home)
        check(f"{label} refused", proc.returncode == 4 and payload.get("ok") is False
              and "data" not in payload, f"exit {proc.returncode}: {str(payload)[:300]}")
        error = payload.get("error") or {}
        check(f"{label} machine category", error.get("code") == "E_NO_RESULT"
              and error.get("reason") == "not_refreshed"
              and "refresh" in str(error.get("message", "")).lower(), error)
        check(f"{label} sentinel preserved", dest.read_bytes() == SENTINEL, dest.read_bytes()[:80])
        check(f"{label} no staging", not staging_files(sentinel_dir), staging_files(sentinel_dir))
    # A never-run document has no result path either.
    proc, payload = mad.json(["result", doc], case, home)
    check(f"{name} result refuses", proc.returncode == 4
          and (payload.get("error") or {}).get("code") == "E_NO_RESULT"
          and (payload.get("error") or {}).get("reason") == "not_refreshed", payload)


def expect_never_run_serve(mad: Mad, case: Path, home: Path, doc: str, name: str) -> None:
    document = str(case / doc)
    describe_proc, describe_payload = mad.json(["describe", doc], case, home)
    check(f"{name} first-use describe works", describe_proc.returncode == 0
          and describe_payload.get("ok") is True
          and len(describe_payload.get("columns") or []) == len(COLUMN_NAMES),
          describe_payload)
    sentinel_dir = case / f"serve-never-{name}"
    sentinel_dir.mkdir(exist_ok=True)
    requests = [("open", {"path": document}),
                ("describe", {"handle": 1}),
                ("layout-model", {"handle": 1}),
                ("node-result", {"handle": 1, "summary": True})]
    for fmt in FORMATS:
        requests.append(("export", {"handle": 1, "format": fmt}))
    responses = serve_session(mad, case, home, requests)
    check(f"{name} serve opens and describes", responses[0].get("ok") is True
          and responses[1].get("ok") is True
          and len((responses[1].get("result") or {}).get("columns") or []) == len(COLUMN_NAMES)
          and responses[2].get("ok") is True and bool((responses[2].get("result") or {}).get("sections")),
          [responses[0], responses[1], responses[2]])
    node_probe = responses[3]
    check(f"{name} serve node-result open probe stays available",
          node_probe.get("ok") is True
          and ((node_probe.get("result") or {}).get("verification") or {}).get("structure") == "none"
          and (node_probe.get("result") or {}).get("rowCount") == 0,
          node_probe)
    for index, fmt in enumerate(FORMATS):
        response = responses[4 + index]
        label = f"{name} serve {fmt}"
        if fmt == "pdf":
            check(f"{label} inline pdf is unsupported combination",
                  response.get("ok") is False and (response.get("error") or {}).get("code") == 1
                  and "path" in str((response.get("error") or {}).get("message", "")).lower(),
                  response)
        else:
            check(f"{label} refused", response.get("ok") is False and not (response.get("result")),
                  response)
            expect_not_refreshed_error(response.get("error"), label)
    # File destinations: every format including PDF must refuse and preserve sentinel.
    requests = [("open", {"path": document})]
    destinations = []
    for fmt in FORMATS:
        dest = sentinel_dir / f"out.{fmt}"
        dest.write_bytes(SENTINEL)
        destinations.append((fmt, dest))
        requests.append(("export", {"handle": 1, "format": fmt, "path": str(dest)}))
    for fmt in ("json", "json-report"):
        dest = sentinel_dir / f"out-{fmt}-exact.json"
        dest.write_bytes(SENTINEL)
        destinations.append((f"{fmt}-exact", dest))
        requests.append(("export", {"handle": 1, "format": fmt, "path": str(dest), "exact": True}))
    responses = serve_session(mad, case, home, requests)
    for index, (fmt, dest) in enumerate(destinations):
        response = responses[1 + index]
        label = f"{name} serve path {fmt}"
        check(f"{label} refused", response.get("ok") is False, response)
        expect_not_refreshed_error(response.get("error"), label)
        check(f"{label} sentinel preserved", dest.read_bytes() == SENTINEL, dest.read_bytes()[:80])
    check(f"{name} serve refusal leaves no staging", not staging_files(sentinel_dir),
          staging_files(sentinel_dir))
    # Unsupported exact combination is still a usage refusal before any result work.
    response = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("export", {"handle": 1, "format": "csv", "exact": True}),
    ])[1]
    check(f"{name} serve exact csv unsupported",
          response.get("ok") is False and (response.get("error") or {}).get("code") == 1
          and "exact" in str((response.get("error") or {}).get("message", "")).lower(), response)


def expect_success_exports(mad: Mad, case: Path, home: Path, doc: str, name: str,
                           populated: bool, describe: dict) -> None:
    keys, expected = expected_records(describe)
    out_dir = case / f"ok-{name}"
    out_dir.mkdir(exist_ok=True)
    outputs = {}
    for fmt in FORMATS:
        dest = out_dir / f"out.{fmt}"
        dest.write_bytes(SENTINEL)
        proc, payload = mad.json(["export", doc, "--cached", "--format", fmt,
                                  "--out", str(dest)], case, home)
        check(f"{name} cli {fmt} succeeds", proc.returncode == 0 and payload.get("ok") is True
              and dest.read_bytes() != SENTINEL,
              f"exit {proc.returncode}: {str(payload)[:260]}")
        if proc.returncode == 0 and dest.exists():
            outputs[fmt] = dest.read_bytes()
    for fmt in ("json", "json-report"):
        dest = out_dir / f"out-{fmt}-exact.json"
        dest.write_bytes(SENTINEL)
        proc, payload = mad.json(["export", doc, "--cached", "--format", fmt, "--exact",
                                  "--out", str(dest)], case, home)
        check(f"{name} cli {fmt} exact succeeds", proc.returncode == 0 and payload.get("ok") is True
              and dest.read_bytes() != SENTINEL, f"exit {proc.returncode}: {str(payload)[:260]}")
        if proc.returncode == 0 and dest.exists():
            outputs[f"{fmt}-exact"] = dest.read_bytes()
    # CLI cached export via --generation (reviewed generation) works for both cases.
    cache_dir, receipt = find_cache(mad, case, home, doc)
    generation = receipt["generation"]
    dest = out_dir / "reviewed.csv"
    dest.write_bytes(SENTINEL)
    proc, payload = mad.json(["export", doc, "--generation", generation,
                              "--format", "csv", "--out", str(dest)], case, home)
    check(f"{name} reviewed generation export succeeds",
          proc.returncode == 0 and payload.get("ok") is True
          and dest.read_bytes() == outputs.get("csv"),
          f"exit {proc.returncode}: {str(payload)[:260]}")
    # serve captures match the CLI's own bytes for text formats.
    document = str(case / doc)
    requests = [("open", {"path": document})] + [
        ("export", {"handle": 1, "format": fmt}) for fmt in FORMATS if fmt != "pdf"]
    responses = serve_session(mad, case, home, requests)
    for index, fmt in enumerate([f for f in FORMATS if f != "pdf"]):
        response = responses[1 + index]
        data = (response.get("result") or {}).get("data", "")
        check(f"{name} serve {fmt} succeeds", response.get("ok") is True and len(data) > 0, response)
        if fmt in outputs:
            check(f"{name} serve {fmt} bytes equal CLI", data.encode("utf-8") == outputs[fmt],
                  f"serve {len(data.encode())} vs cli {len(outputs[fmt])}")
    # PDF via serve path.
    pdf_dest = out_dir / "serve.pdf"
    pdf_dest.write_bytes(SENTINEL)
    response = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("export", {"handle": 1, "format": "pdf", "path": str(pdf_dest)}),
    ])[1]
    check(f"{name} serve pdf path succeeds",
          response.get("ok") is True and pdf_dest.read_bytes().startswith(b"%PDF-"),
          response)
    # Structure and values.
    check(f"{name} outputs replaced identical sentinels", SENTINEL not in outputs.values(),
          list(outputs))
    csv_bytes = outputs.get("csv", b"")
    expected_csv_lines = [",".join(csv_field(k) for k in keys)]
    for record in (expected["records"] if populated else []):
        expected_csv_lines.append(",".join(
            csv_field("" if record[k] is None else str(record[k])) for k in keys))
    expected_csv = ("\r\n".join(expected_csv_lines) + "\r\n").encode("utf-8")
    check(f"{name} csv matches independent oracle", csv_bytes == expected_csv,
          f"got {csv_bytes[:220]!r} expected {expected_csv[:220]!r}")
    tsv_bytes = outputs.get("tsv", b"")
    expected_tsv_lines = ["\t".join(tsv_field(k) for k in keys)]
    for record in (expected["records"] if populated else []):
        expected_tsv_lines.append("\t".join(
            tsv_field("" if record[k] is None else str(record[k])) for k in keys))
    expected_tsv = ("\n".join(expected_tsv_lines) + "\n").encode("utf-8")
    check(f"{name} tsv matches independent oracle", tsv_bytes == expected_tsv,
          f"got {tsv_bytes[:220]!r} expected {expected_tsv[:220]!r}")
    text = outputs.get("text", b"").decode("utf-8", "replace")
    check(f"{name} text reports row count and schema",
          ("0 rows" if not populated else "3 rows") in text
          and f"{len(keys)} columns" in text
          and all(k in text for k in keys), text[:240])
    json_bytes = outputs.get("json", b"")
    try:
        obj = json.loads(json_bytes)
    except Exception as exc:
        obj = {"__error__": str(exc)}
    check(f"{name} json schema", obj.get("format") == "mad.report/1"
          and obj.get("query", {}).get("rowCount") == (len(ROWS) if populated else 0)
          and len(obj.get("rows", [])) == (len(ROWS) if populated else 0)
          and [c.get("key") for c in obj.get("columns", [])] == keys, str(obj)[:300])
    if populated:
        records = obj.get("rows", [])
        string_keys = [expected["key_by_name"][n] for n in ("region", "label", "note")]
        check(f"{name} json preserves text and NULL values",
              len(records) == 3
              and all(records[i][k] == expected["records"][i][k] for i in (0, 1, 2)
                      for k in string_keys),
              records[:2])
        check(f"{name} json numeric values",
              [r[expected["key_by_name"]["entry_id"]] for r in records] == [1001, 1002, 1003]
              and [r[expected["key_by_name"]["qty"]] for r in records] == [5, -2, 0]
              and records[1][expected["key_by_name"]["note"]] is None,
              records)
        check(f"{name} json raw decimal spelling preserved", b": 1250.00" in json_bytes, json_bytes[:300])
    json_report = outputs.get("json-report", b"")
    try:
        report = json.loads(json_report)
    except Exception as exc:
        report = {"__error__": str(exc)}
    pages = (report.get("report") or {}).get("pages")
    expected_row_count = len(ROWS) if populated else 0
    check(f"{name} json-report structure",
          report.get("query", {}).get("rowCount") == expected_row_count, str(report)[:200])
    check(f"{name} json-report rows and pages",
          len(report.get("rows", [])) == (len(ROWS) if populated else 0)
          and isinstance(pages, list) and len(pages) > 0
          and any((s.get("type") in ("ReportHeader", "Body", "PageHeader"))
                  for p in pages for s in p.get("sections", [])),
          f"pages={len(pages) if isinstance(pages, list) else pages}")
    for fmt in ("json", "json-report"):
        exact = outputs.get(f"{fmt}-exact", b"")
        try:
            exact_obj = json.loads(exact)
        except Exception as exc:
            exact_obj = {"__error__": str(exc)}
        encodings = {c.get("encoding") for c in exact_obj.get("columns", [])}
        check(f"{name} exact {fmt} contract",
              exact_obj.get("format") == "mad.report/2"
              and len(exact_obj.get("rows", [])) == (len(ROWS) if populated else 0)
              and encodings and encodings <= {"decimal-string", "integer", "number",
                                              "boolean", "base64", "string"}
              and exact_obj.get("columns", [])[0].get("encoding") is not None,
              str(exact_obj)[:260])
        check(f"{name} exact {fmt} reports present",
              "report" in exact_obj if fmt == "json-report" else "report" not in exact_obj,
              exact_obj.keys())
        if populated:
            amount_key = expected["key_by_name"]["amount"]
            check(f"{name} exact {fmt} decimal string",
                  exact_obj["rows"][0][amount_key] == "1250.00"
                  and exact_obj["rows"][1][amount_key] == "-40.25",
                  exact_obj.get("rows", [])[:2])
    html = outputs.get("html", b"").decode("utf-8", "replace")
    check(f"{name} html structure", html.startswith("<!doctype html>")
          and '<div class="page"' in html
          and html.count('<div class="page"') >= 1, html[:160])
    flow = outputs.get("html-flow", b"").decode("utf-8", "replace")
    check(f"{name} html-flow structure",
          '<section data-type="ReportHeader"' in flow, flow[:200])
    if populated:
        check(f"{name} html carries values",
              "Alpha" in html and "1001" in html and "LabelDynamic" in html, html[:200])
        check(f"{name} html-flow carries values", "Alpha" in flow and "Café" in flow, flow[:200])
        check(f"{name} text carries values", "Alpha" in text and "Café" in text, text[:200])
    else:
        check(f"{name} zero-row rendered outputs carry no detail",
              "Alpha" not in html and "Alpha" not in flow and "Alpha" not in text,
              "detail value leaked into zero-row output")
    pdf = outputs.get("pdf", b"")
    check(f"{name} pdf structure", pdf.startswith(b"%PDF-1.4") and pdf.count(b"/Type /Page ") >= 1,
          pdf[:16])


def strip_modern_metadata(cache: Path, receipt: dict) -> None:
    for path in (cache / "generation.json",
                 cache / "publication-format.json",
                 cache / receipt["columnMapFile"],
                 cache / (receipt["generation"] + ".telemetry.json")):
        path.unlink(missing_ok=True)


def compose_fixture(mad: Mad, case: Path) -> tuple[Path, str, dict]:
    if case.exists():
        shutil.rmtree(case)
    case.mkdir(parents=True, exist_ok=True)
    home = case / "home"
    orders = [(1, "Alpha", "North", "120.00", "first"),
              (2, "Beta", "North", "230.50", None),
              (3, "Café", "South", "50.25", "unicode")]
    adjustments = [(1, "-5.00", "discount"), (1, "10.00", "bonus"),
                   (2, "1.50", "rounding"), (99, "999.00", "orphan")]
    con = sqlite3.connect(case / "orders.sqlite3")
    con.execute("CREATE TABLE orders(id INTEGER PRIMARY KEY, customer TEXT, region TEXT, "
                "amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT)")
    con.executemany("INSERT INTO orders VALUES (?,?,?,?,?)", orders)
    con.commit(); con.close()
    con = sqlite3.connect(case / "adjustments.sqlite3")
    con.execute("CREATE TABLE adjustments(order_id INTEGER, adjustment TEXT MAD_DECIMAL(12,2) NOT NULL, reason TEXT)")
    con.executemany("INSERT INTO adjustments VALUES (?,?,?)", adjustments)
    con.commit(); con.close()
    programs = {
        "orders": ("MADQL 1;\nSOURCE orders;\nQUERY orders ON orders AS\n"
                   "  SELECT o.id, o.customer, o.region, o.amount, o.note FROM orders AS o ORDER BY o.id ASC;\nROOT orders;\n"),
        "adjustments": ("MADQL 1;\nSOURCE adjustments;\nQUERY adjustments ON adjustments AS\n"
                        "  SELECT a.order_id, a.adjustment, a.reason FROM adjustments AS a ORDER BY a.order_id ASC;\nROOT adjustments;\n"),
    }
    for name, source in (("orders", "orders"), ("adjustments", "adjustments")):
        (case / f"{name}-bindings.json").write_text(json.dumps(
            {source: {"driver": "sqlite3", "file": f"{source}.sqlite3"}}), encoding="utf-8")
        (case / f"{name}-program.madql").write_text(programs[name], encoding="utf-8")
        for args in (["sources", "capture", "--bindings", f"{name}-bindings.json",
                      "--source", source, "--out", f"{name}.schema.json", "--json"],
                     ["madql", "save", f"{name}-program.madql", "--bindings", f"{name}-bindings.json",
                      "--snapshot", f"{name}.schema.json", "--out", f"{name}.mad", "--json"]):
            proc = mad.run(args, case, home)
            if proc.returncode != 0:
                raise RuntimeError(f"compose authoring failed: {proc.stdout} {proc.stderr}")
    manifest = {
        "version": 1,
        "inputs": {"orders": "orders.mad", "adjustments": "adjustments.mad"},
        "nodes": [{"name": "joined", "left": "orders", "right": "adjustments", "kind": "left",
                   "on": [{"leftKey": "id", "rightKey": "order_id"}],
                   "outputs": [{"input": "orders", "key": "id", "as": "order_id"},
                               {"input": "orders", "key": "customer", "as": "customer"},
                               {"input": "orders", "key": "region", "as": "region"},
                               {"input": "orders", "key": "amount", "as": "order_amount"},
                               {"input": "adjustments", "key": "adjustment", "as": "adjustment"},
                               {"input": "adjustments", "key": "reason", "as": "reason"}]}],
        "root": "joined",
    }
    (case / "compose.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    for cmd in (["compose", "check", "compose.json", "--json"],
                ["compose", "build", "compose.json", "--out", "Composed.mad", "--json"]):
        proc = mad.run(cmd, case, home)
        if proc.returncode != 0:
            raise RuntimeError(f"{cmd[0]} failed: {proc.stdout} {proc.stderr}")
    return home, "Composed.mad", {"orders": orders, "adjustments": adjustments}


def section_never_run(mad: Mad, work: Path) -> None:
    case = work / "A-never"
    home = author_case(case, True)
    save_document(mad, case, home)
    doc = "Doc.mad"
    describe = describe_columns(mad, case, home, doc)
    expect_never_run_cli(mad, case, home, doc, "populated")
    expect_never_run_serve(mad, case, home, doc, "populated")


def section_zero_and_populated(mad: Mad, work: Path) -> None:
    for name, populated in (("B-zero", False), ("C-populated", True)):
        case = work / name
        home = author_case(case, populated)
        save_document(mad, case, home)
        doc = "Doc.mad"
        proc, payload = mad.json(["refresh", doc], case, home)
        check(f"{name} refresh publishes", proc.returncode == 0 and payload.get("ok") is True
              and (payload.get("available") or {}).get("rowCount") == (len(ROWS) if populated else 0),
              payload)
        describe = describe_columns(mad, case, home, doc)
        expect_success_exports(mad, case, home, doc, name, populated, describe)
        if populated:
            original_csv = (case / "ok-C-populated" / "out.csv").read_bytes()
            (case / "ledger.sqlite3").write_bytes(b"not a sqlite database")
            proc, payload = mad.json(["refresh", doc], case, home)
            check("failed refresh reports failure", proc.returncode != 0 or payload.get("ok") is False,
                  payload)
            recovered = case / "recovered.csv"
            recovered.write_bytes(SENTINEL)
            proc, payload = mad.json(["export", doc, "--cached", "--format", "csv",
                                      "--out", str(recovered)], case, home)
            check("eligible prior result remains exportable after failed refresh",
                  proc.returncode == 0 and payload.get("ok") is True
                  and recovered.read_bytes() == original_csv, payload)


def section_refresh_first_live_export(mad: Mad, work: Path) -> None:
    for name, populated in (("A-live-populated", True), ("A-live-zero", False)):
        case = work / name
        home = author_case(case, populated)
        save_document(mad, case, home)
        doc = "Doc.mad"
        dest = case / "live.csv"
        dest.write_bytes(SENTINEL)
        proc, payload = mad.json(["export", doc, "--format", "csv", "--out", str(dest)], case, home)
        data = dest.read_bytes() if dest.exists() else b""
        if populated:
            check(f"{name} live export refreshes then succeeds",
                  proc.returncode == 0 and payload.get("ok") is True
                  and data.count(b"\r\n") == 4 and b"Alpha" in data,
                  f"exit {proc.returncode}: {str(payload)[:200]} {data[:120]!r}")
        else:
            check(f"{name} live export refreshes zero rows then exports normally",
                  proc.returncode == 0 and payload.get("ok") is True
                  and data.count(b"\r\n") == 1, f"exit {proc.returncode}: {str(payload)[:200]} {data[:120]!r}")
        proc, result = mad.json(["result", doc], case, home)
        check(f"{name} explicit live export leaves a readable result",
              proc.returncode == 0 and payload.get("ok") is True
              and result.get("ok") is True
              and result.get("rowCount") == (len(ROWS) if populated else 0), result)


def section_source_trace(mad: Mad, work: Path) -> None:
    case = work / "D-trace"
    home = author_case(case, True)
    save_document(mad, case, home)
    doc = "Doc.mad"
    document = str(case / doc)
    trace = case / "trace-pre.tsv"
    trace.write_text("", encoding="utf-8")
    responses = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("describe", {"handle": 1}),
        ("layout-model", {"handle": 1}),
        ("node-result", {"handle": 1, "summary": True}),
        ("export", {"handle": 1, "format": "json"}),
        ("export", {"handle": 1, "format": "html", "path": str(case / "never.html")}),
    ], extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    check("trace pre-refresh requests answered as expected",
          responses[0].get("ok") is True and responses[1].get("ok") is True
          and responses[2].get("ok") is True and responses[3].get("ok") is True
          and responses[4].get("ok") is False and responses[5].get("ok") is False,
          [r.get("ok") for r in responses])
    observed = trace.read_text(encoding="utf-8") if trace.exists() else ""
    check("never-run describe/node-result/export never open a source",
          "source-open" not in observed and "secret-acquire" not in observed, observed)
    # CLI cached export also stays offline.
    trace.write_text("", encoding="utf-8")
    proc = mad.run(["export", doc, "--cached", "--format", "csv", "--out", str(case / "x.csv")],
                   case, home, extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    observed = trace.read_text(encoding="utf-8") if trace.exists() else ""
    check("never-run CLI cached export refuses without source access",
          proc.returncode == 4 and "source-open" not in observed and "secret-acquire" not in observed,
          f"exit {proc.returncode}: {observed}")
    # Explicit refresh is the positive control.
    trace.write_text("", encoding="utf-8")
    responses = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("refresh", {"handle": 1}),
    ], extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    observed = trace.read_text(encoding="utf-8") if trace.exists() else ""
    check("explicit refresh opens the source",
          responses[0].get("ok") is True and responses[1].get("ok") is True
          and "source-open" in observed, f"{[r.get('ok') for r in responses]} trace={observed!r}")
    # Cache-only exports after refresh never revisit the source.
    trace.write_text("", encoding="utf-8")
    requests = [("open", {"path": document})] + [
        ("export", {"handle": 1, "format": fmt}) for fmt in FORMATS if fmt != "pdf"]
    responses = serve_session(mad, case, home, requests,
                              extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    observed = trace.read_text(encoding="utf-8") if trace.exists() else ""
    check("cache-only exports succeed offline with no source access",
          all(responses[i].get("ok") is True for i in range(len(requests)))
          and "source-open" not in observed and "secret-acquire" not in observed,
          f"trace={observed!r} ok={[r.get('ok') for r in responses]}")


def section_composition(mad: Mad, work: Path) -> None:
    case = work / "E-composed"
    home, doc_name, _ = compose_fixture(mad, case)
    doc = doc_name
    document = str(case / doc)
    proc, inspected = mad.json(["inspect", doc], case, home)
    ids = {q["name"]: q["id"] for q in inspected["document"]["queries"]}
    root, child = ids["joined"], ids["orders"]
    describe_root = describe_columns(mad, case, home, doc)
    check("composed root describe works before refresh",
          len(describe_root.get("columns") or []) == 6, describe_root)
    check("composed child describe works before refresh",
          len(describe_columns(mad, case, home, doc, child).get("columns") or []) == 5)
    # Never-run refused for root and child through serve, with the reason precedence.
    responses = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("export", {"handle": 1, "format": "json"}),
        ("export", {"handle": 1, "format": "html"}),
        ("export", {"handle": 1, "format": "json", "query": child}),
        ("export", {"handle": 1, "format": "csv", "query": child}),
        ("export", {"handle": 1, "format": "html", "query": child}),
        ("export", {"handle": 1, "format": "pdf", "query": child, "path": str(case / "child.pdf")}),
        ("export", {"handle": 1, "format": "json-report", "query": child}),
        ("export", {"handle": 1, "format": "json-report"}),
    ])
    check("composed serve open", responses[0].get("ok") is True, responses[0])
    expect_not_refreshed_error((responses[1].get("error") or {}), "composed root json never-run")
    expect_not_refreshed_error((responses[2].get("error") or {}), "composed root html never-run")
    for index, label in ((3, "json"), (4, "csv"), (5, "html"), (6, "pdf")):
        expect_not_refreshed_error((responses[index].get("error") or {}),
                                   f"composed child {label} never-run", 5, "node_not_refreshed")
    expect_not_refreshed_error((responses[7].get("error") or {}),
                               "composed child json-report never-run (node restriction)",
                               5, "node_unsupported")
    expect_not_refreshed_error((responses[8].get("error") or {}),
                               "composed root json-report never-run")
    # CLI cached never-run root and child refuse and preserve a sentinel.
    for label, query in (("root", None), ("child", child)):
        dest = case / f"never-{label}.csv"
        dest.write_bytes(SENTINEL)
        args = ["export", doc, "--cached", "--format", "csv", "--out", str(dest)]
        if query is not None:
            args += ["--query", str(query)]
        proc, payload = mad.json(args, case, home)
        error = payload.get("error") or {}
        check(f"composed CLI {label} never-run refused",
              proc.returncode == 4 and error.get("code") == "E_NO_RESULT"
              and error.get("reason") == "not_refreshed" and dest.read_bytes() == SENTINEL,
              f"exit {proc.returncode}: {payload}")
    # Refresh the composition and verify root/child values and the node restriction.
    proc, payload = mad.json(["refresh", doc], case, home)
    check("composed refresh publishes", proc.returncode == 0 and payload.get("ok") is True
          and payload.get("available", {}).get("rowCount") == 4, payload)
    child_dest = case / "child.csv"
    proc, payload = mad.json(["export", doc, "--cached", "--query", str(child),
                              "--format", "csv", "--out", str(child_dest)], case, home)
    check("composed CLI child populated export succeeds",
          proc.returncode == 0 and payload.get("ok") is True
          and child_dest.read_bytes().count(b"\r\n") == 4,  # header + 3 rows
          f"exit {proc.returncode}: {payload} rows={child_dest.read_bytes()[:120]!r}")
    root_dest = case / "root.json"
    proc, payload = mad.json(["export", doc, "--cached", "--format", "json",
                              "--out", str(root_dest)], case, home)
    root_obj = json.loads(root_dest.read_text(encoding="utf-8")) if root_dest.exists() else {}
    check("composed CLI root populated export succeeds",
          proc.returncode == 0 and payload.get("ok") is True
          and root_obj.get("query", {}).get("rowCount") == 4
          and len(root_obj.get("rows", [])) == 4
          and [c.get("key") for c in root_obj.get("columns", [])]
              == ["order_id", "customer", "region", "order_amount", "adjustment", "reason"],
          f"exit {proc.returncode}: {str(payload)[:200]}")
    rows = root_obj.get("rows", [])
    check("composed root rows preserve left-join NULLs and Unicode",
          len(rows) == 4
          and rows[0].get("customer") == "Alpha" and rows[0].get("reason") == "discount"
          and rows[1].get("customer") == "Alpha" and rows[1].get("reason") == "bonus"
          and rows[2].get("customer") == "Beta" and rows[2].get("reason") == "rounding"
          and rows[3].get("customer") == "Café"
          and rows[3].get("adjustment") is None and rows[3].get("reason") is None,
          rows)
    child_report_dest = case / "child-report.json"
    child_report_dest.write_bytes(SENTINEL)
    proc, payload = mad.json(["export", doc, "--cached", "--query", str(child),
                              "--format", "json-report", "--out", str(child_report_dest)], case, home)
    error = payload.get("error") or {}
    check("composed CLI child json-report restriction preserved after refresh",
          proc.returncode != 0 and "cannot export a specific node" in str(error.get("message", ""))
          and child_report_dest.read_bytes() == SENTINEL, f"exit {proc.returncode}: {payload}")
    responses = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("export", {"handle": 1, "format": "json"}),
        ("export", {"handle": 1, "format": "json", "query": child}),
        ("export", {"handle": 1, "format": "json-report", "query": child}),
        ("export", {"handle": 1, "format": "json-report"}),
        ("export", {"handle": 1, "format": "html", "query": child}),
    ])
    check("composed serve root/child exports succeed after refresh",
          responses[0].get("ok") is True
          and all(responses[i].get("ok") is True for i in (1, 2, 4, 5)),
          [r.get("ok") for r in responses])
    if responses[1].get("ok"):
        obj = json.loads(responses[1]["result"]["data"])
        check("composed serve root json values", obj.get("query", {}).get("rowCount") == 4
              and len(obj.get("rows", [])) == 4, str(obj)[:200])
    if responses[2].get("ok"):
        obj = json.loads(responses[2]["result"]["data"])
        check("composed serve child json values", obj.get("query", {}).get("rowCount") == 3,
              str(obj)[:200])
    expect_not_refreshed_error((responses[3].get("error") or {}),
                               "composed serve child json-report after refresh",
                               5, "node_unsupported")


def section_session_legacy_damaged(mad: Mad, work: Path) -> None:
    # Session-only preview result exports from memory and is not a publication.
    case = work / "F-session"
    home = author_case(case, True)
    save_document(mad, case, home)
    doc = "Doc.mad"
    document = str(case / doc)
    responses = serve_session(mad, case, home, [
        ("open", {"path": document}),
        ("refresh", {"handle": 1, "rows": 1}),
        ("export", {"handle": 1, "format": "json"}),
        ("export", {"handle": 1, "format": "csv"}),
    ])
    check("session preview refresh is unpublished",
          responses[1].get("ok") is True and (responses[1].get("result") or {}).get("published") is False
          and (responses[1].get("result") or {}).get("rowCount") == 1, responses[1])
    if responses[2].get("ok"):
        obj = json.loads(responses[2]["result"]["data"])
        check("session-only result exports from memory",
              len(obj.get("rows", [])) == 1 and obj.get("query", {}).get("rowCount") == 1,
              str(obj)[:200])
    else:
        check("session-only result exports from memory", False, responses[2])
    check("session-only csv export", responses[3].get("ok") is True
          and len(responses[3].get("result", {}).get("data", "")) > 0, responses[3])
    proc, payload = mad.json(["result", doc], case, home)
    check("session-only result never becomes a published result",
          proc.returncode == 4 and (payload.get("error") or {}).get("code") == "E_NO_RESULT", payload)

    # Supported legacy cache (modern metadata stripped) still exports, populated and empty.
    for name, populated in (("F-legacy-populated", True), ("F-legacy-zero", False)):
        legacy = work / name
        lhome = author_case(legacy, populated)
        save_document(mad, legacy, lhome)
        proc, payload = mad.json(["refresh", doc], legacy, lhome)
        if proc.returncode != 0 or not payload.get("ok"):
            raise RuntimeError(f"legacy refresh failed: {payload}")
        cache, receipt = find_cache(mad, legacy, lhome, doc)
        strip_modern_metadata(cache, receipt)
        dest = legacy / "legacy.csv"
        dest.write_bytes(SENTINEL)
        proc, payload = mad.json(["export", doc, "--cached", "--format", "csv",
                                  "--out", str(dest)], legacy, lhome)
        check(f"{name} CLI export succeeds",
              proc.returncode == 0 and payload.get("ok") is True and dest.read_bytes() != SENTINEL,
              f"exit {proc.returncode}: {payload}")
        response = serve_session(mad, legacy, lhome, [
            ("open", {"path": str(legacy / doc)}),
            ("export", {"handle": 1, "format": "json"}),
            ("export", {"handle": 1, "format": "html"}),
        ])
        check(f"{name} serve exports succeed",
              all(r.get("ok") is True for r in response)
              and len((response[1].get("result") or {}).get("data", "")) > 0
              and len((response[2].get("result") or {}).get("data", "")) > 0,
              [r.get("error") for r in response])

    # Known-damaged modern publication keeps its refusal and preserves the sentinel.
    damage = work / "G-damaged"
    dhome = author_case(damage, True)
    save_document(mad, damage, dhome)
    proc, payload = mad.json(["refresh", doc], damage, dhome)
    if proc.returncode != 0 or not payload.get("ok"):
        raise RuntimeError(f"damaged fixture refresh failed: {payload}")
    cache, receipt = find_cache(mad, damage, dhome, doc)
    (cache / "generation.json").write_text("{", encoding="utf-8")
    sentinel_dir = damage / "damaged-out"
    sentinel_dir.mkdir(exist_ok=True)
    for fmt, exact in (("csv", False), ("json-exact", True), ("html", False), ("json-report", False)):
        actual = "json" if fmt == "json-exact" else fmt
        dest = sentinel_dir / f"out.{actual}"
        dest.write_bytes(SENTINEL)
        args = ["export", doc, "--cached", "--format", actual, "--out", str(dest)]
        if exact:
            args.append("--exact")
        proc, payload = mad.json(args, damage, dhome)
        error = payload.get("error") or {}
        check(f"damaged CLI {fmt} refuses with generation category",
              proc.returncode == 4 and error.get("code") == "E_GENERATION"
              and dest.read_bytes() == SENTINEL and not staging_files(sentinel_dir),
              f"exit {proc.returncode}: {payload}")
    dest = sentinel_dir / "serve.csv"
    dest.write_bytes(SENTINEL)
    responses = serve_session(mad, damage, dhome, [
        ("open", {"path": str(damage / doc)}),
        ("export", {"handle": 1, "format": "csv", "path": str(dest)}),
    ])
    check("damaged serve export refuses with query-failed category",
          responses[1].get("ok") is False and (responses[1].get("error") or {}).get("code") == 4
          and dest.read_bytes() == SENTINEL and not staging_files(sentinel_dir),
          responses)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or str(
        Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Mad(Path(args.mad))
    if not mad.binary.is_file():
        print(f"missing mad CLI: {mad.binary}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-export-eligibility-"))
    work.mkdir(parents=True, exist_ok=True)
    section_never_run(mad, work)
    section_refresh_first_live_export(mad, work)
    section_zero_and_populated(mad, work)
    section_source_trace(mad, work)
    section_composition(mad, work)
    section_session_legacy_damaged(mad, work)
    print(f"\n{PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
