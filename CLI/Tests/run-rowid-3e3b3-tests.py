#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3E.3B.3 row-id rendering tests.

Mutation testing for BUG-064: refresh synthetic cached results, rewrite the
published row file's SQLite rowids to sparse, 32-bit-boundary, signed-extreme
and negative values, then render offline from cache.  The visible report must
be byte-for-byte identical to the report rendered before the rowid rewrite.

Covers classic grouped documents and revision-5 MADQL documents, page
membership, aggregate and First/Last values, and HTML/JSON report exports.
Synthetic data only; every expectation comes from the rendered baseline or an
independent Python oracle, never from the implementation under test.
"""
from __future__ import annotations

import argparse
import bz2
import decimal
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

PASS = 0
FAIL = 0
REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"

# Row ids that straddle every representation boundary the code has boxed or
# formatted through: signed 32-bit, unsigned 32-bit, 2^53 and signed int64.
BOUNDARY_ROWIDS = [
    1,
    -1,
    2147483647,
    -2147483648,
    2147483648,
    -2147483649,
    4294967295,
    -4294967296,
    9007199254740992,
    9007199254740993,
    9007199254740995,
    9223372036854775807,
    -9223372036854775808,
]

CATEGORIES = ["Alpha", "Beta", "Gamma", "Delta"]
AMOUNTS = ["1.2500", "2.5000", "0.0000", "-3.7500", "10.0001", "7.8901"]


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1800]}")


def make_env(home: Path, tmp: Path) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    (home / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
    return {"HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(tmp), "TMP": str(tmp), "TEMP": str(tmp),
            "NO_COLOR": "1", "MAD_LOCALE": "en"}


def run(mad: Path, args: list[str], cwd: Path, env: dict, timeout: int = 120) -> subprocess.CompletedProcess:
    full = dict(os.environ)
    if MESSAGES.exists():
        full["MAD_CLI_MESSAGES"] = str(MESSAGES)
    full.update(env)
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=full,
                          stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, timeout=timeout)


def run_json(mad: Path, args: list[str], cwd: Path, env: dict,
             expect_exit: int | None = 0) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd, env)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1500], "__stderr__": proc.stderr[:1000]}
    if expect_exit is not None and proc.returncode != expect_exit:
        check(" ".join(args[:3]) + " exit", False,
              f"exit {proc.returncode} expected {expect_exit}: {proc.stdout[:800]} {proc.stderr[:500]}")
    return proc, payload


def export(mad: Path, work: Path, env: dict, doc: str, fmt: str, out: str) -> tuple[int, bytes]:
    proc, _ = run_json(mad, ["export", doc, "--cached", "--format", fmt,
                             "--out", out, "--json"], work, env, expect_exit=0)
    path = work / out
    return proc.returncode, path.read_bytes() if path.exists() else b""


def cache_files(work: Path) -> list[Path]:
    return sorted(p for p in (work / "home").rglob("*.maddb"))


def published_row_files(mad: Path, work: Path, env: dict, document: str) -> list[Path]:
    """Locate the published row database through inspect so GNUstep's cache root works."""
    proc, payload = run_json(mad, ["inspect", document, "--json"], work, env, expect_exit=None)
    cache = payload.get("cache") if isinstance(payload, dict) else None
    if isinstance(cache, dict):
        path = cache.get("path") or ""
        generation = cache.get("generation") or ""
        if path:
            directory = Path(path).parent
            if generation:
                candidate = directory / f"{generation}.maddb"
                if candidate.is_file():
                    return [candidate]
            if directory.is_dir():
                found = sorted(directory.glob("*.maddb"))
                if found:
                    return found
    return cache_files(work)


