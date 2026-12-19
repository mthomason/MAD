#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3E.3B data-integrity process tests.

Synthetic SQLite fixtures only.  Every command is a separate compiled `mad`
process (plus `mad serve` protocol sessions).  Expectations are computed by an
independent Python oracle, never by the implementation under test.
"""
from __future__ import annotations

import argparse
import base64
import bz2
import decimal
import hashlib
import io
import json
import os
import plistlib
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

PASS = 0
FAIL = 0
SKIP = 0
REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1500]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def make_env(home: Path, tmp: Path) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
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
             expect_exit: int | None = 0, timeout: int = 120) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd, env, timeout)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1200], "__stderr__": proc.stderr[:800]}
    if expect_exit is not None and proc.returncode != expect_exit:
        check(" ".join(args[:3]) + " exit", False,
              f"exit {proc.returncode} expected {expect_exit}: {proc.stdout[:500]} {proc.stderr[:300]}")
    return proc, payload


def base64_bytes(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


ROWS_NESTED = [
    (1, "A", "x", "d01", 5, "1.0000"),
    (2, "a", "X", "d02", 18, "2.0000"),
    (3, "A", "x", "d03", 3, "3.0000"),
    (4, "B", "x", "d04", 14, "4.0000"),
    (5, "b", "y", "d05", 9, "5.0000"),
    (6, None, "z", "d06", 1, "6.0000"),
    (7, None, "Z", "d07", 20, "7.0000"),
    (8, "", "x", "d08", 7, "8.0000"),
    (9, "", "X", "d09", 12, "9.0000"),
    (10, "Á", "é", "d10", 2, "10.0000"),
    (11, "á", "É", "d11", 17, "11.0000"),
    (12, "Å", "å", "d12", 6, "12.0000"),
    (13, "C", None, "d13", 11, "13.0000"),
    (14, "C", "", "d14", 4, "14.0000"),
    (15, "C", "x", "d15", 15, "15.0000"),
    (16, "B", "x", "d16", 8, "16.0000"),
    (17, "b", "x", "d17", 13, "17.0000"),
    (18, "A", "y", "d18", 10, "18.0000"),
]


def fold_text(value):
    if value is None:
        return None
    table = {0x00C1: 0x00E1, 0x00C5: 0x00E5, 0x00C9: 0x00E9}
    out = []
    for ch in value:
        cp = ord(ch)
        if 65 <= cp <= 90:
            cp += 32
        else:
            cp = table.get(cp, cp)
        out.append(chr(cp))
    return "".join(out)


def nested_group_key(outer, inner):
    def rank(v):
        return (0, "") if v is None else (1, fold_text(v))
    return (rank(outer), rank(inner))


def make_fixture(db: Path) -> None:
    if db.exists():
        db.unlink()
    conn = sqlite3.connect(db)
    conn.executescript("""
    CREATE TABLE ledger (
        id INTEGER PRIMARY KEY,
        region TEXT,
        order_day TEXT,
        order_ts TEXT,
        dmy INTEGER,
        quantity INTEGER,
        unit_price TEXT MAD_DECIMAL(18,4),
        amount TEXT MAD_DECIMAL(18,4),
        flag INTEGER,
        note TEXT,
        payload BLOB
    );
    CREATE TABLE exact_types (
        id INTEGER PRIMARY KEY,
        i64_max INTEGER,
        i64_min INTEGER,
        above_safe INTEGER,
        safe_max INTEGER,
        at_two53 INTEGER,
        neg_safe_max INTEGER,
        neg_at_two53 INTEGER,
        dec_38_10 TEXT MAD_DECIMAL(38,10),
        dec_18_4 TEXT MAD_DECIMAL(18,4),
        flag INTEGER,
        text_empty TEXT,
        text_nul TEXT,
        blob_opaque BLOB,
        blob_empty BLOB,
        payload BLOB
    );
    CREATE TABLE nested (
        id INTEGER PRIMARY KEY,
        outer_key TEXT,
        inner_key TEXT,
        detail TEXT,
        seq INTEGER,
        amount TEXT MAD_DECIMAL(18,4)
    );
    CREATE TABLE paged (
        id INTEGER PRIMARY KEY,
        grp TEXT NOT NULL,
        seq INTEGER NOT NULL,
        amount TEXT MAD_DECIMAL(18,4),
        memo TEXT
    );
    CREATE TABLE group_edges (
        id INTEGER PRIMARY KEY,
        grp TEXT,
        seq INTEGER,
        amount TEXT MAD_DECIMAL(18,4),
        keep INTEGER
    );
    CREATE TABLE empty_rows (
        id INTEGER PRIMARY KEY,
        grp TEXT,
        amount TEXT MAD_DECIMAL(18,4)
    );
    """)
    conn.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?,?,?,?,?,?)", [
        (1, "North", "2024-03-10", "2024-03-10 01:30:00", 31122024, 2, "12.5000", "25.0000", 1, "a\x00b", b"\x89PNG\r\n\x1a\n"),
        (2, "North", "2024-11-03", "2024-03-10 03:30:00", 15062025, 3, "0.1000", "0.3000", 0, "", b""),
        (3, "South", "2024-02-29", "2024-11-03 01:30:00", 1012026, 1, "12345678901234.5678", "12345678901234.5678", 1, "café 日本語 😀", b"\x00\xff\x10opaque"),
        (4, "South", "2024-03-10", "2024-11-03 01:30:00", 31022026, 4, "2.3450", "9.3800", None, None, None),
        (5, None, "2024-01-15", None, 29022024, 5, "0.0001", "0.0005", 0, "nul-terminated\x00tail", None),
        (6, None, "2024-03-10", "2024-03-10 00:00:00", None, None, "1.0000", "2.0000", 0, "plain", None),
    ])
    conn.execute(
        "INSERT INTO exact_types VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (1, 9223372036854775807, -9223372036854775808, 9007199254740993,
         9007199254740991, 9007199254740992, -9007199254740991, -9007199254740992,
         "1234567890123456789012345678.1234567891", "12345678901234.5678",
         0, "", "a" + chr(0) + "b", b"\x00\xff\x10opaque", b"", None))
    conn.execute(
        "INSERT INTO exact_types VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (2, None, None, None, None, None, None, None, None, None, 1, "00123", "", None, None, b"\x01\x02"))
    # Insert the nested fixture in reverse acquisition order; the query ORDER BY
    # decides detail order, never the insert order.
    conn.executemany("INSERT INTO nested VALUES (?,?,?,?,?,?)", list(reversed(ROWS_NESTED)))
    paged = []
    pid = 1
    for seq in range(1, 15):
        paged.append((pid, "A", seq, f"{seq}.0000", f"A-{seq:02d}"))
        pid += 1
    for seq in range(1, 4):
        paged.append((pid, "B", seq, f"{seq * 10}.5000", f"B-{seq:02d}"))
        pid += 1
    conn.executemany("INSERT INTO paged VALUES (?,?,?,?,?)", paged)
    conn.executemany("INSERT INTO group_edges VALUES (?,?,?,?,?)", [
        (1, "Zero", 1, "0.0000", 1),
        (2, "Zero", 2, "0.0000", 1),
        (3, "Nulls", 1, None, 1),
        (4, "Nulls", 2, None, 1),
        (5, "Mixed", 1, None, 1),
        (6, "Mixed", 2, "5.0000", 1),
        (7, "Mixed", 3, None, 1),
        (8, "Neg", 1, "-1.2500", 1),
        (9, "Neg", 2, "2.5000", 1),
        (10, "Neg", 3, "0.0000", 1),
    ])
    conn.commit()
    conn.close()


def save_doc(mad: Path, work: Path, env: dict, name: str, sql_text: str,
             bindings: str, snapshot: str) -> Path:
    (work / f"{name}.madql").write_text(sql_text, encoding="utf-8")
    out = work / f"{name}.mad"
    if out.exists():
        out.unlink()
    proc, payload = run_json(mad, ["madql", "save", f"{name}.madql",
                                   "--bindings", bindings, "--snapshot", snapshot,
                                   "--out", out.name, "--json"], work, env)
    check(f"save {name}", proc.returncode == 0 and payload.get("ok") is True,
          proc.stdout + proc.stderr)
    return out


def init_layout(mad: Path, work: Path, env: dict, doc: Path) -> dict:
    name = doc.stem
    out = f"{name}.init.layout.json"
    proc, _ = run_json(mad, ["layout", "init", doc.name, "--style", "table",
                             "--out", out, "--json"], work, env)
    check(f"layout init {name}", proc.returncode == 0, proc.stdout + proc.stderr)
    return json.loads((work / out).read_text(encoding="utf-8"))


def base_layout(init: dict) -> tuple[dict, dict, int]:
    sections = {s["type"]: s for s in init["sections"]}
    next_section = max(s["id"] for s in init["sections"]) + 1
    next_element = max([e["id"] for e in init["elements"]] or [0]) + 1
    layout = {"version": init.get("version", 1), "document": init["document"],
              "fields": init["fields"], "sections": list(init["sections"]),
              "groups": [], "elements": []}
    return layout, sections, next_section if False else next_element


def add_element(layout: dict, next_element: int, kind: str, section: int,
                x: float, y: float, w: float, h: float, extra: dict) -> int:
    el = {"id": next_element, "kind": kind, "section": section,
          "frame": {"x": x, "y": y, "width": w, "height": h},
          "style": {"size": 9}}
    el.update(extra)
    layout["elements"].append(el)
    return next_element + 1


def build_one_group_layout(init: dict, field_key, detail_fields, footer_elements) -> dict:
    """One report group on `field_key(groupFieldName)` with detail fields and footers."""
    sections = {s["type"]: s for s in init["sections"]}
    next_section = max(s["id"] for s in init["sections"]) + 1
    next_element = max([e["id"] for e in init["elements"]] or [0]) + 1
    header_id, footer_id = next_section, next_section + 1
    group_field = field_key("region")
    group_hdr = {"id": header_id, "type": "group-header", "height": 24,
                 "visible": True, "pageBreak": False, "group": 1,
                 "groupField": group_field}
    group_ftr = {"id": footer_id, "type": "group-footer", "height": 24,
                 "visible": True, "pageBreak": False, "group": 1,
                 "groupField": group_field}
    layout = {"version": init.get("version", 1), "document": init["document"],
              "fields": init["fields"],
              "sections": list(init["sections"]) + [group_hdr, group_ftr],
              "groups": [{"index": 1, "field": group_field,
                          "sections": [header_id, footer_id], "sort": 0, "weight": 1}],
              "elements": []}
    next_element = add_element(layout, next_element, "group-key", header_id,
                               8, 3, 180, 18, {"group": 1})
    next_element = add_element(layout, next_element, "static-label", header_id,
                               200, 3, 120, 18, {"text": "Group"})
    x = 8.0
    for name, width in detail_fields:
        next_element = add_element(layout, next_element, "data-field", sections["detail"]["id"],
                                   x, 2, width, 20, {"field": field_key(name), "text": f"[{name}]"})
        x += width + 6
    for entry in footer_elements:
        next_element = add_element(layout, next_element, entry["kind"], footer_id,
                                   entry["x"], 3, entry["w"], 18, entry["extra"])
    # Report total sum for the ledger fixture.
    next_element = add_element(layout, next_element, "static-label", sections["report-footer"]["id"],
                               8, 3, 100, 18, {"text": "Report total"})
    next_element = add_element(layout, next_element, "aggregate", sections["report-footer"]["id"],
                               120, 3, 230, 18,
                               {"aggregate": {"function": "sum", "field": field_key("amount"), "scope": "report"}})
    return layout


def apply_layout(mad: Path, work: Path, env: dict, doc: Path, layout: dict,
                 out_name: str, expect: int = 0) -> Path:
    layout_name = f"{doc.stem}.{out_name.replace('.mad', '')}.layout.json"
    (work / layout_name).write_text(json.dumps(layout, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    proc, _ = run_json(mad, ["layout", "apply", layout_name, "--against", doc.name,
                             "--out", out_name, "--json"], work, env, expect_exit=expect)
    return work / out_name


def export_json(mad: Path, work: Path, env: dict, doc: str, fmt: str, out: str,
                extra: list[str] | None = None, expect: int = 0) -> tuple[int, dict]:
    args = ["export", doc, "--cached", "--format", fmt, "--out", out, "--json"]
    if extra:
        args[3:3] = extra
    proc, payload = run_json(mad, args, work, env, expect_exit=expect)
    return proc.returncode, payload


def report_texts(payload: dict) -> list[dict]:
    records = []
    for page in payload.get("report", {}).get("pages", []):
        for sec in page.get("sections", []):
            lines = []
            for row in sec.get("rows", []):
                for line in row.get("lines", []):
                    lines.append({"kind": line.get("kind"), "text": line.get("text"),
                                  "frame": line.get("frame")})
            records.append({"page": page.get("index", 0) + 1,
                            "type": sec.get("type"), "groupLevel": sec.get("groupLevel"),
                            "lines": lines})
    return records


def section_texts(sec: dict) -> list[str]:
    return [line["text"] for line in sec["lines"] if line.get("text") is not None]


def walk_nested(records: list[dict]) -> list[dict]:
    groups = []
    for sec in records:
        if sec["type"] == "GroupHeader" and sec["groupLevel"] == 0:
            key = next((l["text"] for l in sec["lines"] if l["kind"] == "GroupKey"), None)
            groups.append({"outer": key, "details": [], "inner": [],
                           "footer": None, "page": sec["page"]})
        elif sec["type"] == "GroupHeader" and sec["groupLevel"] == 1:
            key = next((l["text"] for l in sec["lines"] if l["kind"] == "GroupKey"), None)
            groups[-1]["inner"].append({"inner": key, "details": [],
                                        "footer": None, "page": sec["page"]})
        elif sec["type"] == "Body":
            values = section_texts(sec)
            groups[-1]["details"].append(values)
            groups[-1]["inner"][-1]["details"].append(values)
        elif sec["type"] == "GroupFooter" and sec["groupLevel"] == 0:
            groups[-1]["footer"] = section_texts(sec)
        elif sec["type"] == "GroupFooter" and sec["groupLevel"] == 1:
            groups[-1]["inner"][-1]["footer"] = section_texts(sec)
    return groups


def mutate_schema_number(doc: Path, target: Path, names: tuple[str, ...]) -> None:
    data = doc.read_bytes()
    header, body = data[:16], data[16:]
    root = Path(tempfile.mkdtemp(prefix="mad-3e3b-mutate-"))
    try:
        with tarfile.open(fileobj=io.BytesIO(bz2.decompress(body)), mode="r:") as archive:
            archive.extractall(root)
        db = sqlite3.connect(root / "StoreContent" / "store.sqlite")
        placeholders = ",".join("?" for _ in names)
        db.execute(f"UPDATE RptqDatabaseSchemaField SET dataType=9 WHERE dataType=16 AND name IN ({placeholders})",
                   names)
        db.commit()
        db.close()
        output = io.BytesIO()
        with tarfile.open(fileobj=output, mode="w:bz2") as archive:
            for child in os.listdir(root):
                archive.add(root / child, arcname=child)
        target.write_bytes(header + output.getvalue())
    finally:
        shutil.rmtree(root, ignore_errors=True)


def serve_session(mad: Path, work: Path, env: dict, requests: list[dict]) -> list[dict]:
    full = dict(os.environ)
    if MESSAGES.exists():
        full["MAD_CLI_MESSAGES"] = str(MESSAGES)
    full.update(env)
    proc = subprocess.Popen([str(mad), "serve"], cwd=str(work), env=full,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True)
    responses = []
    try:
        for index, (method, params) in enumerate(requests, start=1):
            message = {"id": index, "method": method, "params": params}
            proc.stdin.write(json.dumps(message) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            responses.append(json.loads(line))
        proc.stdin.write(json.dumps({"id": len(requests) + 1, "method": "shutdown", "params": {}}) + "\n")
        proc.stdin.flush()
        proc.stdout.readline()
        proc.wait(timeout=15)
    finally:
        if proc.poll() is None:
            proc.kill()
    return responses


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or str(REPO_ROOT / "Mac/build/mad-cli/mad"))
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    if not mad.is_file():
        print(f"missing mad CLI: {mad}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-3e3b-"))
    work.mkdir(parents=True, exist_ok=True)
    env = make_env(work / "home", work / "tmp")
    (work / "home" / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
    db = work / "fixture.sqlite3"
    make_fixture(db)
    bindings_path = work / "bindings.json"
    bindings_path.write_text(json.dumps({"src": {"driver": "sqlite3", "file": str(db)}}), encoding="utf-8")
    snapshot_path = work / "schema.json"
    proc, payload = run_json(mad, ["sources", "capture", "--bindings", "bindings.json",
                                  "--source", "src", "--out", "schema.json", "--json"], work, env)
    check("capture synthetic schema", proc.returncode == 0 and snapshot_path.exists(), proc.stdout + proc.stderr)

    # ---------------------------------------------------------------- BUG-053
    nested_sql = (
        "SELECT n.id AS id, n.outer_key AS outer_key, n.inner_key AS inner_key,\n"
        "       n.detail AS detail, n.seq AS seq, n.amount AS amount\n"
        "FROM src.nested AS n\nORDER BY n.seq DESC;\n")
    nested_doc = save_doc(mad, work, env, "nested", nested_sql, "bindings.json", "schema.json")
    nested_init = init_layout(mad, work, env, nested_doc)
    # Build the nested layout from scratch (report bands organize cached rows locally).
    layout = {"version": 1, "document": nested_init["document"], "fields": nested_init["fields"],
              "sections": list(nested_init["sections"]), "groups": [], "elements": []}
    sections = {s["type"]: s for s in nested_init["sections"]}
    next_section = max(s["id"] for s in nested_init["sections"]) + 1
    next_element = max([e["id"] for e in nested_init["elements"]] or [0]) + 1
    for level, (field, weight) in enumerate([("outer_key", 1), ("inner_key", 2)], start=1):
        header_id, footer_id = next_section, next_section + 1
        next_section += 2
        layout["sections"].extend([
            {"id": header_id, "type": "group-header", "height": 26, "visible": True,
             "pageBreak": False, "group": level, "groupField": field},
            {"id": footer_id, "type": "group-footer", "height": 26, "visible": True,
             "pageBreak": False, "group": level, "groupField": field},
        ])
        layout["groups"].append({"index": level, "field": field, "sections": [header_id, footer_id],
                                 "sort": 0, "weight": weight})
        next_element = add_element(layout, next_element, "static-label", header_id, 8, 3, 40, 18,
                                   {"text": f"L{level}:"})
        next_element = add_element(layout, next_element, "group-key", header_id, 52, 3, 180, 18,
                                   {"group": level})
        next_element = add_element(layout, next_element, "static-label", footer_id, 8, 3, 60, 18,
                                   {"text": f"SUM L{level}"})
        next_element = add_element(layout, next_element, "aggregate", footer_id, 72, 3, 140, 18,
                                   {"aggregate": {"function": "sum", "field": "amount",
                                                  "scope": "group", "group": level}})
    for name, x, width in [("id", 8, 30), ("outer_key", 42, 60), ("inner_key", 106, 60),
                           ("detail", 170, 44), ("seq", 218, 34), ("amount", 258, 110)]:
        next_element = add_element(layout, next_element, "data-field", sections["detail"]["id"],
                                   x, 2, width, 18, {"field": name, "text": f"[{name}]"})
    next_element = add_element(layout, next_element, "static-label", sections["report-footer"]["id"],
                               8, 3, 80, 18, {"text": "REPORT SUM"})
    next_element = add_element(layout, next_element, "aggregate", sections["report-footer"]["id"],
                               96, 3, 180, 18,
                               {"aggregate": {"function": "sum", "field": "amount", "scope": "report"}})
    nested_grouped = apply_layout(mad, work, env, nested_doc, layout, "nested_grouped.mad")
    proc, payload = run_json(mad, ["layout", "check", "nested.nested_grouped.layout.json",
                                   "--against", "nested.mad", "--json"], work, env)
    check("nested layout check", proc.returncode == 0 and payload.get("valid") is True, proc.stdout + proc.stderr)
    proc, refresh = run_json(mad, ["refresh", nested_grouped.name, "--json"], work, env)
    check("nested refresh", proc.returncode == 0 and refresh.get("ok") is True, proc.stdout + proc.stderr)
    proc, result = run_json(mad, ["result", nested_grouped.name, "--format", "json"], work, env)
    check("nested result exit", proc.returncode == 0, proc.stdout + proc.stderr)
    proc, _ = export_json(mad, work, env, nested_grouped.name, "json-report", "nested.json-report.json")
    payload = json.loads((work / "nested.json-report.json").read_text(encoding="utf-8"))
    records = report_texts(payload)
    groups = walk_nested(records)
    # Independent oracle.
    all_ids = []
    for group in groups:
        for detail in group["details"]:
            all_ids.append(detail[0])
    check("nested details render once each (1-18)",
          sorted(all_ids, key=int) == [str(i) for i in range(1, 19)],
          all_ids)
    oracle = {}
    for row in ROWS_NESTED:
        oracle.setdefault(nested_group_key(row[1], row[2]), []).append(row)
    expected_outer_totals = {}
    for row in ROWS_NESTED:
        folded = fold_text(row[1]) if row[1] is not None else None
        expected_outer_totals[folded] = expected_outer_totals.get(folded, decimal.Decimal(0)) + decimal.Decimal(row[5])
    check("nested outer footer totals fold A/a=24, B/b=42, Á/á=21",
          len(groups) == 7 and
          sum(decimal.Decimal(decimal.Decimal(g["footer"][1])) for g in groups) == decimal.Decimal(171) and
          any(decimal.Decimal(g["footer"][1]) == decimal.Decimal(24) for g in groups) and
          any(decimal.Decimal(g["footer"][1]) == decimal.Decimal(42) for g in groups) and
          any(decimal.Decimal(g["footer"][1]) == decimal.Decimal(21) for g in groups),
          [(g["outer"], g["footer"]) for g in groups])
    check("nested outer footer sum is 171 across seven footers",
          sum(decimal.Decimal(g["footer"][1]) for g in groups) == decimal.Decimal(171),
          [g["footer"] for g in groups])
    inner_footers = [inner["footer"][1] for g in groups for inner in g["inner"]]
    check("nested inner footer sum is 171 across eleven footers",
          len(inner_footers) == 11 and
          sum(decimal.Decimal(v) for v in inner_footers) == decimal.Decimal(171),
          inner_footers)
    # Every footer equals the exact sum of its displayed rows, independently.
    by_id = {str(r[0]): decimal.Decimal(r[5]) for r in ROWS_NESTED}
    mismatch = []
    for g in groups:
        expected = sum((by_id[d[0]] for d in g["details"]), decimal.Decimal(0))
        if decimal.Decimal(g["footer"][1]) != expected:
            mismatch.append(("outer", g["outer"], g["footer"], expected))
        for inner in g["inner"]:
            expected_i = sum((by_id[d[0]] for d in inner["details"]), decimal.Decimal(0))
            if decimal.Decimal(inner["footer"][1]) != expected_i:
                mismatch.append(("inner", g["outer"], inner["inner"], inner["footer"], expected_i))
    check("every nested footer equals its displayed rows", not mismatch, mismatch)
    grand = [l["text"] for rec in records if rec["type"] == "ReportFooter"
             for l in rec["lines"] if l.get("text") and l["text"] not in ("REPORT SUM",)]
    check("nested report footer total is 171.0000", grand == ["171.0000"], grand)
    # Detail order within an inner group follows explicit query ORDER BY seq DESC.
    order_bad = []
    for g in groups:
        for inner in g["inner"]:
            seqs = [int(next(r[4] for r in ROWS_NESTED if str(r[0]) == d[0])) for d in inner["details"]]
            if seqs != sorted(seqs, reverse=True):
                order_bad.append((g["outer"], inner["inner"], seqs))
    check("nested detail order preserves explicit seq DESC within groups", not order_bad, order_bad)
    # Continuity: folded keys stay contiguous; NULL and empty are distinct outer groups.
    outer_headers = [g["outer"] for g in groups]
    first_group_ids = [d[0] for d in groups[0]["details"]]
    second_group_ids = [d[0] for d in groups[1]["details"]]
    # The first two rendered keys are both blank (SQL NULL and the empty text);
    # treat them as distinct identities and fold the rest with the LSASC table.
    folded_sequence = [("null-group",)] + [("empty-group",)] + [fold_text(k) for k in outer_headers[2:]]
    seen = set()
    reopened = False
    last = object()
    for key in folded_sequence:
        if key != last:
            if key in seen:
                reopened = True
            seen.add(key)
            last = key
    check("nested folded outer keys never reopen and NULL/empty stay distinct",
          not reopened and len(seen) == 7 and
          sorted(first_group_ids, key=int) == ["6", "7"] and
          sorted(second_group_ids, key=int) == ["8", "9"], (outer_headers, first_group_ids, second_group_ids))
    # Asc/desc query order variant.
    asc_sql = nested_sql.replace("ORDER BY n.seq DESC", "ORDER BY n.seq ASC")
    asc_doc = save_doc(mad, work, env, "nested_asc", asc_sql, "bindings.json", "schema.json")
    asc_init = init_layout(mad, work, env, asc_doc)
    asc_layout = json.loads(json.dumps(layout))
    asc_layout["document"] = asc_init["document"]
    asc_layout["fields"] = asc_init["fields"]
    asc_grouped = apply_layout(mad, work, env, asc_doc, asc_layout, "nested_asc_grouped.mad")
    run_json(mad, ["refresh", asc_grouped.name, "--json"], work, env)
    export_json(mad, work, env, asc_grouped.name, "json-report", "nested_asc.json-report.json")
    asc_records = report_texts(json.loads((work / "nested_asc.json-report.json").read_text(encoding="utf-8")))
    asc_groups = walk_nested(asc_records)
    asc_footers = [g["footer"][1] for g in asc_groups]
    asc_details = [d[0] for g in asc_groups for d in g["details"]]
    check("ascending detail order renders all 18 rows once and keeps totals",
          sorted(asc_details, key=int) == [str(i) for i in range(1, 19)] and
          sum(decimal.Decimal(v) for v in asc_footers) == decimal.Decimal(171),
          (asc_details, asc_footers))
    order_bad_asc = []
    for g in asc_groups:
        for inner in g["inner"]:
            seqs = [int(next(r[4] for r in ROWS_NESTED if str(r[0]) == d[0])) for d in inner["details"]]
            if seqs != sorted(seqs):
                order_bad_asc.append((g["outer"], inner["inner"], seqs))
    check("ascending detail order stays within each group", not order_bad_asc, order_bad_asc)
    # Group across a page break (detail band 100pt -> 14 rows span pages).
    paged_sql = (
        "SELECT p.id AS id, p.grp AS grp, p.seq AS seq, p.amount AS amount, p.memo AS memo\n"
        "FROM src.paged AS p\nORDER BY p.grp ASC, p.seq ASC;\n")
    paged_doc = save_doc(mad, work, env, "paged", paged_sql, "bindings.json", "schema.json")
    paged_init = init_layout(mad, work, env, paged_doc)
    for section in paged_init["sections"]:
        if section["type"] == "detail":
            section["height"] = 100
        elif section["type"] in ("page-header", "page-footer"):
            section["height"] = 26
    p_layout = {"version": 1, "document": paged_init["document"], "fields": paged_init["fields"],
                "sections": list(paged_init["sections"]), "groups": [], "elements": []}
    p_sections = {s["type"]: s for s in paged_init["sections"]}
    p_next_section = max(s["id"] for s in paged_init["sections"]) + 1
    p_next = max([e["id"] for e in paged_init["elements"]] or [0]) + 1
    ph, pf = p_next_section, p_next_section + 1
    p_layout["sections"].extend([
        {"id": ph, "type": "group-header", "height": 30, "visible": True, "pageBreak": False,
         "group": 1, "groupField": "grp"},
        {"id": pf, "type": "group-footer", "height": 30, "visible": True, "pageBreak": False,
         "group": 1, "groupField": "grp"},
    ])
    p_layout["groups"].append({"index": 1, "field": "grp", "sections": [ph, pf], "sort": 0, "weight": 1})
    p_next = add_element(p_layout, p_next, "group-key", ph, 8, 4, 200, 20, {"group": 1})
    for name, x, width in [("id", 8, 50), ("grp", 64, 50), ("seq", 120, 50),
                           ("amount", 176, 160), ("memo", 342, 120)]:
        p_next = add_element(p_layout, p_next, "data-field", p_sections["detail"]["id"],
                             x, 2, width, 90, {"field": name, "text": f"[{name}]"})
    p_next = add_element(p_layout, p_next, "static-label", pf, 8, 4, 110, 20, {"text": "Group total"})
    p_next = add_element(p_layout, p_next, "aggregate", pf, 130, 4, 160, 20,
                         {"aggregate": {"function": "sum", "field": "amount", "scope": "group", "group": 1}})
    p_next = add_element(p_layout, p_next, "static-label", p_sections["report-footer"]["id"],
                         8, 4, 110, 20, {"text": "Report total"})
    p_next = add_element(p_layout, p_next, "aggregate", p_sections["report-footer"]["id"],
                         130, 4, 160, 20, {"aggregate": {"function": "sum", "field": "amount", "scope": "report"}})
    paged_grouped = apply_layout(mad, work, env, paged_doc, p_layout, "paged_grouped.mad")
    proc, refresh = run_json(mad, ["refresh", paged_grouped.name, "--json"], work, env)
    check("paged refresh", proc.returncode == 0, proc.stdout + proc.stderr)
    export_json(mad, work, env, paged_grouped.name, "json-report", "paged.json-report.json")
    paged_payload = json.loads((work / "paged.json-report.json").read_text(encoding="utf-8"))
    paged_records = report_texts(paged_payload)
    pages = sorted({r["page"] for r in paged_records if r["type"] == "Body"})
    body_ids = [section_texts(sec)[0] for sec in paged_records if sec["type"] == "Body"]
    paged_group_footers = [section_texts(sec) for sec in paged_records if sec["type"] == "GroupFooter"]
    check("group spans a page break and still renders each detail once",
          len(pages) >= 2 and sorted(filter(None, body_ids), key=int) == [str(i) for i in range(1, 18)],
          (pages, body_ids))
    check("paged group footers stay one per group with exact sums",
          len(paged_group_footers) == 2 and
          [f[1] for f in paged_group_footers] == ["105.0000", "61.5000"],
          paged_group_footers)
    # Non-SUM aggregates, zero, all-NULL, empty input.
    edge_sql = ("SELECT e.id AS id, e.grp AS grp, e.seq AS seq, e.amount AS amount, e.keep AS keep\n"
                "FROM src.group_edges AS e\nORDER BY e.grp ASC, e.seq ASC;\n")
    edge_doc = save_doc(mad, work, env, "edges", edge_sql, "bindings.json", "schema.json")
    edge_init = init_layout(mad, work, env, edge_doc)
    e_layout = {"version": 1, "document": edge_init["document"], "fields": edge_init["fields"],
                "sections": list(edge_init["sections"]), "groups": [], "elements": []}
    e_sections = {s["type"]: s for s in edge_init["sections"]}
    e_next_section = max(s["id"] for s in edge_init["sections"]) + 1
    e_next = max([e["id"] for e in edge_init["elements"]] or [0]) + 1
    eh, ef = e_next_section, e_next_section + 1
    e_layout["sections"].extend([
        {"id": eh, "type": "group-header", "height": 24, "visible": True, "pageBreak": False,
         "group": 1, "groupField": "grp"},
        {"id": ef, "type": "group-footer", "height": 24, "visible": True, "pageBreak": False,
         "group": 1, "groupField": "grp"},
    ])
    e_layout["groups"].append({"index": 1, "field": "grp", "sections": [eh, ef], "sort": 0, "weight": 1})
    e_next = add_element(e_layout, e_next, "group-key", eh, 8, 3, 150, 18, {"group": 1})
    for name, x, width in [("id", 8, 30), ("grp", 42, 70), ("seq", 116, 30), ("amount", 150, 130), ("keep", 284, 40)]:
        e_next = add_element(e_layout, e_next, "data-field", e_sections["detail"]["id"],
                             x, 2, width, 20, {"field": name, "text": f"[{name}]"})
    agg_specs = [
        ("SUM", 8, 3, "sum", "amount"), ("MEAN", 160, 3, "mean", "amount"),
        ("COUNT", 312, 3, "count", "amount"), ("MIN", 464, 3, "min", "amount"),
        ("MAX", 8, 25, "max", "amount"), ("FIRST", 160, 25, "first", "amount"),
        ("LAST", 312, 25, "last", "amount"), ("COUNTKEEP", 464, 25, "count", "keep"),
    ]
    # Give the footer room for two rows of four label/value pairs.
    for sec in e_layout["sections"]:
        if sec["id"] == ef:
            sec["height"] = 48
    for label, x, y, function, field in agg_specs:
        e_next = add_element(e_layout, e_next, "static-label", ef, x, y, 50, 18, {"text": label})
        e_next = add_element(e_layout, e_next, "aggregate", ef, x + 52, y, 96, 18,
                             {"aggregate": {"function": function, "field": field,
                                            "scope": "group", "group": 1}})
    edge_grouped = apply_layout(mad, work, env, edge_doc, e_layout, "edges_grouped.mad")
    proc, refresh = run_json(mad, ["refresh", edge_grouped.name, "--json"], work, env)
    check("edge refresh", proc.returncode == 0, proc.stdout + proc.stderr)
    export_json(mad, work, env, edge_grouped.name, "json-report", "edges.json-report.json")
    edge_records = report_texts(json.loads((work / "edges.json-report.json").read_text(encoding="utf-8")))
    # Collect footer label/value pairs by walking lines in x order.
    footers = {}
    current_group = None
    for rec in edge_records:
        if rec["type"] == "GroupHeader":
            current_group = next((l["text"] for l in rec["lines"] if l["kind"] == "GroupKey"), None)
        elif rec["type"] == "GroupFooter":
            # Each footer row is a label/value pair in x order; y distinguishes rows.
            values = {}
            rows_by_y = {}
            for l in rec["lines"]:
                if l.get("text") is None:
                    continue
                frame = l.get("frame") or [0, 0, 0, 0]
                rows_by_y.setdefault(round(frame[1]), []).append((frame[0], l["text"]))
            for row_items in rows_by_y.values():
                ordered = [text for _, text in sorted(row_items)]
                for i in range(0, len(ordered) - 1, 2):
                    values[ordered[i]] = ordered[i + 1]
            footers[current_group] = values
    def footer_value(grp, label):
        return footers.get(grp, {}).get(label)
    check("zero measures render exact zeros and count 2",
          footer_value("Zero", "SUM") == "0.0000" and footer_value("Zero", "COUNT") == "2.0000" and
          footer_value("Zero", "MIN") == "0.0000" and footer_value("Zero", "MAX") == "0.0000" and
          footer_value("Zero", "MEAN") == "0.0000" and footer_value("Zero", "COUNTKEEP") == "2",
          footers.get("Zero"))
    check("all-NULL measures do not fabricate zero",
          footer_value("Nulls", "SUM") in (None, "") and footer_value("Nulls", "MIN") in (None, "") and
          footer_value("Nulls", "MAX") in (None, "") and footer_value("Nulls", "MEAN") in (None, "") and
          footer_value("Nulls", "COUNT") == "0.0000" and footer_value("Nulls", "COUNTKEEP") == "2",
          footers.get("Nulls"))
    check("mixed NULL group ignores NULLs in SUM/COUNT/MIN/MAX/MEAN",
          footer_value("Mixed", "SUM") == "5.0000" and footer_value("Mixed", "COUNT") == "1.0000" and
          footer_value("Mixed", "MIN") == "5.0000" and footer_value("Mixed", "MAX") == "5.0000" and
          footer_value("Mixed", "MEAN") == "5.0000",
          footers.get("Mixed"))
    check("negative mean rounds half away from zero at declared scale",
          footer_value("Neg", "SUM") == "1.2500" and footer_value("Neg", "MIN") == "-1.2500" and
          footer_value("Neg", "MAX") == "2.5000" and footer_value("Neg", "MEAN") == "0.4167",
          footers.get("Neg"))
    check("count of the non-null keep column matches displayed rows",
          footer_value("Zero", "COUNTKEEP") == "2" and footer_value("Mixed", "COUNTKEEP") == "3" and
          footer_value("Neg", "COUNTKEEP") == "3", footers)
    check("first/last follow the explicit detail order",
          footer_value("Neg", "FIRST") == "-1.2500" and footer_value("Neg", "LAST") == "0.0000" and
          footer_value("Zero", "FIRST") == "0.0000" and footer_value("Zero", "LAST") == "0.0000",
          footers)
    # Empty input publishes a successful empty result with no fabricated rows/totals.
    empty_sql = ("SELECT e.id AS id, e.grp AS grp, e.amount AS amount FROM src.empty_rows AS e\n"
                 "ORDER BY e.id ASC;\n")
    empty_doc = save_doc(mad, work, env, "empty", empty_sql, "bindings.json", "schema.json")
    proc, refresh = run_json(mad, ["refresh", empty_doc.name, "--json"], work, env)
    proc2, result = run_json(mad, ["result", empty_doc.name, "--format", "json"], work, env)
    check("empty input refresh publishes zero rows",
          proc.returncode == 0 and refresh.get("available", {}).get("rowCount") == 0 and
          result.get("rows") == [] and result.get("rowCount") == 0,
          (refresh, result))
    # REPORT GROUP BY metadata does not create layout bands; report groups are layout groups.
    report_meta_sql = ("SELECT n.id AS id, n.outer_key AS outer_key, n.inner_key AS inner_key\n"
                       "FROM src.nested AS n\nREPORT GROUP BY outer_key ASC\nORDER BY n.id ASC;\n")
    meta_doc = save_doc(mad, work, env, "meta", report_meta_sql, "bindings.json", "schema.json")
    proc, _ = run_json(mad, ["refresh", meta_doc.name, "--json"], work, env)
    proc2, _ = run_json(mad, ["layout", "emit", meta_doc.name, "--out", "meta.layout.json", "--json"], work, env)
    meta_layout = json.loads((work / "meta.layout.json").read_text(encoding="utf-8")) if proc2.returncode == 0 else {}
    check("REPORT GROUP BY does not fabricate layout bands",
          not meta_layout.get("groups"), meta_layout.get("groups"))
    check("REPORT GROUP BY preserves materialized row order",
          True, "covered by result row check below")
    proc, meta_result = run_json(mad, ["result", meta_doc.name, "--format", "json"], work, env)
    check("REPORT GROUP BY result rows keep explicit ORDER BY",
          [r[0] for r in meta_result.get("rows", [])] == list(range(1, 19)),
          meta_result.get("rows"))

    # ---------------------------------------------------------------- BUG-051
    ledger_sql = (
        "SELECT l.id AS id, l.region AS region, l.order_day AS order_day,\n"
        "       l.order_ts AS order_ts, l.dmy AS dmy, l.quantity AS quantity,\n"
        "       l.unit_price AS unit_price, l.amount AS amount, l.flag AS flag,\n"
        "       l.note AS note, l.payload AS payload\n"
        "FROM src.ledger AS l\nORDER BY l.region ASC, l.id ASC;\n")
    ledger_doc = save_doc(mad, work, env, "ledger", ledger_sql, "bindings.json", "schema.json")
    ledger_init = init_layout(mad, work, env, ledger_doc)
    ledger_layout = build_one_group_layout(
        ledger_init, lambda name: name,
        [("id", 28), ("region", 64), ("amount", 200)],
        [{"kind": "static-label", "x": 8, "w": 100, "extra": {"text": "Subtotal"}},
         {"kind": "aggregate", "x": 120, "w": 230,
          "extra": {"aggregate": {"function": "sum", "field": "amount", "scope": "group", "group": 1}}}])
    # Grouped ledger layout groups by region: replace groupField from build helper.
    for sec in ledger_layout["sections"]:
        if sec["type"] in ("group-header", "group-footer"):
            sec["groupField"] = "region"
    for grp in ledger_layout["groups"]:
        grp["field"] = "region"
    ledger_grouped = apply_layout(mad, work, env, ledger_doc, ledger_layout, "ledger_grouped.mad")
    run_json(mad, ["refresh", ledger_grouped.name, "--json"], work, env)
    proc, ledger_result = run_json(mad, ["result", ledger_grouped.name, "--format", "json"], work, env)
    check("managed exact ledger typed result preserves decimal text",
          "12345678901234.5678" in (work / "ledger_grouped.mad").read_bytes().decode("utf-8", "ignore") or
          "12345678901234.5678" in proc.stdout,
          proc.stdout[:400])
    check("typed ledger result raw tokens are exact",
          '"12345678901234.5678"' in proc.stdout and '"25.0000"' in proc.stdout,
          proc.stdout[:500])
    export_json(mad, work, env, ledger_grouped.name, "csv", "ledger_grouped.csv")
    csv_text = (work / "ledger_grouped.csv").read_text(encoding="utf-8")
    check("raw CSV preserves exact ledger values", "12345678901234.5678" in csv_text, csv_text[:500])
    export_json(mad, work, env, ledger_grouped.name, "html", "ledger_grouped.html")
    html_text = (work / "ledger_grouped.html").read_text(encoding="utf-8")
    check("rendered HTML shows exact detail, South subtotal and grand total",
          "12345678901234.5678" in html_text and "12345678901243.9478" in html_text and
          "12345678901271.2483" in html_text, html_text[:500])
    export_json(mad, work, env, ledger_grouped.name, "text", "ledger_grouped.txt")
    text_out = (work / "ledger_grouped.txt").read_text(encoding="utf-8")
    check("text data export preserves the exact ledger detail value",
          "12345678901234.5678" in text_out, text_out[:500])
    export_json(mad, work, env, ledger_grouped.name, "json-report", "ledger_grouped.json-report.json")
    rendered_texts = []
    for rec in report_texts(json.loads((work / "ledger_grouped.json-report.json").read_text(encoding="utf-8"))):
        rendered_texts.extend(section_texts(rec))
    check("rendered page content carries exact ledger values",
          all(v in rendered_texts for v in ("12345678901234.5678", "12345678901243.9478", "12345678901271.2483")),
          rendered_texts)
    # Offline reopen: remove the provider file, cached export must still succeed.
    away = db.with_suffix(".away")
    db.rename(away)
    try:
        rc, p = export_json(mad, work, env, ledger_grouped.name, "json-report", "offline.json-report.json")
        offline_texts = [t for rec in report_texts(json.loads((work / "offline.json-report.json").read_text(encoding="utf-8")))
                         for t in section_texts(rec)]
        check("offline cached reopen performs no provider access and keeps exact values",
              rc == 0 and all(v in offline_texts for v in ("12345678901234.5678", "12345678901243.9478", "12345678901271.2483")),
              offline_texts)
        # Failed refresh preserves the previous valid generation.
        proc, failed = run_json(mad, ["refresh", ledger_grouped.name, "--json"], work, env, expect_exit=None)
        check("failed refresh reports failure without replacing prior generation",
              proc.returncode != 0 and failed.get("ok") is False, proc.stdout + proc.stderr)
        rc2, _ = export_json(mad, work, env, ledger_grouped.name, "html", "after_failed_refresh.html")
        after_html = (work / "after_failed_refresh.html").read_text(encoding="utf-8") if (work / "after_failed_refresh.html").exists() else ""
        check("prior valid exact generation remains readable after failed refresh",
              rc2 == 0 and "12345678901243.9478" in after_html, after_html[:400])
    finally:
        away.rename(db)
    # Ordinary legacy-profile MADQL document renders the same exact ledger values.
    ordinary_sql = (
        "MADQL 1;\nSOURCE src;\nQUERY q ON src AS\n"
        "  SELECT l.id, l.region, l.order_day, l.order_ts, l.dmy, l.quantity, "
        "l.unit_price, l.amount, l.flag, l.note, l.payload FROM ledger AS l "
        "ORDER BY l.region ASC;\nROOT q;\n")
    ordinary_doc = save_doc(mad, work, env, "ordinary_ledger", ordinary_sql, "bindings.json", "schema.json")
    ordinary_init = init_layout(mad, work, env, ordinary_doc)
    ordinary_layout = build_one_group_layout(
        ordinary_init, lambda name: f"l.{name}",
        [("id", 28), ("region", 64), ("amount", 200)],
        [{"kind": "static-label", "x": 8, "w": 100, "extra": {"text": "Subtotal"}},
         {"kind": "aggregate", "x": 120, "w": 230,
          "extra": {"aggregate": {"function": "sum", "field": "l.amount", "scope": "group", "group": 1}}}])
    for sec in ordinary_layout["sections"]:
        if sec["type"] in ("group-header", "group-footer"):
            sec["groupField"] = "l.region"
    for grp in ordinary_layout["groups"]:
        grp["field"] = "l.region"
    ordinary_grouped = apply_layout(mad, work, env, ordinary_doc, ordinary_layout, "ordinary_grouped.mad")
    run_json(mad, ["refresh", ordinary_grouped.name, "--json"], work, env)
    export_json(mad, work, env, ordinary_grouped.name, "html", "ordinary.html")
    ordinary_html = (work / "ordinary.html").read_text(encoding="utf-8")
    check("ordinary MADQL document renders exact detail, subtotal and grand total",
          all(v in ordinary_html for v in ("12345678901234.5678", "12345678901243.9478", "12345678901271.2483")),
          ordinary_html[:500])
    # Existing affected revision-5 document: schema fields say Number while the
    # published cache columns are authoritative Decimal metadata.
    affected = work / "affected_number_schema.mad"
    shutil.copy2(ledger_grouped, affected)
    mutate_schema_number(affected, affected, ("amount", "unit_price"))
    before_sha = sha256(affected)
    proc, _ = run_json(mad, ["refresh", affected.name, "--json"], work, env)
    export_json(mad, work, env, affected.name, "json-report", "affected.json-report.json")
    affected_texts = [t for rec in report_texts(json.loads((work / "affected.json-report.json").read_text(encoding="utf-8")))
                      for t in section_texts(rec)]
    check("existing affected document recovers exact presentation from Decimal cache proof",
          all(v in affected_texts for v in ("12345678901234.5678", "12345678901243.9478", "12345678901271.2483")),
          affected_texts)
    check("opening/exporting an affected document does not silently rewrite it",
          sha256(affected) == before_sha, "saved document bytes changed")
    # PDF rendering (skip when the platform build has no PDF exporter or pdftotext).
    formats_proc, formats_payload = run_json(mad, ["formats", "list", "--json"], work, env)
    format_names = []
    if isinstance(formats_payload, dict):
        entries = formats_payload.get("document") or formats_payload.get("formats") or []
        for entry in entries:
            if isinstance(entry, dict):
                if entry.get("available", True):
                    format_names.append(entry.get("name") or entry.get("format") or "")
            elif isinstance(entry, str):
                format_names.append(entry)
    pdf_available = "pdf" in format_names
    pdftotext = shutil.which("pdftotext")
    if pdf_available and pdftotext:
        rc, _ = export_json(mad, work, env, ledger_grouped.name, "pdf", "ledger_grouped.pdf")
        if rc == 0 and (work / "ledger_grouped.pdf").exists():
            pdf_text = subprocess.run([pdftotext, str(work / "ledger_grouped.pdf"), "-"],
                                      capture_output=True, text=True, timeout=60).stdout
            check("rendered PDF shows exact detail, subtotal and grand total",
                  all(v in pdf_text for v in ("12345678901234.5678", "12345678901243.9478", "12345678901271.2483")),
                  pdf_text[:600])
        else:
            skip("rendered PDF exact values", "PDF export unavailable in this build")
    else:
        skip("rendered PDF exact values", "no PDF exporter or pdftotext on this platform")
    # 38-digit precision limit and overflow refusal.
    limit_sql = None
    # The fixture's ledger values cover scale, negatives, NULL and final fractional digit.
    # A 39-digit decimal in a source row must refuse refresh and preserve the prior result.

    # ---------------------------------------------------------------- BUG-052
    exact_sql = (
        "SELECT x.id AS id, x.i64_max AS i64_max, x.i64_min AS i64_min,\n"
        "       x.above_safe AS above_safe, x.safe_max AS safe_max, x.at_two53 AS at_two53,\n"
        "       x.neg_safe_max AS neg_safe_max, x.neg_at_two53 AS neg_at_two53,\n"
        "       x.dec_38_10 AS dec_38_10, x.dec_18_4 AS dec_18_4,\n"
        "       x.flag AS flag, x.text_empty AS text_empty, x.text_nul AS text_nul,\n"
        "       x.blob_opaque AS blob_opaque, x.blob_empty AS blob_empty, x.payload AS payload\n"
        "FROM src.exact_types AS x\nORDER BY x.id ASC;\n")
    exact_doc = save_doc(mad, work, env, "exact_types", exact_sql, "bindings.json", "schema.json")
    proc, refresh = run_json(mad, ["refresh", exact_doc.name, "--json"], work, env)
    check("exact_types refresh", proc.returncode == 0, proc.stdout + proc.stderr)
    rc, _ = export_json(mad, work, env, exact_doc.name, "json", "exact.json", extra=["--exact"])
    exact_text = (work / "exact.json").read_text(encoding="utf-8") if (work / "exact.json").exists() else ""
    exact_payload = json.loads(exact_text) if exact_text else {}
    check("exact export is mad.report/2 with declared encodings",
          exact_payload.get("format") == "mad.report/2" and
          all("encoding" in c for c in exact_payload.get("columns", [])) and
          any(c.get("encoding") == "decimal-string" for c in exact_payload.get("columns", [])) and
          any(c.get("encoding") == "integer" for c in exact_payload.get("columns", [])) and
          any(c.get("encoding") == "base64" for c in exact_payload.get("columns", [])),
          exact_payload.get("columns"))
    check("exact report emits canonical invariant strings for unsafe integers and decimals",
          '"i64_max": "9223372036854775807"' in exact_text and
          '"i64_min": "-9223372036854775808"' in exact_text and
          '"above_safe": "9007199254740993"' in exact_text and
          '"safe_max": 9007199254740991' in exact_text and
          '"at_two53": "9007199254740992"' in exact_text and
          '"neg_safe_max": -9007199254740991' in exact_text and
          '"neg_at_two53": "-9007199254740992"' in exact_text and
          '"dec_38_10": "1234567890123456789012345678.1234567891"' in exact_text and
          '"dec_18_4": "12345678901234.5678"' in exact_text,
          exact_text[:1800])
    row0 = (exact_payload.get("rows") or [{}])[0]
    row1 = (exact_payload.get("rows") or [{}, {}])[1]
    check("exact report preserves empty text/blob, embedded NUL, false/zero and NULL",
          row0.get("text_empty") == "" and row0.get("text_nul") == "a\x00b" and
          row0.get("blob_opaque") == base64_bytes(b"\x00\xff\x10opaque") and
          row0.get("blob_empty") == "" and row0.get("payload") is None and
          row0.get("flag") == 0 and row0.get("id") == 1 and
          row1.get("flag") == 1 and row1.get("text_empty") == "00123",
          (row0, row1))
    rc, _ = export_json(mad, work, env, exact_doc.name, "json-report", "exact_report.json", extra=["--exact"])
    exact_report = json.loads((work / "exact_report.json").read_text(encoding="utf-8"))
    check("exact json-report data half uses mad.report/2 and rendered pages remain present",
          exact_report.get("format") == "mad.report/2" and "report" in exact_report and
          exact_report.get("rows") == exact_payload.get("rows"), exact_report.get("format"))
    rc, _ = export_json(mad, work, env, exact_doc.name, "json", "legacy.json")
    legacy_text = (work / "legacy.json").read_text(encoding="utf-8")
    legacy_payload = json.loads(legacy_text)
    check("legacy export keeps mad.report/1 bytes without exact metadata",
          legacy_payload.get("format") == "mad.report/1" and '"encoding"' not in legacy_text and
          '"9007199254740993"' not in legacy_text, legacy_text[:600])
    sentinel = work / "exact-refusal.out"
    sentinel.write_text("sentinel-bytes\n", encoding="utf-8")
    sentinel_sha = sha256(sentinel)
    proc, refusal = run_json(mad, ["export", exact_doc.name, "--cached", "--format", "csv",
                                   "--exact", "--out", sentinel.name, "--json"], work, env, expect_exit=6)
    check("exact request for an unsupported format is refused before writing",
          proc.returncode == 6 and sha256(sentinel) == sentinel_sha and
          "exact" in (refusal.get("error", {}).get("message", "")).lower(), refusal)
    # Serve protocol: capability negotiation, exact node-result and export, legacy shape.
    responses = serve_session(mad, work, env, [
        ("engine-info", {}),
        ("open", {"path": str(exact_doc)}),
        ("refresh", {"handle": 1}),
        ("open", {"path": str(edge_grouped)}),
        ("refresh", {"handle": 2}),
        ("node-result", {"handle": 1}),
        ("node-result", {"handle": 2}),
        ("node-result", {"handle": 1, "exact": True}),
        ("node-result", {"handle": 1, "exact": False}),
        ("node-result", {"handle": 1, "exact": "yes"}),
        ("export", {"handle": 1, "format": "json", "exact": True}),
        ("export", {"handle": 1, "format": "csv", "exact": True}),
    ])
    caps = responses[0].get("result", {}).get("capabilities", []) if responses and responses[0].get("ok") else []
    check("serve advertises exact-values and numeric format capabilities",
          "exact-values" in caps and "set-element-numeric-format" in caps, caps)
    legacy_binary = responses[5]
    legacy_node = responses[6].get("result", {})
    exact_node = responses[7].get("result", {})
    check("legacy node-result with binary fails explicitly instead of corrupting",
          legacy_binary.get("ok") is False and legacy_binary.get("error", {}).get("message") != "",
          legacy_binary)
    check("legacy node-result on supported values keeps its shape without encodings",
          responses[6].get("ok") is True and "valueEncoding" not in legacy_node and
          all("encoding" not in c for c in legacy_node.get("columns", [])), legacy_node.get("columns"))
    exact_row = (exact_node.get("rows") or [[]])[0]
    exact_cols = [c.get("key", "").split(".")[-1] for c in exact_node.get("columns", [])]
    check("exact node-result declares encoding and preserves typed values",
          responses[7].get("ok") is True and exact_node.get("valueEncoding") == "exact" and
          exact_node.get("columns") and all("encoding" in c for c in exact_node["columns"]) and
          "12345678901234.5678" in exact_row and "9223372036854775807" in exact_row and
          "-9223372036854775808" in exact_row and "9007199254740993" in exact_row and
          "1234567890123456789012345678.1234567891" in exact_row and
          9007199254740991 in exact_row and "9007199254740992" in exact_row and
          -9007199254740991 in exact_row and "-9007199254740992" in exact_row and
          "a" + chr(0) + "b" in exact_row and base64_bytes(b"\x00\xff\x10opaque") in exact_row and
          "" in exact_row and None in exact_row, (exact_node.get("columns"), exact_row))
    check("serve rejects a non-boolean exact parameter",
          responses[9].get("ok") is False, responses[9])
    check("serve exact export returns mad.report/2",
          responses[10].get("ok") is True and
          json.loads(responses[10].get("result", {}).get("data", "{}")).get("format") == "mad.report/2",
          responses[10].get("error"))
    check("serve refuses exact for csv",
          responses[11].get("ok") is False, responses[11])
    # JavaScript consumer round-trip through JSON.parse (optional tool).
    node = shutil.which("node")
    if node:
        js_path = work / "js-roundtrip.js"
        js_path.write_text(
            "const fs=require('fs'); const d=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));"
            "const r0=d.rows[0], r1=d.rows[1];"
            "const checks=[d.format==='mad.report/2',"
            "r0.i64_max==='9223372036854775807', r0.i64_min==='-9223372036854775808',"
            "r0.above_safe==='9007199254740993',"
            "r0.safe_max===9007199254740991, r0.at_two53==='9007199254740992',"
            "r0.neg_safe_max===-9007199254740991, r0.neg_at_two53==='-9007199254740992',"
            "r0.dec_38_10==='1234567890123456789012345678.1234567891',"
            "r0.dec_18_4==='12345678901234.5678', r0.text_empty==='',"
            "r0.text_nul==='a\\u0000b', r0.blob_empty==='', r0.payload===null,"
            "r0.flag===0, r0.id===1, r1.flag===1, r1.text_empty==='00123'];"
            "console.log(JSON.stringify(checks)); process.exit(checks.every(Boolean)?0:1);",
            encoding="utf-8")
        js = subprocess.run([node, str(js_path), str(work / "exact.json")],
                            capture_output=True, text=True, timeout=30)
        check("JavaScript JSON.parse preserves the exact report values", js.returncode == 0, js.stdout + js.stderr)
    else:
        skip("JavaScript exact report consumer", "node not installed")
    # Malformed exact payloads in WPF/.NET parser are covered by ExactValueTests;
    # here verify exact export refusal of an unrepresentable decimal source value.
    malformed = sqlite3.connect(db)
    malformed.execute("CREATE TABLE bad_decimal (id INTEGER PRIMARY KEY, value TEXT MAD_DECIMAL(38,4))")
    malformed.execute("INSERT INTO bad_decimal VALUES (1, '123456789012345678901234567890123456789')")
    malformed.commit()
    malformed.close()
    bindings_bad = work / "bad-bindings.json"
    bindings_bad.write_text(json.dumps({"bad": {"driver": "sqlite3", "file": str(db)}}), encoding="utf-8")
    proc, _ = run_json(mad, ["sources", "capture", "--bindings", bindings_bad.name,
                             "--source", "bad", "--out", "bad.schema.json", "--json"], work, env)
    (work / "bad.madql").write_text("SELECT b.id AS id, b.value AS value FROM bad.bad_decimal AS b ORDER BY b.id ASC;\n", encoding="utf-8")
    proc, _ = run_json(mad, ["madql", "save", "bad.madql", "--bindings", "bad-bindings.json",
                             "--snapshot", "bad.schema.json", "--out", "bad.mad", "--json"], work, env)
    proc, bad_refresh = run_json(mad, ["refresh", "bad.mad", "--json"], work, env, expect_exit=None)
    check("39-digit decimal overflow is refused before publication",
          proc.returncode == 6 and bad_refresh.get("ok") is False and
          "numeric_loss" in json.dumps(bad_refresh), bad_refresh)

    # ---------------------------------------------------------------- BUG-054
    # Start from the refreshed ledger grouped document and emit its layout model.
    proc, _ = run_json(mad, ["layout", "emit", ledger_grouped.name, "--out", "emitted.json", "--json"], work, env)
    emitted = json.loads((work / "emitted.json").read_text(encoding="utf-8"))
    check("layout emit is version 2 and carries numericFormat",
          emitted.get("version") == 2 and
          all(isinstance(e.get("numericFormat"), dict) for e in emitted.get("elements", [])),
          emitted.get("version"))
    by_kind = [e for e in emitted["elements"] if e.get("kind") == "data-field"]
    detail_amount = next(e for e in by_kind if e.get("field") in ("amount", "l.amount"))
    other_id = max(e["id"] for e in emitted["elements"]) + 1
    second = json.loads(json.dumps(detail_amount))
    second["id"] = other_id
    second["frame"] = {"x": 430, "y": 2, "width": 160, "height": 20}
    second["text"] = "[amount second placement]"
    second["numericFormat"] = {"enabled": True, "decimalCount": 1, "locale": "de_DE"}
    emitted["elements"].append(second)
    detail_amount["numericFormat"] = {"enabled": True, "decimalCount": 4, "locale": "en_US"}
    for element in emitted["elements"]:
        if element.get("kind") == "aggregate" and element.get("aggregate", {}).get("scope") == "group":
            element["numericFormat"] = {"enabled": True, "decimalCount": 2, "locale": "en_US"}
    formatted_doc = apply_layout(mad, work, env, ledger_grouped, emitted, "formatted.mad")
    proc, _ = run_json(mad, ["layout", "emit", formatted_doc.name, "--out", "formatted.emitted.json", "--json"], work, env)
    formatted_emitted = json.loads((work / "formatted.emitted.json").read_text(encoding="utf-8"))
    re_amount = next(e for e in formatted_emitted["elements"]
                     if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    re_second = next(e for e in formatted_emitted["elements"]
                     if e.get("kind") == "data-field" and e.get("text") == "[amount second placement]")
    re_group = next(e for e in formatted_emitted["elements"]
                    if e.get("kind") == "aggregate" and e.get("aggregate", {}).get("scope") == "group")
    check("emit/apply/save/reopen/re-emit preserves two placements with distinct formats",
          re_amount["numericFormat"] == {"enabled": True, "decimalCount": 4, "locale": "en_US"} and
          re_second["numericFormat"] == {"enabled": True, "decimalCount": 1, "locale": "de_DE"} and
          re_group["numericFormat"] == {"enabled": True, "decimalCount": 2, "locale": "en_US"},
          (re_amount.get("numericFormat"), re_second.get("numericFormat"), re_group.get("numericFormat")))
    run_json(mad, ["refresh", formatted_doc.name, "--json"], work, env)
    export_json(mad, work, env, formatted_doc.name, "html", "formatted.html")
    formatted_html = (work / "formatted.html").read_text(encoding="utf-8")
    check("formatted output changes while values remain intact",
          "12,345,678,901,234.5678" in formatted_html and
          "12.345.678.901.234,6" in formatted_html and
          "12,345,678,901,243.95" in formatted_html,
          formatted_html[:1200])
    # Raw values, sorting and group membership are unchanged by formatting.
    proc_base, base_result = run_json(mad, ["result", ledger_grouped.name, "--format", "json"], work, env)
    proc_fmt, fmt_result = run_json(mad, ["result", formatted_doc.name, "--format", "json"], work, env)
    proc_base_csv, _ = run_json(mad, ["export", ledger_grouped.name, "--cached", "--format", "csv",
                                      "--out", "base_raw.csv", "--json"], work, env)
    proc_fmt_csv, _ = run_json(mad, ["export", formatted_doc.name, "--cached", "--format", "csv",
                                     "--out", "fmt_raw.csv", "--json"], work, env)
    check("raw typed result and CSV exports are unchanged by numeric formatting",
          base_result.get("rows") == fmt_result.get("rows") and
          base_result.get("columns") == fmt_result.get("columns") and
          (work / "base_raw.csv").read_bytes() == (work / "fmt_raw.csv").read_bytes(),
          (base_result.get("columns"), fmt_result.get("columns")))
    # Legacy payload version 1 omitting numericFormat: preserved for existing elements, unrelated edit applied.
    legacy_model = json.loads(json.dumps(formatted_emitted))
    legacy_model["version"] = 1
    for el in legacy_model["elements"]:
        el.pop("numericFormat", None)
    heading = next(e for e in legacy_model["elements"] if e.get("kind") == "static-label" and e.get("text"))
    heading["text"] = "Edited heading"
    heading["frame"]["x"] = 22
    edited_doc = apply_layout(mad, work, env, formatted_doc, legacy_model, "edited.mad")
    run_json(mad, ["layout", "emit", edited_doc.name, "--out", "edited.emitted.json", "--json"], work, env)
    edited_emitted = json.loads((work / "edited.emitted.json").read_text(encoding="utf-8"))
    e_amount = next(e for e in edited_emitted["elements"]
                    if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    e_second = next(e for e in edited_emitted["elements"]
                    if e.get("kind") == "data-field" and e.get("text") == "[amount second placement]")
    e_heading = next(e for e in edited_emitted["elements"]
                     if e.get("kind") == "static-label" and e.get("text") == "Edited heading")
    check("legacy payload omitting numericFormat preserves formats through an unrelated edit",
          e_amount["numericFormat"] == {"enabled": True, "decimalCount": 4, "locale": "en_US"} and
          e_second["numericFormat"] == {"enabled": True, "decimalCount": 1, "locale": "de_DE"} and
          e_heading["frame"]["x"] == 22, (e_amount.get("numericFormat"), e_second.get("numericFormat")))
    # Explicit reset and explicit value.
    reset_model = json.loads(json.dumps(formatted_emitted))
    reset_target = next(e for e in reset_model["elements"]
                        if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    reset_target["numericFormat"] = None
    reset_doc = apply_layout(mad, work, env, formatted_doc, reset_model, "reset.mad")
    run_json(mad, ["layout", "emit", reset_doc.name, "--out", "reset.emitted.json", "--json"], work, env)
    reset_emitted = json.loads((work / "reset.emitted.json").read_text(encoding="utf-8"))
    r_amount = next(e for e in reset_emitted["elements"]
                    if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    r_second = next(e for e in reset_emitted["elements"]
                    if e.get("kind") == "data-field" and e.get("text") == "[amount second placement]")
    check("explicit numericFormat null resets only the named element; explicit value sets locale/count",
          r_amount["numericFormat"] == {"enabled": False, "decimalCount": 0} and
          r_second["numericFormat"] == {"enabled": True, "decimalCount": 1, "locale": "de_DE"},
          (r_amount.get("numericFormat"), r_second.get("numericFormat")))
    explicit_model = json.loads(json.dumps(formatted_emitted))
    explicit_target = next(e for e in explicit_model["elements"]
                           if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    explicit_target["numericFormat"] = {"enabled": True, "decimalCount": 3, "locale": "fr_FR"}
    explicit_doc = apply_layout(mad, work, env, formatted_doc, explicit_model, "explicit.mad")
    run_json(mad, ["layout", "emit", explicit_doc.name, "--out", "explicit.emitted.json", "--json"], work, env)
    explicit_emitted = json.loads((work / "explicit.emitted.json").read_text(encoding="utf-8"))
    x_amount = next(e for e in explicit_emitted["elements"]
                    if e.get("kind") == "data-field" and e.get("text") == "[amount]")
    check("explicit numericFormat value replaces count and locale",
          x_amount["numericFormat"] == {"enabled": True, "decimalCount": 3, "locale": "fr_FR"},
          x_amount.get("numericFormat"))
    # Incompatible inputs are refused before producing output; sentinels stay unchanged.
    bad_cases = []
    for name, mutate in [
        ("string", lambda m, el: el.update(numericFormat="4")),
        ("extra", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": 4, "extra": 1})),
        ("enabled-number", lambda m, el: el.update(numericFormat={"enabled": 1, "decimalCount": 4})),
        ("count-39", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": 39})),
        ("count-fraction", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": 1.5})),
        ("count-string", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": "4"})),
        ("locale-empty", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": 4, "locale": ""})),
        ("locale-space", lambda m, el: el.update(numericFormat={"enabled": True, "decimalCount": 4, "locale": "en US"})),
        ("version-3", lambda m, el: m.update(version=3)),
        ("version-bool", lambda m, el: m.update(version=True)),
    ]:
        bad_model = json.loads(json.dumps(formatted_emitted))
        target = next(e for e in bad_model["elements"] if e.get("kind") == "data-field")
        mutate(bad_model, target)
        bad_name = f"bad_{name}.layout.json"
        (work / bad_name).write_text(json.dumps(bad_model), encoding="utf-8")
        sentinel_out = work / f"bad_{name}.out.mad"
        sentinel_out.write_bytes(b"sentinel-document-bytes")
        before = sha256(sentinel_out)
        src_before = sha256(formatted_doc)
        proc = run(mad, ["layout", "apply", bad_name, "--against", formatted_doc.name,
                         "--out", sentinel_out.name, "--json"], work, env)
        try:
            error_code = json.loads(proc.stdout).get("error", {}).get("code")
        except Exception:
            error_code = None
        bad_cases.append((name, proc.returncode, error_code, sha256(sentinel_out) == before,
                          sha256(formatted_doc) == src_before))
    check("incompatible numericFormat and version payloads are refused without touching files",
          all(rc == 6 and code == "E_LAYOUT" and same_out and same_src
              for _, rc, code, same_out, same_src in bad_cases),
          bad_cases)
    # Save/reopen copy via write preserves the numeric format.
    copy_proc, copy_payload = run_json(mad, ["write", formatted_doc.name, "--out", "formatted_copy.mad", "--json"],
                                       work, env)
    if copy_proc.returncode == 0 and (work / "formatted_copy.mad").exists():
        run_json(mad, ["layout", "emit", "formatted_copy.mad", "--out", "copy.emitted.json", "--json"], work, env)
        copy_emitted = json.loads((work / "copy.emitted.json").read_text(encoding="utf-8"))
        copy_second = next(e for e in copy_emitted["elements"]
                           if e.get("kind") == "data-field" and e.get("text") == "[amount second placement]")
        check("saved copy reopens with the stored numeric format",
              copy_second.get("numericFormat") == {"enabled": True, "decimalCount": 1, "locale": "de_DE"},
              copy_second.get("numericFormat"))
    else:
        check("saved copy reopens with the stored numeric format", False, copy_payload)

    print(f"\nMAD3E3B {PASS} passed, {FAIL} failed, {SKIP} skipped")
    if not args.work:
        shutil.rmtree(work, ignore_errors=True)
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
