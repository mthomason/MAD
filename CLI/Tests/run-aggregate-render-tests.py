#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3E.3B.1 aggregate execution, placement and rendering tests.

Synthetic SQLite data only.  Runs the compiled `mad` CLI as a process against a
persisted MADQL report and against the tracked classic Chinook grouped report.
Every expected value, page membership and placement count is derived from the
fixture rows with Python's Decimal arithmetic, never from the implementation
under test.  No assertion uses a wall-clock threshold.
"""
from __future__ import annotations

import argparse
import bz2
import decimal
import io
import json
import os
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
REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"

AMOUNTS = [
    "100.0000", "-25.5000", "0.0000", "12.3456",
    "7.8901", "-0.0100", "1000.0001", "33.3333",
    "0.0001", "-100.0000", "50.5000", "25.2500",
    "1.1111", "2.2222", "3.3333", "4.4444",
    "-5.5555", "6.6666", "7.7777", "8.8888",
    "9.9999", "10.0000", "11.1111", "12.1212",
    "13.1313", "14.1414", "15.1515", "16.1616",
    "-17.1717", "0.0000", "18.1818", "19.1919",
]
DEPTS = ["Alpha", "Beta", "Gamma", "Delta"]
TEAMS = ["Core", "Field"]
EMPLOYEES = ["Ada", "Ben", "Cy", "Dee"]
EDGE_ROWS = [
    (1, "A", "x", "d01", 5, "1.0000", 1),
    (2, "a", "X", "d02", 18, "2.0000", None),
    (3, "A", "x", "d03", 3, "3.0000", 3),
    (4, "B", "x", "d04", 14, "4.0000", None),
    (5, "b", "y", "d05", 9, "5.0000", 5),
    (6, None, "z", "d06", 1, "6.0000", 6),
    (7, None, "Z", "d07", 20, "7.0000", None),
    (8, "", "x", "d08", 7, "8.0000", 8),
    (9, "", "X", "d09", 12, "9.0000", None),
    (10, "Á", "é", "d10", 2, "10.0000", 10),
    (11, "á", "É", "d11", 17, "11.0000", None),
    (12, "Å", "å", "d12", 6, "12.0000", 12),
    (13, "C", None, "d13", 11, "13.0000", None),
    (14, "C", "", "d14", 4, "14.0000", 14),
    (15, "C", "x", "d15", 15, "15.0000", None),
    (16, "B", "x", "d16", 8, "16.0000", 16),
    (17, "b", "x", "d17", 13, "17.0000", 17),
    (18, "A", "y", "d18", 10, "18.0000", None),
    (19, "A", "x", "d19", 19, "0.0000", 0),
]
PAGED_ROWS = [
    (1, "A", 1, "1.0000", 1),
    (2, "A", 2, "2.0000", None),
    (3, "A", 3, "3.0000", 3),
    (4, "A", 4, "4.0000", 4),
    (5, "A", 5, "5.0000", None),
    (6, "A", 6, "6.0000", 6),
    (7, "A", 7, "7.0000", 7),
    (8, "A", 8, "8.0000", None),
    (9, "A", 9, "9.0000", 9),
    (10, "A", 10, "10.0000", 10),
    (11, "A", 11, "11.0000", 11),
    (12, "A", 12, "12.0000", None),
    (13, "A", 13, "13.0000", 13),
    (14, "A", 14, "14.0000", 14),
    (15, "A", 15, "15.0000", None),
    (16, "B", 16, "16.0000", 16),
    (17, "B", 17, "17.0000", None),
    (18, "B", 18, "18.0000", 18),
]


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


def export(mad: Path, work: Path, env: dict, doc: str, fmt: str, out: str,
           expect: int = 0) -> tuple[int, dict]:
    proc, payload = run_json(mad, ["export", doc, "--cached", "--format", fmt,
                                   "--out", out, "--json"], work, env, expect_exit=expect)
    return proc.returncode, payload


def report_records(payload: dict) -> list[dict]:
    records = []
    for page in payload.get("report", {}).get("pages", []):
        for sec in page.get("sections", []):
            lines = []
            for row in sec.get("rows", []):
                for line in row.get("lines", []):
                    lines.append({"kind": line.get("kind"), "text": line.get("text"),
                                  "frame": line.get("frame") or [0, 0, 0, 0]})
            records.append({"page": page.get("index", 0) + 1, "type": sec.get("type"),
                            "groupLevel": sec.get("groupLevel"), "lines": lines})
    return records


def section_texts(sec: dict) -> list[str]:
    return [line["text"] for line in sec["lines"] if line.get("text") is not None]


def section_values(sec: dict) -> list[str]:
    """Non-empty text of a section in report line order (layout sections)."""
    return [line["text"] for line in sec["lines"] if line.get("text") not in (None, "")]


def section_pairs(sec: dict) -> dict[str, str]:
    """Map each LabelStatic to the first Aggregate to its right on the same frame row."""
    rows: dict[int, list[tuple[float, str, str]]] = {}
    for line in sec["lines"]:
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


def body_values(sec: dict) -> list[str]:
    """Dynamic data-field lines of a Body section in layout order."""
    return [line["text"] if line.get("text") is not None else ""
            for line in sec["lines"] if line.get("kind") == "LabelDynamic"]


def dec(text: str) -> decimal.Decimal:
    return decimal.Decimal(text)


def fmt4(value: decimal.Decimal) -> str:
    return format(value.quantize(decimal.Decimal("0.0001"), rounding=decimal.ROUND_HALF_UP), "f")


def mean_display(values: list[decimal.Decimal]) -> str:
    raw = (sum(values, decimal.Decimal(0)) / decimal.Decimal(len(values))).quantize(
        decimal.Decimal("0.000001"), rounding=decimal.ROUND_HALF_UP)
    return fmt4(raw)


def mutate_stored_aggregate(doc: Path, target: Path, column: str, value: int) -> None:
    """Rewrite one stored aggregate element field in the document archive."""
    data = doc.read_bytes()
    header, body = data[:16], data[16:]
    root = Path(tempfile.mkdtemp(prefix="mad-agg-mutate-"))
    try:
        with tarfile.open(fileobj=io.BytesIO(bz2.decompress(body)), mode="r:") as archive:
            archive.extractall(root)
        db = sqlite3.connect(root / "StoreContent" / "store.sqlite")
        row = db.execute("SELECT identifier FROM RptqDocumentElement "
                         "WHERE functionType IS NOT NULL LIMIT 1").fetchone()
        if row is None:
            raise RuntimeError("no stored aggregate element")
        db.execute(f"UPDATE RptqDocumentElement SET {column}=? WHERE identifier=?",
                   (value, row[0]))
        db.commit()
        db.close()
        output = io.BytesIO()
        with tarfile.open(fileobj=output, mode="w:bz2") as archive:
            for child in os.listdir(root):
                archive.add(root / child, arcname=child)
        target.write_bytes(header + output.getvalue())
    finally:
        shutil.rmtree(root, ignore_errors=True)


def save_doc(mad: Path, work: Path, env: dict, name: str, sql_text: str) -> Path:
    (work / f"{name}.madql").write_text(sql_text, encoding="utf-8")
    out = work / f"{name}.mad"
    if out.exists():
        out.unlink()
    proc, payload = run_json(mad, ["madql", "save", f"{name}.madql", "--bindings", "bindings.json",
                                   "--snapshot", "schema.json", "--out", out.name, "--json"], work, env)
    check(f"save {name}", proc.returncode == 0 and payload.get("ok") is True,
          proc.stdout + proc.stderr)
    return out


def init_layout(mad: Path, work: Path, env: dict, doc: Path) -> dict:
    out = f"{doc.stem}.init.layout.json"
    proc, _ = run_json(mad, ["layout", "init", doc.name, "--style", "table", "--out", out, "--json"],
                       work, env)
    check(f"layout init {doc.stem}", proc.returncode == 0, proc.stdout + proc.stderr)
    return json.loads((work / out).read_text(encoding="utf-8"))


def field_key(init: dict, name: str) -> str:
    for field in init["fields"]:
        key = field["key"]
        if key == name or key.endswith("." + name):
            return key
    raise KeyError(name)


class Layout:
    def __init__(self, init: dict):
        self.layout = {"version": init.get("version", 1), "document": init["document"],
                       "fields": init["fields"], "sections": list(init["sections"]),
                       "groups": [], "elements": []}
        self.sections = {s["type"]: s for s in self.layout["sections"]}
        self.next_section = max(s["id"] for s in self.layout["sections"]) + 1
        self.next_element = max([e["id"] for e in self.layout["elements"]] or [0]) + 1

    def add_section(self, kind: str, height: float, group: int | None = None,
                    group_field: str | None = None) -> int:
        sid = self.next_section
        self.next_section += 1
        sec = {"id": sid, "type": kind, "height": height, "visible": True, "pageBreak": False}
        if group is not None:
            sec["group"] = group
        if group_field is not None:
            sec["groupField"] = group_field
        self.layout["sections"].append(sec)
        return sid

    def add_group(self, index: int, field: str, header: int, footer: int, weight: int) -> None:
        self.layout["groups"].append({"index": index, "field": field,
                                      "sections": [header, footer], "sort": 0, "weight": weight})

    def add(self, kind: str, section: int, x: float, y: float, w: float, h: float, **extra) -> int:
        eid = self.next_element
        self.next_element += 1
        el = {"id": eid, "kind": kind, "section": section,
              "frame": {"x": x, "y": y, "width": w, "height": h},
              "style": extra.pop("style", {"size": 9})}
        el.update(extra)
        self.layout["elements"].append(el)
        return eid

    def agg(self, section: int, x: float, y: float, w: float, h: float,
            function: str, field: str, scope: str, group: int | None = None,
            numeric_format: dict | None = None) -> int:
        spec = {"function": function, "field": field, "scope": scope}
        if group is not None:
            spec["group"] = group
        extra = {"aggregate": spec}
        if numeric_format is not None:
            extra["numericFormat"] = numeric_format
        return self.add("aggregate", section, x, y, w, h, **extra)

    def apply(self, mad: Path, work: Path, env: dict, base: Path, name: str) -> Path:
        path = work / f"{name}.layout.json"
        path.write_text(json.dumps(self.layout, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        proc, check_payload = run_json(mad, ["layout", "check", path.name, "--against", base.name,
                                             "--json"], work, env)
        check(f"layout check {name}", proc.returncode == 0 and check_payload.get("valid") is True,
              proc.stdout + proc.stderr)
        out = work / f"{name}.mad"
        proc, _ = run_json(mad, ["layout", "apply", path.name, "--against", base.name,
                                 "--out", out.name, "--json"], work, env)
        check(f"layout apply {name}", proc.returncode == 0, proc.stdout + proc.stderr)
        return out


def make_fixture(db: Path) -> list[dict]:
    if db.exists():
        db.unlink()
    conn = sqlite3.connect(db)
    conn.executescript("""
    CREATE TABLE staff (
        id INTEGER PRIMARY KEY, dept TEXT NOT NULL, team TEXT NOT NULL,
        employee TEXT NOT NULL, amount TEXT MAD_DECIMAL(18,4), qty INTEGER
    );
    CREATE TABLE edge_groups (
        id INTEGER PRIMARY KEY, outer_key TEXT, inner_key TEXT, detail TEXT,
        seq INTEGER, amount TEXT MAD_DECIMAL(18,4), qty INTEGER
    );
    CREATE TABLE paged (
        id INTEGER PRIMARY KEY, grp TEXT NOT NULL, seq INTEGER,
        amount TEXT MAD_DECIMAL(18,4), qty INTEGER
    );
    CREATE TABLE empty_rows (
        id INTEGER PRIMARY KEY, grp TEXT, amount TEXT MAD_DECIMAL(18,4), qty INTEGER
    );
    CREATE TABLE text_probe (
        id INTEGER PRIMARY KEY, label TEXT, amount TEXT MAD_DECIMAL(18,4), payload BLOB
    );
    CREATE TABLE decimal_contract (
        id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(18,4)
    );
    CREATE TABLE decimal_overflow (
        id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(38,0)
    );
    CREATE TABLE decimal_overflow_fraction (
        id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(38,38)
    );
    CREATE TABLE decimal_avg_limit (
        id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(38,4)
    );
    CREATE TABLE decimal_avg_neighbor (
        id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(38,4)
    );
    """)
    staff = []
    idx = 0
    for dept in DEPTS:
        for team in TEAMS:
            for employee in EMPLOYEES:
                idx += 1
                row = {"id": idx, "dept": dept, "team": team, "employee": f"{employee}{idx:02d}",
                       "amount": AMOUNTS[idx - 1], "qty": (idx * 7) % 13 - 5}
                staff.append(row)
    conn.executemany("INSERT INTO staff VALUES (:id,:dept,:team,:employee,:amount,:qty)", staff)
    conn.executemany("INSERT INTO edge_groups VALUES (?,?,?,?,?,?,?)", EDGE_ROWS)
    conn.executemany("INSERT INTO paged VALUES (?,?,?,?,?)", PAGED_ROWS)
    conn.executemany("INSERT INTO text_probe VALUES (?,?,?,?)", [
        (1, "Beta", "1.00", sqlite3.Binary(b"\x01\x02")),
        (2, "alpha", "2.00", sqlite3.Binary(b"\x03")),
        (3, "gamma", "3.00", sqlite3.Binary(b"")),
    ])
    conn.executemany("INSERT INTO decimal_contract VALUES (?,?)",
                     [(i + 1, value) for i, value in enumerate(
                         ["1.0000", "2.5000", "0.0010", "-0.0000", "7.8901", "-11.3911"])])
    max38 = "9" * 38
    conn.executemany("INSERT INTO decimal_overflow VALUES (?,?)",
                     [(1, max38), (2, "1"), (3, "-" + max38)])
    conn.executemany("INSERT INTO decimal_overflow_fraction VALUES (?,?)",
                     [(1, "12345678901234567890123456789012345678"), (2, "0.1")])
    conn.executemany("INSERT INTO decimal_avg_limit VALUES (?,?)",
                     [(1, "9999999999999999999999999999999999.9999"), (2, "0.0000")])
    conn.executemany("INSERT INTO decimal_avg_neighbor VALUES (?,?)",
                     [(1, "9999999999999999999999999999999999.9998"), (2, "0.0000")])
    conn.commit()
    conn.close()
    return staff


def build_staff(mad: Path, work: Path, env: dict, staff: list[dict]) -> tuple[Path, dict]:
    sql = ("SELECT s.id AS id, s.dept AS dept, s.team AS team, s.employee AS employee,\n"
           "       s.amount AS amount, s.qty AS qty\n"
           "FROM staff AS s\nORDER BY s.id ASC;\n")
    base = save_doc(mad, work, env, "staff", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "dept", "team", "employee", "amount", "qty"]}
    b = Layout(init)
    for sec in b.layout["sections"]:
        if sec["type"] == "detail":
            sec["height"] = 96
        elif sec["type"] in ("page-header", "page-footer", "report-header", "report-footer"):
            sec["height"] = 52
    dept_hdr = b.add_section("group-header", 52, 1, "dept")
    dept_ftr = b.add_section("group-footer", 52, 1, "dept")
    team_hdr = b.add_section("group-header", 34, 2, "team")
    team_ftr = b.add_section("group-footer", 34, 2, "team")
    b.add_group(1, "dept", dept_hdr, dept_ftr, 1)
    b.add_group(2, "team", team_hdr, team_ftr, 2)
    rh = b.sections["report-header"]["id"]
    ph = b.sections["page-header"]["id"]
    pf = b.sections["page-footer"]["id"]
    rf = b.sections["report-footer"]["id"]
    detail = b.sections["detail"]["id"]
    f2 = {"enabled": True, "decimalCount": 2, "locale": "en_US"}
    f4de = {"enabled": True, "decimalCount": 4, "locale": "de_DE"}
    # Report header: repeated SUM with two formats and every function.
    b.add("static-label", rh, 6, 2, 60, 16, text="Report SUM A")
    b.agg(rh, 68, 2, 120, 16, "sum", keys["amount"], "report", numeric_format=f2)
    b.add("static-label", rh, 200, 2, 70, 16, text="Report SUM B")
    b.agg(rh, 272, 2, 140, 16, "sum", keys["amount"], "report", numeric_format=f4de)
    x = 6
    for label, fn, fld in [("RCOUNT", "count", "qty"), ("RMEAN", "mean", "amount"),
                           ("RMIN", "min", "amount"), ("RMAX", "max", "amount"),
                           ("RFIRST", "first", "amount"), ("RLAST", "last", "amount")]:
        b.add("static-label", rh, x, 24, 48, 16, text=label)
        b.agg(rh, x + 48, 24, 96, 16, fn, keys[fld], "report")
        x += 150
    for sec in (ph, pf):
        x = 6
        for label, fn, fld in [("PSUM", "sum", "amount"), ("PCOUNT", "count", "qty"),
                               ("PMEAN", "mean", "amount"), ("PMIN", "min", "amount"),
                               ("PMAX", "max", "amount"), ("PFIRST", "first", "amount"),
                               ("PLAST", "last", "amount")]:
            b.add("static-label", sec, x, 2, 44, 16, text=label)
            b.agg(sec, x + 44, 2, 96, 16, fn, keys[fld], "page")
            x += 146
        b.add("static-label", sec, 6, 26, 60, 16, text="RSHARE")
        b.agg(sec, 68, 26, 140, 16, "sum", keys["amount"], "report")
        b.add("static-label", sec, 220, 26, 60, 16, text="RCOUNT2")
        b.agg(sec, 282, 26, 96, 16, "count", keys["qty"], "report")
    for sec, is_header in ((dept_hdr, True), (dept_ftr, False)):
        x = 6
        if is_header:
            b.add("group-key", sec, 6, 2, 120, 16, group=1)
            x = 132
        for label, fn, fld in [("GSUM", "sum", "amount"), ("GCOUNT", "count", "qty"),
                               ("GMEAN", "mean", "amount"), ("GMIN", "min", "amount"),
                               ("GMAX", "max", "amount"), ("GFIRST", "first", "amount"),
                               ("GLAST", "last", "amount")]:
            b.add("static-label", sec, x, 2, 44, 16, text=label)
            b.agg(sec, x + 44, 2, 92, 16, fn, keys[fld], "group", group=1)
            x += 138
        b.add("static-label", sec, 6, 26, 56, 16, text="RPTIN")
        b.agg(sec, 64, 26, 140, 16, "sum", keys["amount"], "report",
              numeric_format=f2 if not is_header else None)
        b.add("static-label", sec, 214, 26, 60, 16, text="DCOUNT")
        b.agg(sec, 276, 26, 100, 16, "count", keys["qty"], "group", group=1)
    b.add("group-key", team_hdr, 6, 2, 120, 16, group=2)
    b.add("static-label", team_hdr, 132, 2, 44, 16, text="TSUM")
    b.agg(team_hdr, 176, 2, 100, 16, "sum", keys["amount"], "group", group=2)
    b.add("static-label", team_hdr, 286, 2, 52, 16, text="TCOUNT")
    b.agg(team_hdr, 338, 2, 100, 16, "count", keys["qty"], "group", group=2)
    b.add("static-label", team_hdr, 444, 2, 56, 16, text="TRPT")
    b.agg(team_hdr, 500, 2, 100, 16, "sum", keys["amount"], "report")
    b.add("static-label", team_ftr, 6, 2, 44, 16, text="TSUM")
    b.agg(team_ftr, 50, 2, 100, 16, "sum", keys["amount"], "group", group=2)
    b.add("static-label", team_ftr, 158, 2, 52, 16, text="TFIRST")
    b.agg(team_ftr, 210, 2, 100, 16, "first", keys["amount"], "group", group=2)
    b.add("static-label", team_ftr, 318, 2, 48, 16, text="TLAST")
    b.agg(team_ftr, 366, 2, 100, 16, "last", keys["amount"], "group", group=2)
    b.add("static-label", team_ftr, 474, 2, 54, 16, text="TCOUNT")
    b.agg(team_ftr, 528, 2, 80, 16, "count", keys["qty"], "group", group=2)
    x = 4
    for name, width in [("id", 26), ("dept", 44), ("team", 40), ("employee", 54),
                        ("amount", 76), ("qty", 28)]:
        b.add("data-field", detail, x, 4, width, 18, field=keys[name], text=f"[{name}]")
        x += width + 2
    b.add("static-label", detail, 4, 30, 50, 16, text="RSUM")
    b.agg(detail, 56, 30, 100, 16, "sum", keys["amount"], "report")
    b.add("static-label", detail, 164, 30, 50, 16, text="PSUM")
    b.agg(detail, 216, 30, 100, 16, "sum", keys["amount"], "page")
    b.add("static-label", detail, 324, 30, 50, 16, text="DCOUNT")
    b.agg(detail, 376, 30, 100, 16, "count", keys["qty"], "group", group=1)
    b.add("static-label", detail, 4, 56, 54, 16, text="RMEAN")
    b.agg(detail, 60, 56, 100, 16, "mean", keys["amount"], "report")
    b.add("static-label", detail, 168, 56, 50, 16, text="RLAST")
    b.agg(detail, 220, 56, 100, 16, "last", keys["amount"], "report")
    row_items = [("FSUM", "sum", "amount", f2), ("FCOUNT", "count", "qty", None),
                 ("FMEAN", "mean", "amount", None), ("FMIN", "min", "amount", None)]
    row2_items = [("FMAX", "max", "amount", None), ("FFIRST", "first", "amount", None),
                  ("FLAST", "last", "amount", None)]
    for row_y, items in ((2, row_items), (26, row2_items)):
        x = 6
        for label, fn, fld, numeric_format in items:
            b.add("static-label", rf, x, row_y, 44, 16, text=label)
            b.agg(rf, x + 44, row_y, 92, 16, fn, keys[fld], "report", numeric_format=numeric_format)
            x += 138
    doc = b.apply(mad, work, env, base, "staff_render")
    return doc, keys


def verify_staff(mad: Path, work: Path, env: dict, doc: Path, staff: list[dict]) -> None:
    proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("staff refresh", proc.returncode == 0 and payload.get("ok") is True, proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, doc.name, "json-report", "staff.json-report.json")
    check("staff json-report export", rc == 0)
    payload = json.loads((work / "staff.json-report.json").read_text(encoding="utf-8"))
    records = report_records(payload)
    rows_by_id = {str(r["id"]): r for r in staff}
    amounts = [dec(r["amount"]) for r in staff]
    total = sum(amounts, decimal.Decimal(0))
    nonnull_qty = [r["qty"] for r in staff if r["qty"] is not None]
    ordered_staff = sorted(staff, key=lambda r: (r["dept"].lower(), r["team"].lower(), r["id"]))
    report_values = {
        "sum": fmt4(total),
        "count": str(len(nonnull_qty)),
        "mean": mean_display(amounts),
        "min": fmt4(min(amounts)),
        "max": fmt4(max(amounts)),
        "first": fmt4(dec(ordered_staff[0]["amount"])),
        "last": fmt4(dec(ordered_staff[-1]["amount"])),
    }
    pages = sorted({r["page"] for r in records})
    bodies = [r for r in records if r["type"] == "Body"]
    check("staff renders 32 detail rows on 5 pages", len(bodies) == 32 and pages == [1, 2, 3, 4, 5],
          (len(bodies), pages))
    # Independent row membership per page from the visible detail ids.
    page_ids: dict[int, list[str]] = {}
    body_widths = []
    for body in bodies:
        vals = body_values(body)
        body_widths.append(len(vals))
        if len(vals) >= 6:
            page_ids.setdefault(body["page"], []).append(vals[0])
    check("every staff body has six data fields", set(body_widths) == {6}, body_widths)
    check("staff details appear once each in query order",
          sorted([i for ids in page_ids.values() for i in ids], key=int) == [str(i) for i in range(1, 33)],
          sorted([i for ids in page_ids.values() for i in ids], key=int))
    # Page aggregates on every page header/footer and repeated detail placements.
    page_expected = {}
    for page, ids in page_ids.items():
        values = [dec(rows_by_id[i]["amount"]) for i in ids]
        qtys = [rows_by_id[i]["qty"] for i in ids if rows_by_id[i]["qty"] is not None]
        page_expected[page] = {
            "PSUM": fmt4(sum(values, decimal.Decimal(0))),
            "PCOUNT": str(len(qtys)),
            "PMEAN": mean_display(values),
            "PMIN": fmt4(min(values)),
            "PMAX": fmt4(max(values)),
            "PFIRST": fmt4(values[0]),
            "PLAST": fmt4(values[-1]),
            "RSHARE": fmt4(total),
            "RCOUNT2": str(len(nonnull_qty)),
        }
    page_bad = []
    for rec in records:
        if rec["type"] in ("PageHeader", "PageFooter"):
            pairs = section_pairs(rec)
            expected = page_expected.get(rec["page"], {})
            for key, value in expected.items():
                if pairs.get(key) != value:
                    page_bad.append((rec["page"], rec["type"], key, pairs.get(key), value))
    check("page header/footer aggregates match actual page detail membership", not page_bad, page_bad)
    # Detail placements: report SUM/mean/last and page SUM and dept count on every employee.
    dept_qty = {}
    for dept in DEPTS:
        dept_qty[dept] = str(sum(1 for r in staff if r["dept"] == dept and r["qty"] is not None))
    detail_bad = []
    detail_pairs_count = 0
    for body in bodies:
        vals = body_values(body)
        if len(vals) != 6:
            continue
        row = rows_by_id[vals[0]]
        pairs = section_pairs(body)
        detail_pairs_count += len(pairs)
        expected = {
            "RSUM": fmt4(total), "PSUM": page_expected[body["page"]]["PSUM"],
            "DCOUNT": dept_qty[row["dept"]], "RMEAN": report_values["mean"],
            "RLAST": report_values["last"],
        }
        for key, value in expected.items():
            if pairs.get(key) != value:
                detail_bad.append((vals[0], key, pairs.get(key), value))
    check("report total, dept count and page total repeat correctly in every detail row",
          not detail_bad and detail_pairs_count == 32 * 5, (detail_bad[:5], detail_pairs_count))
    # Report header/footer values and repeated formats.
    headers = [r for r in records if r["type"] == "ReportHeader"]
    footers = [r for r in records if r["type"] == "ReportFooter"]
    check("staff has one report header/footer", len(headers) == 1 and len(footers) == 1,
          (len(headers), len(footers)))
    if headers and footers:
        hp = section_pairs(headers[0])
        fp = section_pairs(footers[0])
        check("report header SUM and every function use independent expected values",
              hp.get("Report SUM A") == "$1,254.72" and
              hp.get("Report SUM B") == "1.254,7178\u00a0\u20ac" and
              hp.get("RCOUNT") == report_values["count"] and
              hp.get("RMEAN") == report_values["mean"] and
              hp.get("RMIN") == report_values["min"] and
              hp.get("RMAX") == report_values["max"] and
              hp.get("RFIRST") == report_values["first"] and
              hp.get("RLAST") == report_values["last"], hp)
        check("report footer SUM/mean/min/max/first/last/count match report values",
              fp.get("FSUM") == "$1,254.72" and fp.get("FCOUNT") == report_values["count"] and
              fp.get("FMEAN") == report_values["mean"] and fp.get("FMIN") == report_values["min"] and
              fp.get("FMAX") == report_values["max"] and fp.get("FFIRST") == report_values["first"] and
              fp.get("FLAST") == report_values["last"], fp)
    # Group headers and footers: dept (level 0) and team (level 1).
    group_headers = [r for r in records if r["type"] == "GroupHeader"]
    group_footers = [r for r in records if r["type"] == "GroupFooter"]
    check("staff has 4 department and 8 team group headers/footers",
          len([r for r in group_headers if r["groupLevel"] == 0]) == 4 and
          len([r for r in group_headers if r["groupLevel"] == 1]) == 8 and
          len(group_footers) == 12,
          (len(group_headers), len(group_footers)))
    # Walk groups by header keys and visible detail rows; compare footers to those rows.
    current_dept = None
    current_team = None
    group_rows: dict[tuple[int, str], list[dict]] = {}
    group_header_pairs: dict[tuple[int, str], dict] = {}
    group_footer_pairs: dict[tuple[int, str], dict] = {}
    for rec in records:
        if rec["type"] == "GroupHeader":
            key = next((line["text"] for line in rec["lines"] if line["kind"] == "GroupKey"), "")
            if rec["groupLevel"] == 0:
                current_dept = key
                group_header_pairs[(0, key)] = section_pairs(rec)
                group_rows.setdefault((0, key), [])
            else:
                current_team = key
                group_header_pairs[(1, f"{current_dept}/{key}")] = section_pairs(rec)
                group_rows.setdefault((1, f"{current_dept}/{key}"), [])
        elif rec["type"] == "Body":
            vals = body_values(rec)
            if len(vals) == 6:
                row = rows_by_id[vals[0]]
                group_rows.setdefault((0, current_dept), []).append(row)
                group_rows.setdefault((1, f"{current_dept}/{current_team}"), []).append(row)
        elif rec["type"] == "GroupFooter":
            key = next((line["text"] for line in rec["lines"] if line["kind"] == "GroupKey"), None)
            # Group footers have no group key; identify from current headers.
            ident = current_dept if rec["groupLevel"] == 0 else f"{current_dept}/{current_team}"
            group_footer_pairs[(rec["groupLevel"], ident)] = section_pairs(rec)
    group_bad = []
    for (lvl, ident), rows in group_rows.items():
        vals = [dec(r["amount"]) for r in rows]
        qtys = [r["qty"] for r in rows if r["qty"] is not None]
        hp = group_header_pairs.get((lvl, ident), {})
        fp = group_footer_pairs.get((lvl, ident), {})
        if lvl == 0:
            expected = {
                "GSUM": fmt4(sum(vals, decimal.Decimal(0))),
                "GCOUNT": str(len(qtys)),
                "GMEAN": mean_display(vals),
                "GMIN": fmt4(min(vals)),
                "GMAX": fmt4(max(vals)),
                "GFIRST": fmt4(dec(rows[0]["amount"])),
                "GLAST": fmt4(dec(rows[-1]["amount"])),
                "DCOUNT": str(len(qtys)),
            }
            for key, val in expected.items():
                if hp.get(key) != val:
                    group_bad.append(("header", ident, key, hp.get(key), val))
                if fp.get(key) != val:
                    group_bad.append(("footer", ident, key, fp.get(key), val))
            if hp.get("RPTIN") != fmt4(total):
                group_bad.append(("header", ident, "RPTIN", hp.get("RPTIN"), fmt4(total)))
            if fp.get("RPTIN") != "$1,254.72":
                group_bad.append(("footer", ident, "RPTIN", fp.get("RPTIN"), "$1,254.72"))
        else:
            expected = {
                "TSUM": fmt4(sum(vals, decimal.Decimal(0))),
                "TCOUNT": str(len(qtys)),
                "TFIRST": fmt4(dec(rows[0]["amount"])),
                "TLAST": fmt4(dec(rows[-1]["amount"])),
            }
            for key, val in expected.items():
                if key in ("TSUM", "TCOUNT") and hp.get(key) != val:
                    group_bad.append(("header", ident, key, hp.get(key), val))
                if fp.get(key) != val:
                    group_bad.append(("footer", ident, key, fp.get(key), val))
            if hp.get("TRPT") != fmt4(total):
                group_bad.append(("header", ident, "TRPT", hp.get("TRPT"), fmt4(total)))
    check("group header/footer totals cover their complete displayed group", not group_bad, group_bad[:8])
    # At least one group spans pages and still reports one complete total.
    team_pages: dict[tuple[int, str], set[int]] = {}
    current_dept = current_team = None
    for rec in records:
        if rec["type"] == "GroupHeader":
            key = next((line["text"] for line in rec["lines"] if line["kind"] == "GroupKey"), "")
            if rec["groupLevel"] == 0:
                current_dept = key
            else:
                current_team = key
        elif rec["type"] == "Body":
            team_pages.setdefault((0, current_dept), set()).add(rec["page"])
            team_pages.setdefault((1, f"{current_dept}/{current_team}"), set()).add(rec["page"])
    check("a department group spans more than one page", any(len(v) > 1 for v in team_pages.values()),
          team_pages)
    # HTML export independently shows the repeated formatted totals.
    rc, _ = export(mad, work, env, doc.name, "html", "staff.html")
    html = (work / "staff.html").read_text(encoding="utf-8") if rc == 0 else ""
    check("staff html export succeeds and contains the exact report and group totals",
          rc == 0 and "1254.7178" in html and "$1,254.72" in html and "1128.0591" in html,
          html[:400])


def walk_nested_pairs(records: list[dict]) -> tuple[list[dict], dict]:
    """Collect outer/inner groups with their footer label/value maps and detail ids."""
    groups: list[dict] = []
    report_footer: dict = {}
    for sec in records:
        if sec["type"] == "GroupHeader" and sec["groupLevel"] == 0:
            key = next((l["text"] for l in sec["lines"] if l["kind"] == "GroupKey"), "")
            groups.append({"key": key, "details": [], "inner": [], "footer": None})
        elif sec["type"] == "GroupHeader" and sec["groupLevel"] == 1:
            key = next((l["text"] for l in sec["lines"] if l["kind"] == "GroupKey"), "")
            groups[-1]["inner"].append({"key": key, "details": [], "footer": None})
        elif sec["type"] == "Body":
            vals = body_values(sec)
            groups[-1]["details"].append(vals)
            groups[-1]["inner"][-1]["details"].append(vals)
        elif sec["type"] == "GroupFooter" and sec["groupLevel"] == 0:
            groups[-1]["footer"] = section_pairs(sec)
        elif sec["type"] == "GroupFooter" and sec["groupLevel"] == 1:
            groups[-1]["inner"][-1]["footer"] = section_pairs(sec)
        elif sec["type"] == "ReportFooter":
            report_footer = section_pairs(sec)
    return groups, report_footer


def add_agg_row(b: Layout, section: int, y: float, prefix: str, keys: dict,
                scope: str, group: int | None = None) -> None:
    specs = [("SUM", "sum", "amount"), ("COUNTA", "count", "amount"),
             ("COUNTQ", "count", "qty"), ("MEAN", "mean", "amount"),
             ("MIN", "min", "amount"), ("MAX", "max", "amount"),
             ("FIRST", "first", "amount"), ("LAST", "last", "amount")]
    x = 6.0
    for offset, (label, fn, fld) in enumerate(specs):
        if offset == 4:
            x = 6.0
            y += 22
        b.add("static-label", section, x, y, 46, 16, text=prefix + label)
        b.agg(section, x + 46, y, 84, 16, fn, keys[fld], scope, group=group)
        x += 136


def build_edge(mad: Path, work: Path, env: dict) -> Path:
    sql = ("SELECT e.id AS id, e.outer_key AS outer_key, e.inner_key AS inner_key,\n"
           "       e.detail AS detail, e.seq AS seq, e.amount AS amount, e.qty AS qty\n"
           "FROM edge_groups AS e\nORDER BY e.seq ASC;\n")
    base = save_doc(mad, work, env, "edges", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "outer_key", "inner_key",
                                                     "detail", "seq", "amount", "qty"]}
    b = Layout(init)
    for sec in b.layout["sections"]:
        if sec["type"] in ("report-footer", "page-footer"):
            sec["height"] = 60
    outer_h = b.add_section("group-header", 26, 1, "outer_key")
    outer_f = b.add_section("group-footer", 64, 1, "outer_key")
    inner_h = b.add_section("group-header", 26, 2, "inner_key")
    inner_f = b.add_section("group-footer", 64, 2, "inner_key")
    b.add_group(1, "outer_key", outer_h, outer_f, 1)
    b.add_group(2, "inner_key", inner_h, inner_f, 2)
    detail = b.sections["detail"]["id"]
    b.add("group-key", outer_h, 6, 4, 160, 16, group=1)
    b.add("group-key", inner_h, 6, 4, 160, 16, group=2)
    x = 6
    for name, width in [("id", 30), ("outer_key", 50), ("inner_key", 50), ("detail", 50),
                        ("seq", 30), ("amount", 90), ("qty", 30)]:
        b.add("data-field", detail, x, 2, width, 18, field=keys[name], text=f"[{name}]")
        x += width + 2
    add_agg_row(b, outer_f, 3, "O", keys, "group", 1)
    add_agg_row(b, inner_f, 3, "I", keys, "group", 2)
    rf = b.sections["report-footer"]["id"]
    add_agg_row(b, rf, 3, "R", keys, "report")
    return b.apply(mad, work, env, base, "edges_grouped")


def verify_edge(mad: Path, work: Path, env: dict, doc: Path) -> None:
    proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("edge refresh", proc.returncode == 0 and payload.get("ok") is True, proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, doc.name, "json-report", "edges.json-report.json")
    check("edge json-report export", rc == 0)
    payload = json.loads((work / "edges.json-report.json").read_text(encoding="utf-8"))
    records = report_records(payload)
    rows = {str(r[0]): {"id": str(r[0]), "outer": r[1], "inner": r[2], "detail": r[3],
                        "seq": r[4], "amount": r[5], "qty": r[6]} for r in EDGE_ROWS}
    groups, report_footer = walk_nested_pairs(records)
    outer_keys = [g["key"] for g in groups]
    detail_ids = [vals[0] for g in groups for vals in g["details"]]
    check("edge details render once each (1-19)",
          sorted(detail_ids, key=int) == [str(i) for i in range(1, 20)], detail_ids)
    check("edge folds A/a, B/b, Á/á, Å/å and keeps NULL versus empty distinct",
          len(groups) == 7 and len(outer_keys) == 7 and
          sorted(vals[0] for vals in groups[0]["details"]) == ["6", "7"] and
          sorted(vals[0] for vals in groups[1]["details"]) == ["8", "9"] and
          sum(dec(g["footer"].get("OSUM", "NaN")) for g in groups) ==
          sum((dec(r[5]) for r in EDGE_ROWS), decimal.Decimal(0)),
          (outer_keys, [g["footer"] for g in groups]))
    check("edge outer footer sums 24, 42 and 21 fold rows from both spellings",
          any(dec(g["footer"].get("OSUM", "NaN")) == decimal.Decimal(24) for g in groups) and
          any(dec(g["footer"].get("OSUM", "NaN")) == decimal.Decimal(42) for g in groups) and
          any(dec(g["footer"].get("OSUM", "NaN")) == decimal.Decimal(21) for g in groups),
          [g["footer"].get("OSUM") for g in groups])
    group_bad = []
    for outer in groups:
        outer_rows = [rows[vals[0]] for vals in outer["details"]]
        inner_nodes = outer["inner"]
        # Outer footer covers all outer detail rows.
        def check_node(node_rows: list[dict], footer: dict, prefix: str, ident: object) -> None:
            amounts = [dec(r["amount"]) for r in node_rows]
            qtys = [r["qty"] for r in node_rows if r["qty"] is not None]
            expected = {
                prefix + "SUM": fmt4(sum(amounts, decimal.Decimal(0))),
                prefix + "COUNTA": fmt4(decimal.Decimal(len(node_rows))),
                prefix + "COUNTQ": str(len(qtys)),
                prefix + "MEAN": mean_display(amounts),
                prefix + "MIN": fmt4(min(amounts)),
                prefix + "MAX": fmt4(max(amounts)),
                prefix + "FIRST": fmt4(dec(node_rows[0]["amount"])),
                prefix + "LAST": fmt4(dec(node_rows[-1]["amount"])),
            }
            for key, val in expected.items():
                if footer.get(key) != val:
                    group_bad.append((ident, key, footer.get(key), val))
        check_node(outer_rows, outer["footer"], "O", outer["key"])
        for inner in inner_nodes:
            inner_rows = [rows[vals[0]] for vals in inner["details"]]
            check_node(inner_rows, inner["footer"], "I", (outer["key"], inner["key"]))
    check("edge outer, inner and report footers match their displayed rows for all functions",
          not group_bad and
          len([inner for outer in groups for inner in outer["inner"]]) == 11 and
          all(g["footer"].get("RSUM") is None for g in groups), group_bad[:8])
    amount_vals = [dec(str(r[5])) for r in EDGE_ROWS]
    qty_vals = [r[6] for r in EDGE_ROWS if r[6] is not None]
    report_expected = {
        "RSUM": fmt4(sum(amount_vals, decimal.Decimal(0))),
        "RCOUNTA": fmt4(decimal.Decimal(len(amount_vals))),
        "RCOUNTQ": str(len(qty_vals)),
        "RMEAN": mean_display(amount_vals),
        "RMIN": fmt4(min(amount_vals)),
        "RMAX": fmt4(max(amount_vals)),
        "RFIRST": fmt4(dec(str(EDGE_ROWS[0][5]))),
        "RLAST": None,
    }
    # Report First/Last follow visible traversal order, not raw fixture insert order.
    ordered_detail_ids = [vals[0] for g in groups for vals in g["details"]]
    report_expected["RFIRST"] = fmt4(dec(rows[ordered_detail_ids[0]]["amount"]))
    report_expected["RLAST"] = fmt4(dec(rows[ordered_detail_ids[-1]]["amount"]))
    check("edge report footer all-function totals match the 19 fixture rows",
          all(report_footer.get(k) == v for k, v in report_expected.items()),
          (report_footer, report_expected))
    # Each footer First/Last value equals the first/last visible detail row in that group.
    first_last_bad = []
    for outer in groups:
        orows = [rows[vals[0]] for vals in outer["details"]]
        if outer["footer"].get("OFIRST") != fmt4(dec(orows[0]["amount"])) or \
           outer["footer"].get("OLAST") != fmt4(dec(orows[-1]["amount"])):
            first_last_bad.append(("outer", outer["key"]))
        for inner in outer["inner"]:
            irows = [rows[vals[0]] for vals in inner["details"]]
            if inner["footer"].get("IFIRST") != fmt4(dec(irows[0]["amount"])) or \
               inner["footer"].get("ILAST") != fmt4(dec(irows[-1]["amount"])):
                first_last_bad.append(("inner", outer["key"], inner["key"]))
    check("First/Last follow report traversal within every outer and inner group",
          not first_last_bad, first_last_bad)


def build_paged(mad: Path, work: Path, env: dict) -> Path:
    sql = ("SELECT p.id AS id, p.grp AS grp, p.seq AS seq, p.amount AS amount, p.qty AS qty\n"
           "FROM paged AS p\nORDER BY p.id ASC;\n")
    base = save_doc(mad, work, env, "paged", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "grp", "seq", "amount", "qty"]}
    b = Layout(init)
    for sec in b.layout["sections"]:
        if sec["type"] == "detail":
            sec["height"] = 96
        elif sec["type"] in ("page-header", "page-footer"):
            sec["height"] = 44
        elif sec["type"] == "report-footer":
            sec["height"] = 32
    gh = b.add_section("group-header", 26, 1, "grp")
    gf = b.add_section("group-footer", 26, 1, "grp")
    b.add_group(1, "grp", gh, gf, 1)
    b.add("group-key", gh, 6, 4, 120, 16, group=1)
    detail = b.sections["detail"]["id"]
    x = 6
    for name, width in [("id", 40), ("grp", 40), ("seq", 40), ("amount", 100), ("qty", 40)]:
        b.add("data-field", detail, x, 2, width, 90, field=keys[name], text=f"[{name}]")
        x += width + 4
    for sec, prefix in ((b.sections["page-header"]["id"], "PH"),
                        (b.sections["page-footer"]["id"], "PF")):
        b.add("static-label", sec, 6, 2, 50, 16, text=prefix + "SUM")
        b.agg(sec, 58, 2, 90, 16, "sum", keys["amount"], "page")
        b.add("static-label", sec, 160, 2, 50, 16, text=prefix + "COUNT")
        b.agg(sec, 212, 2, 60, 16, "count", keys["qty"], "page")
        b.add("static-label", sec, 280, 2, 50, 16, text=prefix + "FIRST")
        b.agg(sec, 332, 2, 90, 16, "first", keys["amount"], "page")
        b.add("static-label", sec, 430, 2, 50, 16, text=prefix + "LAST")
        b.agg(sec, 482, 2, 90, 16, "last", keys["amount"], "page")
    b.add("static-label", gf, 6, 4, 50, 16, text="GSUM")
    b.agg(gf, 58, 4, 100, 16, "sum", keys["amount"], "group", group=1)
    b.add("static-label", gf, 170, 4, 54, 16, text="GCOUNT")
    b.agg(gf, 226, 4, 60, 16, "count", keys["qty"], "group", group=1)
    b.add("static-label", gf, 300, 4, 50, 16, text="GFIRST")
    b.agg(gf, 352, 4, 90, 16, "first", keys["amount"], "group", group=1)
    b.add("static-label", gf, 450, 4, 50, 16, text="GLAST")
    b.agg(gf, 502, 4, 90, 16, "last", keys["amount"], "group", group=1)
    rf = b.sections["report-footer"]["id"]
    b.add("static-label", rf, 6, 4, 50, 16, text="RSUM")
    b.agg(rf, 58, 4, 100, 16, "sum", keys["amount"], "report")
    return b.apply(mad, work, env, base, "paged_grouped")


def verify_paged(mad: Path, work: Path, env: dict, doc: Path) -> None:
    proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("paged refresh", proc.returncode == 0 and payload.get("ok") is True, proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, doc.name, "json-report", "paged.json-report.json")
    check("paged json-report export", rc == 0)
    payload = json.loads((work / "paged.json-report.json").read_text(encoding="utf-8"))
    records = report_records(payload)
    rows = {str(r[0]): r for r in PAGED_ROWS}
    bodies = [r for r in records if r["type"] == "Body"]
    pages = sorted({r["page"] for r in records if r["type"] in ("Body", "PageHeader", "PageFooter")})
    page_ids: dict[int, list[str]] = {}
    for body in bodies:
        vals = body_values(body)
        if len(vals) >= 5:
            page_ids.setdefault(body["page"], []).append(vals[0])
    check("paged report renders 18 details across multiple pages",
          len(bodies) == 18 and len(pages) >= 2, (len(bodies), pages))
    page_bad = []
    for rec in records:
        if rec["type"] in ("PageHeader", "PageFooter"):
            ids = page_ids.get(rec["page"], [])
            vals = [dec(str(rows[i][3])) for i in ids]
            qtys = [rows[i][4] for i in ids if rows[i][4] is not None]
            prefix = "PH" if rec["type"] == "PageHeader" else "PF"
            pairs = section_pairs(rec)
            expected = {
                prefix + "SUM": fmt4(sum(vals, decimal.Decimal(0))),
                prefix + "COUNT": str(len(qtys)),
                prefix + "FIRST": fmt4(vals[0]) if vals else "",
                prefix + "LAST": fmt4(vals[-1]) if vals else "",
            }
            for key, val in expected.items():
                if pairs.get(key) != val:
                    page_bad.append((rec["page"], rec["type"], key, pairs.get(key), val))
    check("paged page totals use the actual body rows on each page", not page_bad, page_bad)
    group_footers = [r for r in records if r["type"] == "GroupFooter"]
    expected_groups = {}
    for grp in ("A", "B"):
        grows = [r for r in PAGED_ROWS if r[1] == grp]
        vals = [dec(r[3]) for r in grows]
        qtys = [r[4] for r in grows if r[4] is not None]
        expected_groups[grp] = {
            "GSUM": fmt4(sum(vals, decimal.Decimal(0))),
            "GCOUNT": str(len(qtys)),
            "GFIRST": fmt4(vals[0]),
            "GLAST": fmt4(vals[-1]),
        }
    footer_bad = []
    # Walk header keys.
    seen_footers = {}
    header_key = None
    for rec in records:
        if rec["type"] == "GroupHeader":
            header_key = next((line["text"] for line in rec["lines"] if line["kind"] == "GroupKey"), None)
        elif rec["type"] == "GroupFooter":
            pairs = section_pairs(rec)
            expected = expected_groups.get(header_key, {})
            for key, val in expected.items():
                if pairs.get(key) != val:
                    footer_bad.append((header_key, key, pairs.get(key), val))
            seen_footers[header_key] = pairs
    check("group split across pages renders one complete footer total",
          len(group_footers) == 2 and not footer_bad and
          len({body["page"] for body in bodies
               if body_values(body) and body_values(body)[1] == "A"}) >= 2 and
          seen_footers.get("A", {}).get("GSUM") == "120.0000" and
          seen_footers.get("B", {}).get("GSUM") == "51.0000",
          (len(group_footers), footer_bad, seen_footers))
    report_footer = next((section_pairs(r) for r in records if r["type"] == "ReportFooter"), {})
    check("paged report footer remains the whole-report total",
          report_footer.get("RSUM") == "171.0000", report_footer)


def build_empty(mad: Path, work: Path, env: dict) -> Path:
    sql = ("SELECT e.id AS id, e.grp AS grp, e.amount AS amount, e.qty AS qty\n"
           "FROM empty_rows AS e\nORDER BY e.id ASC;\n")
    base = save_doc(mad, work, env, "empty", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "grp", "amount", "qty"]}
    b = Layout(init)
    for sec in b.layout["sections"]:
        if sec["type"] in ("report-header", "page-header", "page-footer", "report-footer"):
            sec["height"] = 72
    for sec_id, prefix, scope in ((b.sections["report-header"]["id"], "RH", "report"),
                                  (b.sections["page-header"]["id"], "PH", "page"),
                                  (b.sections["page-footer"]["id"], "PF", "page"),
                                  (b.sections["report-footer"]["id"], "RF", "report")):
        x = 6.0
        y = 4.0
        for offset, (label, fn, fld) in enumerate([("SUM", "sum", "amount"),
                                                   ("COUNTQ", "count", "qty"),
                                                   ("COUNTA", "count", "amount"),
                                                   ("MEAN", "mean", "amount"),
                                                   ("MIN", "min", "amount"),
                                                   ("MAX", "max", "amount"),
                                                   ("FIRST", "first", "amount"),
                                                   ("LAST", "last", "amount")]):
            if offset == 4:
                x = 6.0
                y += 24
            b.add("static-label", sec_id, x, y, 50, 16, text=prefix + label)
            b.agg(sec_id, x + 50, y, 88, 16, fn, keys[fld], scope)
            x += 140
    return b.apply(mad, work, env, base, "empty_agg")


def verify_empty(mad: Path, work: Path, env: dict, doc: Path) -> None:
    proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("empty aggregate refresh publishes zero rows",
          proc.returncode == 0 and payload.get("available", {}).get("rowCount") == 0,
          proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, doc.name, "json-report", "empty_agg.json-report.json")
    check("empty aggregate json-report export succeeds", rc == 0)
    payload = json.loads((work / "empty_agg.json-report.json").read_text(encoding="utf-8"))
    records = report_records(payload)
    pages = sorted({r["page"] for r in records})
    bodies = [r for r in records if r["type"] == "Body"]
    check("empty report has no details and renders aggregate bands", len(bodies) == 0 and len(records) >= 2,
          (len(bodies), [r["type"] for r in records]))
    expected_blank = {"SUM", "COUNTQ", "COUNTA", "MEAN", "MIN", "MAX", "FIRST", "LAST"}
    bad = []
    for rec in records:
        if rec["type"] in ("ReportHeader", "PageHeader", "PageFooter", "ReportFooter"):
            prefix = {"ReportHeader": "RH", "PageHeader": "PH",
                      "PageFooter": "PF", "ReportFooter": "RF"}[rec["type"]]
            pairs = section_pairs(rec)
            for key in expected_blank:
                got = pairs.get(prefix + key)
                if key == "COUNTQ":
                    if got != "0":
                        bad.append((rec["type"], key, got))
                elif key == "COUNTA":
                    if got != "0.0000":
                        bad.append((rec["type"], key, got))
                elif got not in (None, ""):
                    bad.append((rec["type"], key, got))
    check("empty/all-NULL report bands keep NULL values blank and count zero", not bad, bad)


def build_text_probe(mad: Path, work: Path, env: dict) -> Path:
    sql = "SELECT t.id AS id, t.label AS label, t.amount AS amount, t.payload AS payload\nFROM text_probe AS t\nORDER BY t.id ASC;\n"
    base = save_doc(mad, work, env, "text_probe", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "label", "amount", "payload"]}
    b = Layout(init)
    rh = b.sections["report-header"]["id"]
    b.add("static-label", rh, 6, 2, 50, 16, text="MINLABEL")
    b.agg(rh, 58, 2, 80, 16, "min", keys["label"], "report")
    b.add("static-label", rh, 150, 2, 50, 16, text="MAXLABEL")
    b.agg(rh, 202, 2, 80, 16, "max", keys["label"], "report")
    b.add("static-label", rh, 300, 2, 50, 16, text="COUNTLABEL")
    b.agg(rh, 352, 2, 60, 16, "count", keys["label"], "report")
    return b.apply(mad, work, env, base, "text_probe_agg")


def verify_refusals(mad: Path, work: Path, env: dict, text_doc: Path) -> None:
    # Text MIN/MAX use the report's folded collation; COUNT on text is allowed.
    proc, payload = run_json(mad, ["refresh", text_doc.name, "--json"], work, env)
    check("text probe refresh", proc.returncode == 0 and payload.get("ok") is True,
          proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, text_doc.name, "json-report", "text_probe.json-report.json")
    records = report_records(json.loads((work / "text_probe.json-report.json").read_text())) if rc == 0 else []
    header = next((r for r in records if r["type"] == "ReportHeader"), None)
    pairs = section_pairs(header) if header else {}
    check("text MIN/MAX follow LSASC folded order (Beta/alpha/gamma -> alpha/gamma) and COUNT counts non-NULL",
          rc == 0 and pairs.get("MINLABEL") == "alpha" and pairs.get("MAXLABEL") == "gamma" and
          pairs.get("COUNTLABEL") == "3", pairs)

    init = json.loads((work / "text_probe.init.layout.json").read_text(encoding="utf-8"))
    keys = {n: field_key(init, n) for n in ["id", "label", "amount", "payload"]}
    # Build single-aggregate documents so each incompatible type is isolated.
    for name, fn, field_name in (("sum_text", "sum", "label"), ("mean_text", "mean", "label"),
                                 ("sum_blob", "sum", "payload")):
        base = work / "text_probe.mad"
        b = Layout(init)
        rh = b.sections["report-header"]["id"]
        b.add("static-label", rh, 6, 2, 60, 16, text="BAD")
        b.agg(rh, 68, 2, 100, 16, fn, keys[field_name], "report")
        doc = b.apply(mad, work, env, base, name)
        proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
        check(f"{fn} on {field_name} refresh succeeds", proc.returncode == 0, proc.stdout + proc.stderr)
        rc, failed = export(mad, work, env, doc.name, "json-report", f"{name}.json-report.json", expect=None)
        check(f"{fn} on text/blob field refuses rendered export instead of returning zero",
              rc != 0 and isinstance(failed, dict), (rc, failed))
    # Layout authoring refuses unknown function, unknown scope and missing group context.
    cases = [
        ("unknown_function", {"function": "median", "field": keys["amount"], "scope": "report"},
         "unknown-aggregate"),
        ("unknown_scope", {"function": "sum", "field": keys["amount"], "scope": "worksheet"},
         "unknown-scope"),
        ("unknown_group", {"function": "sum", "field": keys["amount"], "scope": "group", "group": 99},
         "unknown-group"),
    ]
    for name, aggregate_spec, expected_issue in cases:
        b = Layout(init)
        rh = b.sections["report-header"]["id"]
        b.add("aggregate", rh, 6, 2, 100, 16, aggregate=aggregate_spec)
        path = work / f"{name}.layout.json"
        path.write_text(json.dumps(b.layout, indent=2) + "\n", encoding="utf-8")
        proc, payload = run_json(mad, ["layout", "check", path.name, "--against",
                                       "text_probe.mad", "--json"], work, env, expect_exit=None)
        issues = [d.get("code") for d in (payload.get("diagnostics") or [])]
        check(f"layout check refuses {name}", proc.returncode != 0 and expected_issue in issues,
              (proc.returncode, payload))
    # A group-scoped aggregate in a document with no groups is refused by layout check.
    b = Layout(init)
    b.add("aggregate", b.sections["report-footer"]["id"], 6, 2, 100, 16,
          aggregate={"function": "sum", "field": keys["amount"], "scope": "group", "group": 1})
    path = work / "group_without_groups.layout.json"
    path.write_text(json.dumps(b.layout, indent=2) + "\n", encoding="utf-8")
    proc, payload = run_json(mad, ["layout", "check", path.name, "--against", "text_probe.mad",
                                   "--json"], work, env, expect_exit=None)
    check("layout check refuses a group aggregate without unambiguous group context",
          proc.returncode != 0 and "unknown-group" in [d.get("code") for d in (payload.get("diagnostics") or [])],
          (proc.returncode, payload))
    # Stored documents with unsupported aggregate function/scope must not emit as SUM/report.
    source = work / "staff_render.mad"
    for name, column, value in (("stored_unknown_function", "functionType", 99),
                                ("stored_unknown_scope", "groupType", 99)):
        mutated = work / f"{name}.mad"
        mutate_stored_aggregate(source, mutated, column, value)
        proc, payload = run_json(mad, ["layout", "emit", mutated.name, "--out",
                                       f"{name}.layout.json", "--json"], work, env, expect_exit=None)
        check(f"layout emit refuses {name} instead of substituting SUM/report",
              proc.returncode != 0 and not (work / f"{name}.layout.json").exists() and
              payload.get("error", {}).get("code") == "E_LAYOUT", (proc.returncode, payload))


def build_decimal_contract(mad: Path, work: Path, env: dict) -> None:
    sql = ("SELECT d.id AS id, d.amount AS amount\nFROM decimal_contract AS d\nORDER BY d.id ASC;\n")
    base = save_doc(mad, work, env, "decimal_contract_base", sql)
    init = init_layout(mad, work, env, base)
    keys = {name: field_key(init, name) for name in ["id", "amount"]}
    b = Layout(init)
    for sec in b.layout["sections"]:
        if sec["type"] in ("report-header", "report-footer"):
            sec["height"] = 60
    for sec_type, prefix in (("report-header", "RH"), ("report-footer", "RF")):
        sec = b.sections[sec_type]["id"]
        x = 6.0
        for label, fn in (("SUM", "sum"), ("MEAN", "mean"), ("MIN", "min"),
                          ("MAX", "max"), ("COUNT", "count")):
            b.add("static-label", sec, x, 4, 50, 16, text=prefix + label)
            b.agg(sec, x + 50, 4, 120, 16, fn, keys["amount"], "report")
            x += 176
    doc = b.apply(mad, work, env, base, "decimal_contract")
    proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
    check("decimal contract refresh", proc.returncode == 0 and payload.get("ok") is True,
          proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, doc.name, "json-report", "decimal_contract.json-report.json")
    check("decimal contract json-report export", rc == 0)
    records = report_records(json.loads((work / "decimal_contract.json-report.json").read_text()))
    rows = ["1.0000", "2.5000", "0.0010", "-0.0000", "7.8901", "-11.3911"]
    values = [dec(value) for value in rows]
    expected = {
        "SUM": fmt4(sum(values, decimal.Decimal(0))),
        "MEAN": mean_display(values),
        "MIN": fmt4(min(values)),
        "MAX": fmt4(max(values)),
        "COUNT": str(len(values)) + ".0000",
    }
    bad = []
    for rec in records:
        if rec["type"] in ("ReportHeader", "ReportFooter"):
            prefix = "RH" if rec["type"] == "ReportHeader" else "RF"
            pairs = section_pairs(rec)
            for label, want in expected.items():
                if pairs.get(prefix + label) != want:
                    bad.append((rec["type"], label, pairs.get(prefix + label), want))
    check("decimal contract rendered report header/footer match the independent Decimal oracle",
          not bad, (bad[:8], expected))

    # Refusal cases: individually valid rows, but the accumulation crosses the exact contract.
    for table, name in (("decimal_overflow", "decimal_intermediate_overflow"),
                        ("decimal_overflow_fraction", "decimal_significant_overflow")):
        sql = f"SELECT d.id AS id, d.amount AS amount\nFROM {table} AS d\nORDER BY d.id ASC;\n"
        base = save_doc(mad, work, env, name + "_base", sql)
        init = init_layout(mad, work, env, base)
        keys = {name: field_key(init, name) for name in ["id", "amount"]}
        b = Layout(init)
        rh = b.sections["report-header"]["id"]
        b.add("static-label", rh, 6, 2, 50, 16, text="BAD")
        b.agg(rh, 58, 2, 160, 16, "sum", keys["amount"], "report")
        doc = b.apply(mad, work, env, base, name)
        proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
        check(f"{name} refresh succeeds for individually representable inputs",
              proc.returncode == 0, proc.stdout + proc.stderr)
        out_name = f"{name}.json-report.json"
        rc, failed = export(mad, work, env, doc.name, "json-report", out_name, expect=None)
        check(f"{name} rendered export refuses instead of silently rounding/cancelling",
              rc != 0 and not (work / out_name).exists(), (rc, failed))


def build_decimal_average_limit(mad: Path, work: Path, env: dict) -> None:
    """BUG-062: provider-free report rendering and refusal at the 38-digit AVG limit."""
    names = {}
    for table, name in (("decimal_avg_limit", "decimal_avg_limit"),
                        ("decimal_avg_neighbor", "decimal_avg_neighbor")):
        sql = f"SELECT d.id AS id, d.amount AS amount\nFROM {table} AS d\nORDER BY d.id ASC;\n"
        base = save_doc(mad, work, env, name + "_base", sql)
        init = init_layout(mad, work, env, base)
        keys = {field: field_key(init, field) for field in ("id", "amount")}
        b = Layout(init)
        for sec in b.layout["sections"]:
            if sec["type"] == "report-header":
                sec["height"] = 30
        rh = b.sections["report-header"]["id"]
        b.add("static-label", rh, 6, 2, 50, 16, text="MEAN")
        b.agg(rh, 58, 2, 240, 16, "mean", keys["amount"], "report")
        doc = b.apply(mad, work, env, base, name)
        proc, payload = run_json(mad, ["refresh", doc.name, "--json"], work, env)
        check(f"{name} refresh succeeds with individually representable rows",
              proc.returncode == 0 and payload.get("ok") is True, proc.stdout + proc.stderr)
        names[name] = doc.name

    # The representable near-limit neighbor renders the exact rounded average
    # from the local cache (no provider access).
    rc, failed = export(mad, work, env, names["decimal_avg_neighbor"], "json-report",
                        "decimal_avg_neighbor.json-report.json", expect=None)
    neighbor_report = work / "decimal_avg_neighbor.json-report.json"
    records = report_records(json.loads(neighbor_report.read_text(encoding="utf-8"))) \
        if rc == 0 and neighbor_report.exists() else []
    values = [dec("9999999999999999999999999999999999.9998"), dec("0.0000")]
    with decimal.localcontext() as context:
        context.prec = 100
        exact_average = (sum(values, decimal.Decimal(0)) / decimal.Decimal(len(values))).quantize(
            decimal.Decimal("0.000001"), rounding=decimal.ROUND_HALF_UP)
        expected = format(exact_average.quantize(decimal.Decimal("0.0001"),
                                                 rounding=decimal.ROUND_HALF_UP), "f")
    rendered = [section_pairs(rec).get("MEAN") for rec in records if rec["type"] == "ReportHeader"]
    check("representable near-limit AVG renders the exact oracle value from cache",
          rc == 0 and bool(rendered) and all(value == expected for value in rendered),
          (rc, failed, rendered, expected))

    # The unrepresentable exact half must refuse through the renderer and leave
    # a pre-existing export destination untouched.
    sentinel = work / "decimal_avg_limit.json-report.json"
    sentinel_bytes = b"sentinel-export-destination\n"
    sentinel.write_bytes(sentinel_bytes)
    rc, failed = export(mad, work, env, names["decimal_avg_limit"], "json-report",
                        sentinel.name, expect=None)
    check("unrepresentable near-limit AVG rendered export refuses",
          rc != 0, (rc, failed))
    check("failed near-limit AVG export preserves the prior destination",
          sentinel.exists() and sentinel.read_bytes() == sentinel_bytes,
          sentinel.read_bytes()[:120] if sentinel.exists() else "missing")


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
    max_element = max([e["id"] for e in layout["elements"]] or [0])
    next_element = max_element + 1
    sections = {s["type"]: s["id"] for s in layout["sections"]}
    field_by_name = {f["name"]: f["key"] for f in layout["fields"]}
    total_key = field_by_name.get("Total")

    def add(kind: str, sec: str, x: float, y: float, w: float, h: float, **extra) -> None:
        nonlocal next_element
        el = {"id": next_element, "kind": kind, "section": sections[sec],
              "frame": {"x": x, "y": y, "width": w, "height": h},
              "style": {"size": 9}}
        el.update(extra)
        layout["elements"].append(el)
        next_element += 1

    for sec in layout["sections"]:
        if sec["type"] in ("group-footer", "page-footer", "report-footer"):
            sec["height"] = max(sec["height"], 30)
    # Group footer: repeated SUM in header/footer covers the same complete group.
    add("static-label", "group-header", 8, 3, 50, 14, text="GHSUM")
    add("aggregate", "group-header", 60, 3, 110, 14,
        aggregate={"function": "sum", "field": total_key, "scope": "group", "group": 1})
    specs = [("GFSUM", "sum", 8), ("GFCOUNT", "count", 180), ("GFMEAN", "mean", 280),
             ("GFMIN", "min", 390), ("GFMAX", "max", 500)]
    for label, fn, x in specs:
        add("static-label", "group-footer", x, 3, 56, 14, text=label)
        add("aggregate", "group-footer", x + 58, 3, 100, 14,
            aggregate={"function": fn, "field": total_key, "scope": "group", "group": 1})
    add("static-label", "group-footer", 8, 18, 52, 12, text="GFFIRST")
    add("aggregate", "group-footer", 62, 18, 100, 12,
        aggregate={"function": "first", "field": total_key, "scope": "group", "group": 1})
    add("static-label", "group-footer", 180, 18, 52, 12, text="GFLAST")
    add("aggregate", "group-footer", 234, 18, 100, 12,
        aggregate={"function": "last", "field": total_key, "scope": "group", "group": 1})
    for label, fn, x in (("PFSUM", "sum", 8), ("PFCOUNT", "count", 180)):
        add("static-label", "page-footer", x, 3, 56, 14, text=label)
        add("aggregate", "page-footer", x + 58, 3, 100, 14,
            aggregate={"function": fn, "field": total_key, "scope": "page"})
    for label, fn, x in (("RFSUM", "sum", 8), ("RFCOUNT", "count", 180),
                         ("RFFIRST", "first", 280), ("RFLAST", "last", 400)):
        add("static-label", "report-footer", x, 3, 56, 14, text=label)
        add("aggregate", "report-footer", x + 58, 3, 100, 14,
            aggregate={"function": fn, "field": total_key, "scope": "report"})
    model = work / "classic_agg.layout.json"
    model.write_text(json.dumps(layout, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    proc, payload = run_json(mad, ["layout", "check", model.name, "--against", classic.name, "--json"],
                             work, env)
    check("classic aggregate layout check", proc.returncode == 0 and payload.get("valid") is True,
          proc.stdout + proc.stderr)
    out = work / "classic_agg.mad"
    proc, _ = run_json(mad, ["layout", "apply", model.name, "--against", classic.name,
                             "--out", out.name, "--json"], work, env)
    check("classic aggregate layout apply", proc.returncode == 0, proc.stdout + proc.stderr)
    proc, refresh = run_json(mad, ["refresh", out.name, "--json"], work, env)
    check("classic refresh", proc.returncode == 0 and refresh.get("available", {}).get("rowCount") == 412,
          proc.stdout + proc.stderr)
    rc, _ = export(mad, work, env, out.name, "json-report", "classic_agg.json-report.json")
    check("classic aggregate json-report export", rc == 0)
    payload = json.loads((work / "classic_agg.json-report.json").read_text(encoding="utf-8"))
    records = report_records(payload)
    # Independent expectations from the source SQLite database.
    conn = sqlite3.connect(work / "chinook.sqlite3")
    group_rows = conn.execute(
        "SELECT CustomerId, COUNT(*), SUM(Total), MIN(Total), MAX(Total), CAST(Total AS TEXT) "
        "FROM Invoice GROUP BY CustomerId ORDER BY CustomerId").fetchall()
    overall = conn.execute("SELECT COUNT(*), SUM(Total), MIN(Total), MAX(Total) FROM Invoice").fetchone()
    conn.close()
    bodies = [r for r in records if r["type"] == "Body"]
    check("classic report renders 412 detail rows", len(bodies) == 412, len(bodies))
    # Collect groups and their visible body totals.
    current_key = None
    group_body_totals: dict[str, list[decimal.Decimal]] = {}
    group_footer_pairs: dict[str, dict] = {}
    for rec in records:
        if rec["type"] == "GroupHeader":
            current_key = next((l["text"] for l in rec["lines"] if l["kind"] == "LabelDynamic"), None)
            group_body_totals.setdefault(current_key, [])
        elif rec["type"] == "Body":
            vals = body_values(rec)
            if len(vals) >= 3 and current_key is not None:
                group_body_totals[current_key].append(dec(vals[2]))
        elif rec["type"] == "GroupFooter":
            group_footer_pairs[current_key] = section_pairs(rec)
        elif rec["type"] == "ReportFooter":
            report_footer = section_pairs(rec)
    def fmt_classic(value: decimal.Decimal) -> str:
        # Classic Invoice.Total is approximate Number formatting with two decimals.
        return format(value.quantize(decimal.Decimal("0.01"), rounding=decimal.ROUND_HALF_UP), "f")
    expected_by_customer = {}
    for row in group_rows:
        cid, count, total, minv, maxv, first_raw = row
        expected_by_customer[str(cid)] = {
            "count": str(count), "sum": fmt_classic(dec(str(total))),
            "min": fmt_classic(dec(str(minv))), "max": fmt_classic(dec(str(maxv))),
        }
    footer_bad = []
    for cid, pairs in group_footer_pairs.items():
        exp = expected_by_customer.get(cid)
        if exp is None:
            footer_bad.append((cid, "missing expected group"))
            continue
        values = group_body_totals.get(cid, [])
        if pairs.get("GFSUM") != exp["sum"] or pairs.get("GFCOUNT") != fmt_classic(dec(exp["count"])):
            footer_bad.append((cid, "sum/count", pairs.get("GFSUM"), pairs.get("GFCOUNT"), exp))
        if pairs.get("GFMIN") != exp["min"] or pairs.get("GFMAX") != exp["max"]:
            footer_bad.append((cid, "min/max", pairs.get("GFMIN"), pairs.get("GFMAX"), exp))
        if pairs.get("GFFIRST") != fmt_classic(values[0]) or pairs.get("GFLAST") != fmt_classic(values[-1]):
            footer_bad.append((cid, "first/last", pairs.get("GFFIRST"), pairs.get("GFLAST"),
                               str(values[0]), str(values[-1])))
        # Header SUM must match the footer group SUM.
        # Header pairs collected separately by matching key order.
    check("classic group footers match independent SQLite group values and traversal",
          len(group_footer_pairs) == 59 and not footer_bad, footer_bad[:8])
    # Group header SUM equals footer SUM for every group.
    header_current = None
    header_bad = []
    for rec in records:
        if rec["type"] == "GroupHeader":
            header_current = next((l["text"] for l in rec["lines"] if l["kind"] == "LabelDynamic"), None)
            hp = section_pairs(rec)
            fp = group_footer_pairs.get(header_current, {})
            if hp.get("GHSUM") != fp.get("GFSUM"):
                header_bad.append((header_current, hp.get("GHSUM"), fp.get("GFSUM")))
    check("classic group header and footer report the same complete group total", not header_bad, header_bad)
    overall_count, overall_sum, overall_min, overall_max = overall
    check("classic report footer values match the independent whole-table totals",
          report_footer.get("RFSUM") == fmt_classic(dec(str(overall_sum))) and
          report_footer.get("RFCOUNT") == fmt_classic(dec(str(overall_count))) and
          report_footer.get("RFFIRST") == fmt_classic(dec(str(bodies[0]["lines"][2]["text"]))) and
          report_footer.get("RFLAST") == fmt_classic(dec(str(bodies[-1]["lines"][2]["text"]))),
          (report_footer, overall))
    # Page footer SUM/COUNT match the visible body rows on that page.
    page_rows: dict[int, list[decimal.Decimal]] = {}
    page_footer: dict[int, dict] = {}
    for rec in records:
        if rec["type"] == "Body":
            vals = body_values(rec)
            if len(vals) >= 3:
                page_rows.setdefault(rec["page"], []).append(dec(vals[2]))
        elif rec["type"] == "PageFooter":
            page_footer[rec["page"]] = section_pairs(rec)
    page_bad = []
    for page, pairs in page_footer.items():
        vals = page_rows.get(page, [])
        expected_sum = fmt_classic(sum(vals, decimal.Decimal(0)))
        expected_count = fmt_classic(dec(len(vals)))
        if pairs.get("PFSUM") != expected_sum or pairs.get("PFCOUNT") != expected_count:
            page_bad.append((page, pairs.get("PFSUM"), expected_sum, pairs.get("PFCOUNT"), expected_count))
    check("classic page footers match the visible detail rows on each page",
          bool(page_footer) and not page_bad, page_bad[:8])
    rc, _ = export(mad, work, env, out.name, "html", "classic_agg.html")
    html = (work / "classic_agg.html").read_text(encoding="utf-8") if rc == 0 else ""
    check("classic rendered HTML export succeeds and shows exact group/report totals",
          rc == 0 and "39.62" in html and "2328.60" in html, html[:300])


def parse_diag(stderr: str, tag: str) -> dict[str, int]:
    result: dict[str, int] = {}
    for line in stderr.splitlines():
        if line.startswith("MAD_AGG_DIAG ") and f"tag={tag}" in line:
            for token in line.split():
                if "=" in token:
                    key, value = token.split("=", 1)
                    if value.isdigit():
                        result[key] = int(value)
    return result


def verify_diag_counts(mad: Path, work: Path, env: dict, doc_name: str) -> None:
    """Optional diagnostic-build assertions; ordinary builds omit all counters."""
    local_env = dict(env)
    proc, payload = run_json(mad, ["export", doc_name, "--cached", "--format", "json-report",
                                   "--out", "diag_staff.json-report.json", "--json"], work, local_env)
    diag = parse_diag(proc.stderr + proc.stdout, "cli")
    if not diag:
        check("diagnostic counters present in --diag-mad output", False,
              (proc.stderr[-400:], proc.stdout[-200:]))
        return
    expected_lookups = 393
    expected_misses = 102
    check("one evaluation per distinct logical aggregate placement result",
          diag.get("aggregate_format_calls") == expected_lookups and
          diag.get("cache_lookups") == expected_lookups and
          diag.get("cache_misses") == expected_misses and
          diag.get("cache_hits") == expected_lookups - expected_misses and
          diag.get("cache_inserts") == expected_misses and
          diag.get("cache_evictions", 0) == 0,
          diag)
    sql_evals = sum(v for k, v in diag.items() if k.startswith("evaluation_"))
    inmem_evals = sum(v for k, v in diag.items() if k.startswith("inmemory_") and k.endswith("_evaluations"))
    check("SQL plus in-memory evaluations equal the distinct result count",
          sql_evals + inmem_evals == expected_misses, (sql_evals, inmem_evals, diag))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or str(REPO_ROOT / "Mac/build/mad-cli/mad"))
    parser.add_argument("--diag-mad", default=None)
    parser.add_argument("--work", default=None)
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    if not mad.is_file():
        print(f"missing mad CLI: {mad}", file=sys.stderr)
        return 2
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-agg-"))
    work.mkdir(parents=True, exist_ok=True)
    env = make_env(work / "home", work / "tmp")
    db = work / "fixture.sqlite3"
    staff = make_fixture(db)
    (work / "bindings.json").write_text(
        json.dumps({"src": {"driver": "sqlite3", "file": str(db)}}), encoding="utf-8")
    proc, payload = run_json(mad, ["sources", "capture", "--bindings", "bindings.json",
                                   "--source", "src", "--out", "schema.json", "--json"], work, env)
    check("capture synthetic schema", proc.returncode == 0 and (work / "schema.json").exists(),
          proc.stdout + proc.stderr)
    staff_doc, _ = build_staff(mad, work, env, staff)
    verify_staff(mad, work, env, staff_doc, staff)
    edge_doc = build_edge(mad, work, env)
    verify_edge(mad, work, env, edge_doc)
    paged_doc = build_paged(mad, work, env)
    verify_paged(mad, work, env, paged_doc)
    empty_doc = build_empty(mad, work, env)
    verify_empty(mad, work, env, empty_doc)
    text_doc = build_text_probe(mad, work, env)
    verify_refusals(mad, work, env, text_doc)
    build_decimal_contract(mad, work, env)
    build_decimal_average_limit(mad, work, env)
    verify_classic(mad, work, env)
    if args.diag_mad:
        verify_diag_counts(Path(args.diag_mad).resolve(), work, env, staff_doc.name)
    print(f"\nMADAGG {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