def row_table(connection: sqlite3.Connection) -> str:
    names = [row[0] for row in connection.execute(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")
        if not row[0].startswith("sqlite_")]
    row_tables = [name for name in names if name.startswith("t")]
    if len(row_tables) != 1:
        raise RuntimeError(f"expected one row table, found {row_tables}")
    return row_tables[0]


def mutate_rowids(mad: Path, work: Path, env: dict, document: str, expected_rows: int) -> list[int]:
    files = published_row_files(mad, work, env, document)
    if len(files) != 1:
        raise RuntimeError(f"expected one row database, found {files}")
    connection = sqlite3.connect(files[0])
    table = row_table(connection)
    old_ids = [row[0] for row in connection.execute(
        f'SELECT rowid FROM "{table}" ORDER BY rowid')]
    if len(old_ids) != expected_rows:
        raise RuntimeError(f"expected {expected_rows} rows, found {len(old_ids)}")
    if len(old_ids) > len(BOUNDARY_ROWIDS):
        extra = len(old_ids) - len(BOUNDARY_ROWIDS)
        targets = list(BOUNDARY_ROWIDS)
        base = 9007199254742000000
        for index in range(extra):
            targets.append(base + index * 2)
    else:
        targets = list(BOUNDARY_ROWIDS[:len(old_ids)])
    if len(set(targets)) != len(targets):
        raise RuntimeError("duplicate target rowids")
    # Rewrite in ascending old-rowid order to ascending target order so the
    # cache's implicit rowid tie order (and therefore visible detail order) is
    # preserved; only the numeric representation changes.
    targets.sort()
    # Two-phase rewrite keeps every intermediate id unique and outside the final set.
    temporary = [8_000_000_000_000_000_000 + index for index in range(len(old_ids))]
    if any(value > 9223372036854775807 for value in temporary):
        raise RuntimeError("temporary rowid overflow")
    connection.execute("BEGIN")
    for old, temp in zip(old_ids, temporary):
        connection.execute(f'UPDATE "{table}" SET rowid = ? WHERE rowid = ?', (temp, old))
    for temp, target in zip(temporary, targets):
        connection.execute(f'UPDATE "{table}" SET rowid = ? WHERE rowid = ?', (target, temp))
    connection.commit()
    stored = sorted(row[0] for row in connection.execute(f'SELECT rowid FROM "{table}"'))
    connection.close()
    if stored != sorted(targets):
        raise RuntimeError(f"rowid rewrite mismatch: {stored[:5]} != {sorted(targets)[:5]}")
    return targets


def report_records(payload: dict) -> list[dict]:
    records = []
    for page in payload.get("report", {}).get("pages", []):
        for section in page.get("sections", []):
            lines = []
            for row in section.get("rows", []):
                for line in row.get("lines", []):
                    lines.append({"kind": line.get("kind"), "text": line.get("text"),
                                  "frame": line.get("frame") or [0, 0, 0, 0]})
            records.append({"page": page.get("index", 0) + 1, "type": section.get("type"),
                            "groupLevel": section.get("groupLevel"), "lines": lines})
    return records


def section_pairs(section: dict) -> dict[str, str]:
    rows: dict[int, list[tuple[float, str, str]]] = {}
    for line in section["lines"]:
        text = line.get("text")
        if text is None:
            continue
        frame = line["frame"]
        rows.setdefault(round(frame[1]), []).append((frame[0], line.get("kind") or "", text))
    pairs: dict[str, str] = {}
    for entries in rows.values():
        entries.sort(key=lambda item: item[0])
        for x, kind, text in entries:
            if kind != "LabelStatic":
                continue
            value = next((entry[2] for entry in entries
                          if entry[1] == "Aggregate" and entry[0] > x), None)
            if value is not None:
                pairs[text] = value
    return pairs


def body_values(section: dict) -> list[str]:
    return [line["text"] if line.get("text") is not None else ""
            for line in section["lines"] if line.get("kind") == "LabelDynamic"]


def report_pairs(payload: dict) -> dict[str, set[str]]:
    result: dict[str, set[str]] = {}
    for record in report_records(payload):
        for name, value in section_pairs(record).items():
            result.setdefault(name, set()).add(value)
    return result


def verify_page_aggregates(payload: dict, first_label: str, last_label: str,
                           value_index: int, width: int) -> tuple[bool, str]:
    records = report_records(payload)
    pages = sorted({record["page"] for record in records})
    for page in pages:
        bodies = [r for r in records if r["page"] == page and r["type"] == "Body"]
        footers = [r for r in records if r["page"] == page and r["type"] == "PageFooter"]
        values = []
        for body in bodies:
            dynamic = body_values(body)
            for start in range(0, len(dynamic), width):
                values.append(dynamic[start:start + width])
        if not values:
            continue
        expected_first = values[0][value_index] if len(values[0]) > value_index else ""
        expected_last = values[-1][value_index] if len(values[-1]) > value_index else ""
        pairs: dict[str, str] = {}
        for footer in footers:
            pairs.update(section_pairs(footer))
        if first_label in pairs and pairs[first_label] != expected_first:
            return False, f"page {page}: {first_label}={pairs[first_label]!r} != {expected_first!r}"
        if last_label in pairs and pairs[last_label] != expected_last:
            return False, f"page {page}: {last_label}={pairs[last_label]!r} != {expected_last!r}"
    return True, ""


def layout_init(mad: Path, work: Path, env: dict, doc: Path) -> dict:
    out = f"{doc.stem}.init.layout.json"
    proc, _ = run_json(mad, ["layout", "init", doc.name, "--style", "table", "--out", out, "--json"],
                       work, env)
    check(f"layout init {doc.stem}", proc.returncode == 0, proc.stdout + proc.stderr)
    return json.loads((work / out).read_text(encoding="utf-8"))


def field_key(init: dict, name: str) -> str:
    for field in init["fields"]:
        if field["name"] == name:
            return field["key"]
    raise KeyError(name)


def add_element(layout: dict, sections: dict, kind: str, section: str,
                x: float, y: float, w: float, h: float, **extra) -> None:
    layout["elements"].append({
        "id": max([e["id"] for e in layout["elements"]] or [0]) + 1,
        "kind": kind, "section": sections[section]["id"],
        "frame": {"x": x, "y": y, "width": w, "height": h},
        "style": {"size": 9}, **extra,
    })


def add_aggregate(layout: dict, sections: dict, section: str, x: float, y: float,
                  w: float, h: float, function: str, field: str, scope: str,
                  group: int | None = None) -> None:
    spec = {"function": function, "field": field, "scope": scope}
    if group is not None:
        spec["group"] = group
    add_element(layout, sections, "aggregate", section, x, y, w, h, aggregate=spec)


def apply_layout(mad: Path, work: Path, env: dict, base: Path, layout: dict, out_name: str) -> Path:
    model = work / f"{base.stem}.rowid.layout.json"
    model.write_text(json.dumps(layout, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    proc, payload = run_json(mad, ["layout", "check", model.name, "--against", base.name, "--json"],
                             work, env)
    check(f"layout check {out_name}", proc.returncode == 0 and payload.get("valid") is True,
          proc.stdout + proc.stderr)
    out = work / out_name
    proc, _ = run_json(mad, ["layout", "apply", model.name, "--against", base.name,
                             "--out", out.name, "--json"], work, env)
    check(f"layout apply {out_name}", proc.returncode == 0, proc.stdout + proc.stderr)
    return out


def verify_classic(mad: Path, work: Path, env: dict) -> None:
    source = REPO_ROOT / "Samples" / "Reports" / "Chinook-Grouped.mad"
    db_source = REPO_ROOT / "Samples" / "Reports" / "chinook.sqlite3"
    if not source.exists() or not db_source.exists():
        print("skip classic report: tracked Chinook sample is absent")
        return
    classic = work / "Chinook-Grouped.mad"
    shutil.copy2(source, classic)
    shutil.copy2(db_source, work / "chinook.sqlite3")
    proc, _ = run_json(mad, ["layout", "emit", classic.name, "--out", "classic.layout.json", "--json"],
                       work, env)
    check("classic layout emit", proc.returncode == 0, proc.stdout + proc.stderr)
    layout = json.loads((work / "classic.layout.json").read_text(encoding="utf-8"))
    sections = {s["type"]: s for s in layout["sections"]}
    for section in layout["sections"]:
        if section["type"] in ("group-footer", "page-footer", "report-footer"):
            section["height"] = max(section["height"], 56)
    fields = {f["name"]: f["key"] for f in layout["fields"]}
    total_key = fields["Total"]
    invoice_key = fields["InvoiceId"]
    # Report footer: FIRST/LAST, SUM and COUNT.
    add_element(layout, sections, "static-label", "report-footer", 6, 2, 54, 14, text="RFIDFIRST")
    add_aggregate(layout, sections, "report-footer", 62, 2, 100, 14, "first", invoice_key, "report")
    add_element(layout, sections, "static-label", "report-footer", 170, 2, 52, 14, text="RFIDLAST")
    add_aggregate(layout, sections, "report-footer", 224, 2, 100, 14, "last", invoice_key, "report")
    add_element(layout, sections, "static-label", "report-footer", 332, 2, 50, 14, text="RFFIRST")
    add_aggregate(layout, sections, "report-footer", 384, 2, 100, 14, "first", total_key, "report")
    add_element(layout, sections, "static-label", "report-footer", 6, 18, 50, 14, text="RFLAST")
    add_aggregate(layout, sections, "report-footer", 58, 18, 100, 14, "last", total_key, "report")
    add_element(layout, sections, "static-label", "report-footer", 166, 18, 50, 14, text="RFSUM")
    add_aggregate(layout, sections, "report-footer", 218, 18, 100, 14, "sum", total_key, "report")
    add_element(layout, sections, "static-label", "report-footer", 326, 18, 56, 14, text="RFCOUNT")
    add_aggregate(layout, sections, "report-footer", 384, 18, 60, 14, "count", invoice_key, "report")
    # Page footer: FIRST/LAST on the same page.
    add_element(layout, sections, "static-label", "page-footer", 6, 2, 52, 14, text="PFFIRST")
    add_aggregate(layout, sections, "page-footer", 60, 2, 100, 14, "first", total_key, "page")
    add_element(layout, sections, "static-label", "page-footer", 170, 2, 50, 14, text="PFLAST")
    add_aggregate(layout, sections, "page-footer", 222, 2, 100, 14, "last", total_key, "page")
    add_element(layout, sections, "static-label", "page-footer", 6, 18, 54, 14, text="PFIDFIRST")
    add_aggregate(layout, sections, "page-footer", 62, 18, 100, 14, "first", invoice_key, "page")
    # Group footer: FIRST/LAST, SUM and COUNT through the group-key row query.
    add_element(layout, sections, "static-label", "group-footer", 6, 2, 52, 14, text="GFFIRST")
    add_aggregate(layout, sections, "group-footer", 60, 2, 100, 14, "first", total_key, "group", 1)
    add_element(layout, sections, "static-label", "group-footer", 170, 2, 50, 14, text="GFLAST")
    add_aggregate(layout, sections, "group-footer", 222, 2, 100, 14, "last", total_key, "group", 1)
    add_element(layout, sections, "static-label", "group-footer", 6, 18, 50, 14, text="GFSUM")
    add_aggregate(layout, sections, "group-footer", 58, 18, 100, 14, "sum", total_key, "group", 1)
    add_element(layout, sections, "static-label", "group-footer", 170, 18, 56, 14, text="GFCOUNT")
    add_aggregate(layout, sections, "group-footer", 228, 18, 60, 14, "count", invoice_key, "group", 1)
    doc = apply_layout(mad, work, env, classic, layout, "classic_rowid.mad")
    proc, refresh = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("classic rowid refresh", proc.returncode == 0 and
          refresh.get("available", {}).get("rowCount") == 412, proc.stdout + proc.stderr)
    source_db = sqlite3.connect(work / "chinook.sqlite3")
    sql_count, sql_sum = source_db.execute("SELECT COUNT(*), SUM(Total) FROM Invoice").fetchone()
    source_db.close()
    # Offline evidence: remove the source database after publication.
    (work / "chinook.sqlite3").unlink()
    rc_before_json, before_json = export(mad, work, env, doc.name, "json-report", "classic_before.json")
    rc_before_html, before_html = export(mad, work, env, doc.name, "html", "classic_before.html")
    check("classic cached baseline exports", rc_before_json == 0 and rc_before_html == 0 and
          len(before_json) > 0 and len(before_html) > 0)
    payload = json.loads(before_json)
    records = report_records(payload)
    bodies = [r for r in records if r["type"] == "Body"]
    pages = sorted({r["page"] for r in records})
    check("classic renders 412 detail rows across contiguous pages",
          len(bodies) == 412 and len(pages) > 1 and pages == list(range(1, len(pages) + 1)),
          (len(bodies), pages))
    pairs = report_pairs(payload)
    body_records = [r for r in records if r["type"] == "Body"]
    first_detail = body_values(body_records[0])
    last_detail = body_values(body_records[-1])
    check("classic report FIRST/LAST match the first and last detail rows",
          len(first_detail) == 3 and len(last_detail) == 3 and
          pairs.get("RFIDFIRST") == {first_detail[0]} and
          pairs.get("RFIDLAST") == {last_detail[0]} and
          pairs.get("RFFIRST") == {first_detail[2]} and
          pairs.get("RFLAST") == {last_detail[2]},
          (pairs, first_detail, last_detail))
    check("classic report SUM/COUNT match independent SQLite totals",
          pairs.get("RFCOUNT") == {"412"} and
          pairs.get("RFSUM") == {f"{decimal.Decimal(str(sql_sum)):.2f}"} and sql_count == 412,
          (pairs.get("RFSUM"), sql_sum))
    ok, detail = verify_page_aggregates(payload, "PFFIRST", "PFLAST", 2, 3)
    check("classic page FIRST/LAST match the visible page rows", ok, detail)
    # Mutate the published row file's rowids.
    targets = mutate_rowids(mad, work, env, doc.name, 412)
    check("classic rowids rewritten to sparse/boundary/extreme values",
          len(targets) == 412 and 9007199254740993 in targets and -9223372036854775808 in targets)
    rc_after_json, after_json = export(mad, work, env, doc.name, "json-report", "classic_after.json")
    rc_after_html, after_html = export(mad, work, env, doc.name, "html", "classic_after.html")
    check("classic mutated-rowid exports succeed", rc_after_json == 0 and rc_after_html == 0)
    check("classic mutated-rowid JSON report is byte-identical", before_json == after_json)
    check("classic mutated-rowid HTML is byte-identical", before_html == after_html)
    payload_after = json.loads(after_json) if after_json else {}
    records_after = report_records(payload_after)
    bodies_after = [r for r in records_after if r["type"] == "Body"]
    pages_after = sorted({r["page"] for r in records_after})
    check("classic page membership unchanged after rowid rewrite",
          len(bodies_after) == 412 and pages_after == pages, (len(bodies_after), pages_after))
    check("classic aggregate/First/Last values unchanged after rowid rewrite",
          report_pairs(payload_after) == pairs, report_pairs(payload_after))


def verify_revision5(mad: Path, work: Path, env: dict) -> None:
    db = work / "orders.sqlite3"
    if db.exists():
        db.unlink()
    connection = sqlite3.connect(db)
    connection.execute("CREATE TABLE orders ("
                       "id INTEGER PRIMARY KEY, category TEXT, amount TEXT MAD_DECIMAL(18,4), "
                       "label TEXT)")
    rows = []
    for index in range(1, 41):
        category = CATEGORIES[(index - 1) % len(CATEGORIES)]
        amount = AMOUNTS[(index - 1) % len(AMOUNTS)]
        label = None if index in (7, 23) else f"label-{index:02d}"
        rows.append((index, category, amount, label))
        connection.execute("INSERT INTO orders VALUES (?,?,?,?)",
                           (index, category, amount, label))
    connection.commit()
    connection.close()
    (work / "orders-bindings.json").write_text(
        json.dumps({"src": {"driver": "sqlite3", "file": str(db)}}), encoding="utf-8")
    proc, _ = run_json(mad, ["sources", "capture", "--bindings", "orders-bindings.json",
                             "--source", "src", "--out", "orders-schema.json", "--json"], work, env)
    check("capture orders schema", proc.returncode == 0 and (work / "orders-schema.json").exists(),
          proc.stdout + proc.stderr)
    sql = ("SELECT o.id AS id, o.category AS category, o.amount AS amount, o.label AS label\n"
           "FROM orders AS o\nORDER BY o.id ASC;\n")
    (work / "orders.madql").write_text(sql, encoding="utf-8")
    proc, payload = run_json(mad, ["madql", "save", "orders.madql", "--bindings", "orders-bindings.json",
                                   "--snapshot", "orders-schema.json", "--out", "orders.mad", "--json"],
                             work, env)
    check("save revision-5 MADQL orders document",
          proc.returncode == 0 and payload.get("ok") is True, proc.stdout + proc.stderr)
    doc = work / "orders.mad"
    # Verify the revision-5 program marker in the portable store.
    data = doc.read_bytes()
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(data[16:])), mode="r:") as archive:
        members = {member.name: member for member in archive.getmembers()}
        store_file = archive.extractfile(members["StoreContent/store.sqlite"])
        store_path = work / "orders-store.sqlite"
        store_path.write_bytes(store_file.read())
    store = sqlite3.connect(store_path)
    marker = store.execute("SELECT formatVersion, languageVersion FROM RptqMADQLProgram").fetchone()
    store.close()
    store_path.unlink()
    check("orders document is revision-5 MADQL (formatVersion 1)",
          marker is not None and marker[0] == 1, marker)
    init = layout_init(mad, work, env, doc)
    keys = {name: field_key(init, name) for name in ("id", "category", "amount", "label")}
    layout = {"version": init.get("version", 1), "document": init["document"],
              "fields": init["fields"], "sections": list(init["sections"]),
              "groups": [], "elements": []}
    sections = {s["type"]: s for s in layout["sections"]}
    for section in layout["sections"]:
        if section["type"] == "detail":
            section["height"] = 60
        elif section["type"] in ("page-footer", "report-footer", "report-header", "page-header"):
            section["height"] = 54
    next_section = max(s["id"] for s in layout["sections"]) + 1
    group_header = {"id": next_section, "type": "group-header", "height": 34, "visible": True,
                    "pageBreak": False, "group": 1, "groupField": keys["category"]}
    group_footer = {"id": next_section + 1, "type": "group-footer", "height": 34, "visible": True,
                    "pageBreak": False, "group": 1, "groupField": keys["category"]}
    layout["sections"].extend([group_header, group_footer])
    sections["group-header"] = group_header
    sections["group-footer"] = group_footer
    layout["groups"].append({"index": 1, "field": keys["category"],
                             "sections": [group_header["id"], group_footer["id"]],
                             "sort": 0, "weight": 0})
    detail = sections["detail"]
    for element in layout["elements"]:
        if element.get("section") == detail["id"] and element.get("kind") == "data-field":
            element["frame"] = {"x": element["frame"]["x"], "y": 4,
                                "width": element["frame"]["width"], "height": 18}
    add_element(layout, sections, "group-key", "group-header", 6, 4, 90, 16, group=1)
    add_element(layout, sections, "data-field", "detail", 6, 4, 40, 18, field=keys["id"], text="[id]")
    add_element(layout, sections, "data-field", "detail", 60, 4, 80, 18, field=keys["category"],
                text="[category]")
    add_element(layout, sections, "data-field", "detail", 150, 4, 110, 18, field=keys["amount"],
                text="[amount]")
    add_element(layout, sections, "data-field", "detail", 270, 4, 120, 18, field=keys["label"],
                text="[label]")
    # Avoid duplicate table-generated data-field elements: keep only the ones added above.
    table_detail = [e for e in layout["elements"]
                    if e.get("section") == detail["id"] and e.get("kind") == "data-field"]
    # The table layout may already contain data fields; keep the explicit set just added.
    explicit_ids = {e["id"] for e in table_detail[-4:]}
    layout["elements"] = [e for e in layout["elements"]
                          if not (e.get("section") == detail["id"] and e.get("kind") == "data-field"
                                  and e["id"] not in explicit_ids)]
    add_element(layout, sections, "static-label", "report-footer", 6, 2, 54, 14, text="RFIDFIRST")
    add_aggregate(layout, sections, "report-footer", 62, 2, 90, 14, "first", keys["id"], "report")
    add_element(layout, sections, "static-label", "report-footer", 160, 2, 52, 14, text="RFIDLAST")
    add_aggregate(layout, sections, "report-footer", 214, 2, 90, 14, "last", keys["id"], "report")
    add_element(layout, sections, "static-label", "report-footer", 310, 2, 52, 14, text="RFFIRST")
    add_aggregate(layout, sections, "report-footer", 364, 2, 90, 14, "first", keys["amount"], "report")
    add_element(layout, sections, "static-label", "report-footer", 6, 18, 50, 14, text="RFLAST")
    add_aggregate(layout, sections, "report-footer", 58, 18, 90, 14, "last", keys["amount"], "report")
    add_element(layout, sections, "static-label", "report-footer", 154, 18, 50, 14, text="RFSUM")
    add_aggregate(layout, sections, "report-footer", 206, 18, 100, 14, "sum", keys["amount"], "report")
    add_element(layout, sections, "static-label", "page-footer", 6, 2, 52, 14, text="PFFIRST")
    add_aggregate(layout, sections, "page-footer", 60, 2, 100, 14, "first", keys["amount"], "page")
    add_element(layout, sections, "static-label", "page-footer", 170, 2, 50, 14, text="PFLAST")
    add_aggregate(layout, sections, "page-footer", 222, 2, 100, 14, "last", keys["amount"], "page")
    add_element(layout, sections, "static-label", "group-footer", 6, 2, 52, 14, text="GFFIRST")
    add_aggregate(layout, sections, "group-footer", 60, 2, 100, 14, "first", keys["amount"], "group", 1)
    add_element(layout, sections, "static-label", "group-footer", 170, 2, 50, 14, text="GFLAST")
    add_aggregate(layout, sections, "group-footer", 222, 2, 100, 14, "last", keys["amount"], "group", 1)
    out = apply_layout(mad, work, env, doc, layout, "orders_rowid.mad")
    proc, refresh = run_json(mad, ["refresh", out.name, "--json"], work, env)
    check("revision-5 rowid refresh", proc.returncode == 0 and
          refresh.get("available", {}).get("rowCount") == 40, proc.stdout + proc.stderr)
    db.unlink()
    rc_before_json, before_json = export(mad, work, env, out.name, "json-report", "orders_before.json")
    rc_before_html, before_html = export(mad, work, env, out.name, "html", "orders_before.html")
    check("revision-5 cached baseline exports", rc_before_json == 0 and rc_before_html == 0 and
          len(before_json) > 0 and len(before_html) > 0)
    payload = json.loads(before_json)
    records = report_records(payload)
    bodies = [r for r in records if r["type"] == "Body"]
    pages = sorted({r["page"] for r in records})
    check("revision-5 renders 40 detail rows on multiple pages",
          len(bodies) == 40 and len(pages) > 1, (len(bodies), pages))
    # Independent oracle from source rows: traversal order for no explicit query groups is
    # cache order by the document's groups (category then rowid, i.e. source id order).
    ordered = sorted(rows, key=lambda row: (row[1].lower(), row[0]))
    fmt = lambda value: f"{decimal.Decimal(value):.4f}"
    pairs = report_pairs(payload)
    check("revision-5 report FIRST/LAST match independent row order",
          pairs.get("RFIDFIRST") == {str(ordered[0][0])} and
          pairs.get("RFIDLAST") == {str(ordered[-1][0])} and
          pairs.get("RFFIRST") == {fmt(ordered[0][2])} and
          pairs.get("RFLAST") == {fmt(ordered[-1][2])}, pairs)
    total = sum(decimal.Decimal(row[2]) for row in ordered)
    check("revision-5 report SUM matches independent exact decimal oracle",
          pairs.get("RFSUM") == {f"{total:.4f}"}, pairs.get("RFSUM"))
    ok, detail = verify_page_aggregates(payload, "PFFIRST", "PFLAST", 2, 4)
    check("revision-5 page FIRST/LAST match the visible page rows", ok, detail)
    targets = mutate_rowids(mad, work, env, out.name, 40)
    check("revision-5 rowids rewritten to sparse/boundary/extreme values",
          len(targets) == 40 and 9007199254740993 in targets and -9223372036854775808 in targets)
    rc_after_json, after_json = export(mad, work, env, out.name, "json-report", "orders_after.json")
    rc_after_html, after_html = export(mad, work, env, out.name, "html", "orders_after.html")
    check("revision-5 mutated-rowid exports succeed", rc_after_json == 0 and rc_after_html == 0)
    check("revision-5 mutated-rowid JSON report is byte-identical", before_json == after_json)
    check("revision-5 mutated-rowid HTML is byte-identical", before_html == after_html)
    payload_after = json.loads(after_json) if after_json else {}
    records_after = report_records(payload_after)
    bodies_after = [r for r in records_after if r["type"] == "Body"]
    pages_after = sorted({r["page"] for r in records_after})
    check("revision-5 page membership unchanged after rowid rewrite",
          len(bodies_after) == 40 and pages_after == pages, (len(bodies_after), pages_after))
    check("revision-5 aggregate/First/Last values unchanged after rowid rewrite",
          report_pairs(payload_after) == pairs, report_pairs(payload_after))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or str(REPO_ROOT / "Mac/build/mad-cli/mad"))
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    if not mad.is_file():
        print(f"missing mad CLI: {mad}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-rowid-"))
    work.mkdir(parents=True, exist_ok=True)
    # Each document family gets its own directory and cache namespace so the row
    # database lookup in mutate_rowids() sees exactly one published generation.
    classic_work = work / "classic"
    classic_work.mkdir(parents=True, exist_ok=True)
    verify_classic(mad, classic_work, make_env(classic_work / "home", classic_work / "tmp"))
    orders_work = work / "orders"
    orders_work.mkdir(parents=True, exist_ok=True)
    verify_revision5(mad, orders_work, make_env(orders_work / "home", orders_work / "tmp"))
    print(f"\nMADROWID {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
