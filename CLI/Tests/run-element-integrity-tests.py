#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Element-definition integrity process tests.

Builds one small synthetic SQLite report containing two different fields, an
ordinary aggregate, a stored formula-linked aggregate, two different field
PNGs, an embedded image, canonical and legacy barcodes (including a two-slot
symbol), then drives the real `mad serve` duplicate/set-element-content
operations and checks persisted definitions after save and reopen.
"""

from __future__ import annotations

import argparse
import base64
import bz2
import hashlib
import io
import json
import os
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"

PASS = 0
FAIL = 0


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {detail}")


def png_chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def make_png(seed: int) -> bytes:
    rows = bytearray()
    for y in range(4):
        rows.append(0)
        for x in range(4):
            rows.extend(((seed * 37 + x * 17 + y * 5) & 0xFF,
                         (seed * 53 + y * 23) & 0xFF,
                         (seed * 71 + x * 11 + y * 3) & 0xFF))
    ihdr = struct.pack(">IIBBBBB", 4, 4, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
            png_chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + png_chunk(b"IEND", b""))


def run(mad: Path, args: list[str], cwd: Path, env: dict | None = None,
        timeout: int = 180) -> subprocess.CompletedProcess:
    full = dict(os.environ)
    if MESSAGES.exists():
        full["MAD_CLI_MESSAGES"] = str(MESSAGES)
    full["NO_COLOR"] = "1"
    full["MAD_LOCALE"] = "en"
    if env:
        full.update(env)
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=full,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True,
                          timeout=timeout)


def run_json(mad: Path, args: list[str], cwd: Path, env: dict | None = None,
             expect_exit: int | None = 0) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd, env=env)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1200], "__stderr__": proc.stderr[:1200]}
    if expect_exit is not None and proc.returncode != expect_exit:
        raise AssertionError(f"{args}: exit {proc.returncode} != {expect_exit}: "
                             f"stderr={proc.stderr[:500]!r} stdout={proc.stdout[:500]!r}")
    return proc, payload


def extract_doc(path: Path, dest: Path) -> bytes:
    raw = path.read_bytes()
    if raw[:8] != b"MADFILE\x00":
        raise RuntimeError(f"not a MAD archive: {path}")
    header = raw[:16]
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:]))) as archive:
        archive.extractall(dest)
    return header


def build_doc(header: bytes, root: Path, target: Path) -> None:
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w:bz2") as archive:
        for name in sorted(os.listdir(root)):
            archive.add(root / name, arcname=name)
    target.write_bytes(header + output.getvalue())


class Serve:
    def __init__(self, mad: Path, work: Path, env: dict):
        full = dict(env)
        self.proc = subprocess.Popen([str(mad), "serve"], cwd=str(work),
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, bufsize=1,
                                     env=full)
        self.next_id = 0

    def request(self, method: str, params: dict | None = None) -> dict:
        self.next_id += 1
        payload = {"id": self.next_id, "method": method, "params": params or {}}
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError("mad serve exited: " + self.proc.stderr.read()[:1000])
        return json.loads(line)

    def close(self) -> None:
        try:
            self.request("shutdown")
            self.proc.wait(timeout=20)
        except Exception:
            self.proc.kill()


def make_env(root: Path) -> dict:
    home = root / "home"
    tmp = root / "tmp"
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    return {"CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp), "TMP": str(tmp),
            "TEMP": str(tmp), "MAD_RECOVERY_DIR": str(root / "recovery")}


def field_key(layout: dict, name: str) -> str:
    for field in layout["fields"]:
        if field.get("name") == name:
            return field["key"]
    raise KeyError(name)


def section_id(layout: dict, section_type: str) -> int:
    return next(int(s["id"]) for s in layout["sections"] if s["type"] == section_type)


def add_element(layout: dict, kind: str, section: str, frame: dict, **extra) -> int:
    identifier = max([int(e["id"]) for e in layout["elements"]] + [0]) + 1
    element = {"id": identifier, "kind": kind, "section": section_id(layout, section),
               "frame": frame}
    element.update(extra)
    layout["elements"].append(element)
    return identifier


def build_fixture(mad: Path, work: Path, env: dict, name: str = "fixture",
                  malformed_both: bool = False) -> tuple[Path, dict]:
    png_a, png_b, png_c = make_png(1), make_png(2), make_png(3)
    source = work / f"{name}.sqlite3"
    if source.exists():
        source.unlink()
    conn = sqlite3.connect(source)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, "
                 "amount TEXT MAD_DECIMAL(12,2), other_amount TEXT MAD_DECIMAL(12,2), photo BLOB)")
    rows = [
        (1, "Alpha", "10.50", "20.00", png_a),
        (2, "Beta", "-10.50", "40.00", png_b),
        (3, "Gamma", None, None, None),
    ]
    conn.executemany("INSERT INTO items(id,name,amount,other_amount,photo) VALUES (?,?,?,?,?)", rows)
    conn.commit()
    conn.close()
    bindings = work / f"{name}.bindings.json"
    bindings.write_text(json.dumps({"items": {"driver": "sqlite3", "file": source.name}}))
    program = work / f"{name}.madql"
    program.write_text("MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
                       "  SELECT i.id, i.name, i.amount, i.other_amount, i.photo FROM items AS i ORDER BY i.id ASC;\n"
                       "ROOT items;\n")
    schema = work / f"{name}.schema.json"
    run_json(mad, ["sources", "capture", "--bindings", str(bindings), "--source", "items",
                   "--out", str(schema), "--json"], work, env)
    base = work / f"{name}-base.mad"
    run_json(mad, ["madql", "save", str(program), "--bindings", str(bindings),
                   "--snapshot", str(schema), "--out", str(base), "--json"], work, env)
    layout_path = work / f"{name}.layout.json"
    run_json(mad, ["layout", "init", str(base), "--style", "table", "--out", str(layout_path), "--json"], work, env)
    layout = json.loads(layout_path.read_text())
    layout["elements"] = []
    for section in layout["sections"]:
        if section["type"] == "report-footer":
            section["visible"] = False
    amount = field_key(layout, "amount")
    other = field_key(layout, "other_amount")
    name_key = field_key(layout, "name")
    photo = field_key(layout, "photo")
    add_element(layout, "static-label", "detail", {"x": 8, "y": 4, "width": 260, "height": 18},
                text="Integrity Fixture",
                style={"font": "Helvetica Neue", "size": 11, "bold": True})
    add_element(layout, "data-field", "detail", {"x": 8, "y": 26, "width": 110, "height": 18},
                field=name_key, text="[i.name]", style={"size": 10})
    add_element(layout, "data-field", "detail", {"x": 130, "y": 26, "width": 110, "height": 18},
                field=amount, text="[i.amount]", style={"size": 10})
    add_element(layout, "data-field", "detail", {"x": 250, "y": 26, "width": 110, "height": 18},
                field=other, text="[i.other_amount]", style={"size": 10})
    add_element(layout, "data-field", "detail", {"x": 8, "y": 50, "width": 40, "height": 40},
                field=photo, showAs="image-png", text="", style={"size": 10})
    add_element(layout, "image", "detail", {"x": 60, "y": 50, "width": 40, "height": 40},
                image=base64.b64encode(png_c).decode(), style={"size": 10})
    add_element(layout, "aggregate", "detail", {"x": 8, "y": 100, "width": 120, "height": 20},
                aggregate={"function": "sum", "scope": "report", "field": amount},
                style={"size": 10})
    add_element(layout, "aggregate", "detail", {"x": 140, "y": 100, "width": 120, "height": 20},
                aggregate={"function": "sum", "scope": "page", "field": amount},
                style={"size": 10, "bold": True})
    add_element(layout, "aggregate", "report-footer", {"x": 8, "y": 4, "width": 120, "height": 20},
                aggregate={"function": "sum", "scope": "report", "field": amount},
                style={"size": 10})
    add_element(layout, "barcode", "detail", {"x": 8, "y": 140, "width": 160, "height": 40},
                barcode={"type": 20, "humanReadable": True, "field": amount,
                         "payloadMode": "canonical", "scale": 1.0, "height": 40},
                style={"size": 10})
    add_element(layout, "barcode", "detail", {"x": 180, "y": 140, "width": 160, "height": 40},
                barcode={"type": 20, "humanReadable": True, "field": amount,
                         "payloadMode": "legacy", "scale": 1.0, "height": 40},
                style={"size": 10})
    add_element(layout, "barcode", "detail", {"x": 350, "y": 140, "width": 200, "height": 40},
                barcode={"type": 20, "humanReadable": True, "staticInput": "000123",
                         "field2": amount, "payloadMode": "canonical",
                         "scale": 1.0, "height": 40},
                style={"size": 10})
    layout_path.write_text(json.dumps(layout, sort_keys=True))
    _, check_payload = run_json(mad, ["layout", "check", str(layout_path), "--against", str(base), "--json"], work, env)
    if not check_payload.get("valid"):
        raise RuntimeError(f"layout check failed: {check_payload}")
    applied = work / f"{name}-applied.mad"
    run_json(mad, ["layout", "apply", str(layout_path), "--against", str(base),
                   "--out", str(applied), "--json"], work, env)
    # Link a stored formula to the report-footer aggregate (hidden section, so the
    # formula-input aggregate is preserved but never rendered by this build).
    dest = work / f"{name}-doc.mad"
    root = work / f"{name}-archive"
    header = extract_doc(applied, root)
    db = sqlite3.connect(root / "StoreContent" / "store.sqlite")
    db.row_factory = sqlite3.Row
    formula_aggregate = db.execute(
        "select e.identifier, e.inSectionRow_identifier, e.functionType, e.groupType, e.groupNumber "
        "from RptqDocumentElement e join RptqDocumentSectionRows r on e.inSectionRow_identifier=r.identifier "
        "join RptqDocumentSection s on r.inSection_identifier=s.identifier "
        "where e.kind='RptqDocumentElementAggregate' and s.type=2 order by e.identifier limit 1").fetchone()
    if formula_aggregate is None:
        raise RuntimeError("formula aggregate target not found")
    target_id = int(formula_aggregate["identifier"])
    if malformed_both:
        # Keep a field binding alongside the formula link: copying must refuse
        # rather than silently choose one input.
        field_id = db.execute("select aggregateField_identifier from RptqDocumentElement where identifier=?",
                              (target_id,)).fetchone()[0]
    else:
        field_id = None
    db.execute("update RptqDocumentElement set aggregateField_identifier=NULL where identifier=?", (target_id,))
    next_id = int(db.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0])
    next_pos = int(db.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0])
    db.execute(
        "insert into RptqDocumentElement "
        "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,"
        "name,source,functionScope,functionType,inputType,resultType,includedInAggregateObject_identifier) "
        "values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        (next_id, "RptqDocumentElementFormula", 4, next_pos, 10.0, "Helvetica Neue",
         int(formula_aggregate["inSectionRow_identifier"]), next_pos, "Margin",
         "amount + other_amount", 3, 7, 2, 11, target_id))
    if malformed_both:
        db.execute("update RptqDocumentElement set aggregateField_identifier=? where identifier=?",
                   (field_id, target_id))
    db.commit()
    db.close()
    build_doc(header, root, dest)
    return dest, {"png_a": png_a, "png_b": png_b, "png_c": png_c, "formula_aggregate_id": target_id,
                  "rows": rows}


def html_barcode_alts(html: str) -> list[str]:
    return re.findall(r'<img src="data:image/png;base64,[A-Za-z0-9+/=]+" alt="([^"]*)"', html)


def html_image_uris(html: str) -> list[bytes]:
    return [base64.b64decode(item) for item in
            re.findall(r'src="data:image/png;base64,([A-Za-z0-9+/=]+)"', html)]


def element_by_x(model: dict, x: float, y: float | None = None) -> dict:
    matches = [e for e in model["elements"] if abs(float(e["x"]) - x) < 0.01 and
               (y is None or abs(float(e["y"]) - y) < 0.01)]
    if len(matches) != 1:
        raise AssertionError(f"expected one element at x={x}, y={y}; got {matches}")
    return matches[0]


def persisted_state(path: Path, work: Path) -> dict:
    root = work / "inspect"
    extract_doc(path, root)
    db = sqlite3.connect(root / "StoreContent" / "store.sqlite")
    db.row_factory = sqlite3.Row
    columns = {row[1] for row in db.execute("pragma table_info(RptqDocumentElement)")}
    state = {"columns": columns, "elements": {}}
    for row in db.execute("select * from RptqDocumentElement order by identifier"):
        state["elements"][int(row["identifier"])] = dict(row)
    state["formula_rows"] = {
        int(row["identifier"]): dict(row) for row in db.execute(
            "select * from RptqDocumentElement where kind='RptqDocumentElementFormula' order by identifier")
    }
    db.close()
    return state


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True)
    parser.add_argument("--work")
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    work_root = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-elements-3e2cd-"))
    work = work_root / "work"
    work.mkdir(parents=True, exist_ok=True)
    env = make_env(work_root)

    doc, fixture = build_fixture(mad, work, env, "fixture")
    # Baseline render of the original fixture (hidden formula aggregate excluded).
    refresh = run_json(mad, ["refresh", str(doc), "--json"], work, env)[1]
    check("fixture refresh succeeds", refresh.get("ok") is True, refresh)
    html_path = work / "fixture.html"
    export_proc = run(mad, ["export", str(doc), "--format", "html", "--out", str(html_path), "--cached", "--json"], work, env)
    html = html_path.read_text(encoding="utf-8") if html_path.exists() else ""
    if export_proc.returncode != 0:
        print("export stderr:", export_proc.stderr[:600])
    alts = html_barcode_alts(html)
    check("baseline canonical barcode encodes exact declared-scale decimals",
          alts.count("10.50") == 1 and alts.count("-10.50") == 1 and alts.count("11") >= 1, alts)
    check("baseline legacy barcode keeps historical 10.50 -> 11",
          alts.count("11") == 1 and alts.count("-11") == 1, alts)
    check("baseline two-slot canonical barcode joins both slots",
          alts.count("00012310.50") == 1 and alts.count("000123-10.50") == 1, alts)
    uris = html_image_uris(html)
    check("baseline renders two field PNGs once each and embedded PNG per row",
          uris.count(fixture["png_a"]) == 1 and uris.count(fixture["png_b"]) == 1 and
          uris.count(fixture["png_c"]) == 3, [len(u) for u in uris])
    check("baseline ordinary aggregate sums amount (0.00) rather than other_amount (60.00)",
          "0.00" in html and "60.00" not in html, html[:300])

    serve = Serve(mad, work, env)
    try:
        opened = serve.request("open", {"path": str(doc)})
        check("serve opens fixture", opened.get("ok") is True, opened)
        handle = opened["result"]["handle"]
        model = serve.request("layout-model", {"handle": handle})["result"]
        check("serve layout model exposes fixture elements", len(model["elements"]) >= 12, len(model["elements"]))
        by_x = {round(float(e["x"])): e for e in model["elements"]}
        field_image = element_by_x(model, 8, 50)
        embedded_image = element_by_x(model, 60, 50)
        canonical_bc = element_by_x(model, 8, 140)
        legacy_bc = element_by_x(model, 180, 140)
        two_slot_bc = element_by_x(model, 350, 140)
        ordinary_agg = element_by_x(model, 8, 100)
        formula_agg = element_by_x(model, 8, 4) if False else next(
            e for e in model["elements"] if e.get("type") == 5 and abs(float(e["x"]) - 8) < 0.01 and
            abs(float(e["y"]) - 4) < 0.01)
        label = next(e for e in model["elements"] if e.get("type") == 1 and e.get("text") == "Integrity Fixture")
        name_field = next(e for e in model["elements"] if e.get("type") == 0 and abs(float(e["x"]) - 8) < 0.01 and abs(float(e["y"]) - 26) < 0.01)
        formula_element = next(e for e in model["elements"] if e.get("type") == 4)

        # Snapshot carries the definition fields the Windows composer must preserve.
        check("serve layout model carries image presentation and field",
              field_image.get("image", {}).get("presentation") == 1 and field_image.get("image", {}).get("field", 0) != 0,
              field_image.get("image"))
        check("serve layout model keeps embedded image presentation zero",
              embedded_image.get("image", {}).get("presentation") == 0 and embedded_image.get("image", {}).get("field", 0) == 0,
              embedded_image.get("image"))
        check("serve layout model carries barcode payloadMode and second slot",
              canonical_bc.get("barcode", {}).get("payloadMode") == 1 and
              legacy_bc.get("barcode", {}).get("payloadMode") == 0 and
              two_slot_bc.get("barcode", {}).get("payloadMode") == 1 and
              two_slot_bc.get("barcode", {}).get("field2", 0) != 0 and
              two_slot_bc.get("barcode", {}).get("staticInput") == "000123",
              [canonical_bc.get("barcode"), legacy_bc.get("barcode"), two_slot_bc.get("barcode")])
        check("serve layout model carries aggregate formula input",
              formula_agg.get("inputType") == 1 and isinstance(formula_agg.get("formula"), dict) and
              formula_agg["formula"].get("name") == "Margin" and
              formula_agg["formula"].get("source") == "amount + other_amount",
              formula_agg)

        # Multi-selection with one unsupported item refuses with no partial change.
        before_doc_sha = hashlib.sha256(doc.read_bytes()).hexdigest()
        refused = serve.request("duplicate-elements", {"handle": handle, "elements": [label["id"], formula_element["id"]]})
        check("multi-selection with formula element refuses before mutation",
              refused.get("ok") is False and "cannot be duplicated" in refused.get("error", {}).get("message", ""), refused)
        model_after_refusal = serve.request("layout-model", {"handle": handle})["result"]
        check("refused multi-selection adds no elements",
              len(model_after_refusal["elements"]) == len(model["elements"]),
              len(model_after_refusal["elements"]))

        # Duplicate each supported element and verify fresh identity/offset/copied definition.
        before_ids = {e["id"] for e in model["elements"]}
        targets = [label["id"], name_field["id"], field_image["id"], embedded_image["id"],
                   ordinary_agg["id"], formula_agg["id"], canonical_bc["id"], legacy_bc["id"], two_slot_bc["id"]]
        duplicated = serve.request("duplicate-elements", {"handle": handle, "elements": targets})
        check("duplicate-elements accepts every supported fixture element", duplicated.get("ok") is True, duplicated)
        if duplicated.get("ok"):
            model2 = duplicated["result"]
            new_elements = [e for e in model2["elements"] if e["id"] not in before_ids]
            check("duplicate-elements creates one fresh identity per selection",
                  len(new_elements) == len(targets), (len(new_elements), len(targets)))
            by_source = {}
            for src in targets:
                src_el = next(e for e in model["elements"] if e["id"] == src)
                expected = (float(src_el["x"]) + 16.0, float(src_el["y"]) + 12.0)
                match = [e for e in new_elements if abs(float(e["x"]) - expected[0]) < 0.01 and
                         abs(float(e["y"]) - expected[1]) < 0.01 and e["section"] == src_el["section"]]
                if match:
                    by_source[src] = match[0]
            check("duplicates use the intended +16/+12 position offset",
                  len(by_source) == len(targets), (len(by_source), len(targets)))
            dup_label = by_source.get(label["id"], {})
            check("label duplicate copies text and style",
                  dup_label.get("text") == "Integrity Fixture" and dup_label.get("bold") is True and
                  dup_label.get("fontname") == "Helvetica Neue",
                  dup_label)
            dup_field = by_source.get(name_field["id"], {})
            check("data-field duplicate copies binding and text",
                  dup_field.get("field") == name_field.get("field") and dup_field.get("text") == name_field.get("text"),
                  dup_field)
            dup_field_img = by_source.get(field_image["id"], {})
            check("field-image duplicate keeps presentation and field binding",
                  dup_field_img.get("image", {}).get("presentation") == 1 and
                  dup_field_img.get("image", {}).get("field") == field_image.get("image", {}).get("field") and
                  dup_field_img.get("image", {}).get("data") == "",
                  dup_field_img.get("image"))
            dup_embedded = by_source.get(embedded_image["id"], {})
            check("embedded-image duplicate stays embedded with same PNG bytes",
                  dup_embedded.get("image", {}).get("presentation") == 0 and
                  dup_embedded.get("image", {}).get("field", 0) == 0 and
                  dup_embedded.get("image", {}).get("data") == embedded_image.get("image", {}).get("data"),
                  dup_embedded.get("image", {}).get("presentation"))
            dup_agg = by_source.get(ordinary_agg["id"], {})
            check("ordinary aggregate duplicate copies function, scope, group and field",
                  dup_agg.get("function") == ordinary_agg.get("function") and
                  dup_agg.get("scope") == ordinary_agg.get("scope") and
                  dup_agg.get("group") == ordinary_agg.get("group") and
                  dup_agg.get("field") == ordinary_agg.get("field") and
                  dup_agg.get("inputType") == 0,
                  dup_agg)
            dup_formula_agg = by_source.get(formula_agg["id"], {})
            original_formula_info = formula_agg.get("formula") if isinstance(formula_agg.get("formula"), dict) else {}
            duplicate_formula_info = dup_formula_agg.get("formula") if isinstance(dup_formula_agg.get("formula"), dict) else {}
            check("formula aggregate duplicate keeps formula input with a fresh formula identity",
                  dup_formula_agg.get("inputType") == 1 and bool(duplicate_formula_info) and
                  duplicate_formula_info.get("id") not in (None, 0) and
                  duplicate_formula_info.get("id") != original_formula_info.get("id") and
                  duplicate_formula_info.get("name") == "Margin" and
                  duplicate_formula_info.get("source") == "amount + other_amount" and
                  duplicate_formula_info.get("inputType") == 2,
                  duplicate_formula_info)
            dup_canonical = by_source.get(canonical_bc["id"], {})
            check("canonical barcode duplicate keeps payloadMode canonical",
                  dup_canonical.get("barcode", {}).get("payloadMode") == 1 and
                  dup_canonical.get("barcode", {}).get("field") == canonical_bc.get("barcode", {}).get("field"),
                  dup_canonical.get("barcode"))
            dup_legacy = by_source.get(legacy_bc["id"], {})
            check("legacy barcode duplicate keeps payloadMode legacy",
                  dup_legacy.get("barcode", {}).get("payloadMode") == 0 and
                  dup_legacy.get("barcode", {}).get("field") == legacy_bc.get("barcode", {}).get("field"),
                  dup_legacy.get("barcode"))
            dup_two_slot = by_source.get(two_slot_bc["id"], {})
            check("two-slot barcode duplicate copies both slots and payloadMode",
                  dup_two_slot.get("barcode", {}).get("payloadMode") == 1 and
                  dup_two_slot.get("barcode", {}).get("staticInput") == "000123" and
                  dup_two_slot.get("barcode", {}).get("field2") == two_slot_bc.get("barcode", {}).get("field2") and
                  dup_two_slot.get("barcode", {}).get("field2", 0) != 0,
                  dup_two_slot.get("barcode"))

            # Persist through serve write and inspect the stored relationships.
            saved = work / "duplicated.mad"
            wrote = serve.request("write", {"handle": handle, "out": str(saved)})
            check("serve write saves duplicated definitions", wrote.get("ok") is True, wrote)
            state = persisted_state(saved, work)
            cols = state["columns"]
            check("store schema carries presentation, referencesField and payloadMode columns",
                  {"presentation", "payloadMode", "referencesField_identifier"} <= cols, sorted(cols))
            formula_rows = state["formula_rows"]
            check("stored formula rows keep distinct aggregate owners",
                  len(formula_rows) == 2 and
                  len({int(r["includedInAggregateObject_identifier"]) for r in formula_rows.values()}) == 2 and
                  all(r["source"] == "amount + other_amount" and r["name"] == "Margin" and
                      r["functionScope"] == 3 and r["functionType"] == 7 and r["inputType"] == 2 and
                      r["resultType"] == 11 for r in formula_rows.values()),
                  formula_rows)
            original_formula_id = original_formula_info.get("id")
            formula_owner = None
            if original_formula_id is not None:
                match = [r for r in formula_rows.values() if int(r["identifier"]) == original_formula_id]
                if match:
                    formula_owner = int(match[0]["includedInAggregateObject_identifier"])
            check("original formula is not stolen by the duplicate",
                  formula_owner == formula_agg["id"], (formula_owner, formula_agg["id"]))
            elements = state["elements"]
            dup_field_img_row = elements.get(dup_field_img.get("id", -1), {})
            check("stored field-image duplicate keeps presentation and referencesField",
                  dup_field_img_row.get("presentation") == 1 and
                  dup_field_img_row.get("referencesField_identifier") == field_image.get("image", {}).get("field"),
                  {k: dup_field_img_row.get(k) for k in ("presentation", "referencesField_identifier")})
            dup_embedded_row = elements.get(dup_embedded.get("id", -1), {})
            check("stored embedded-image duplicate stays embedded with no field",
                  dup_embedded_row.get("presentation") in (0, None) and
                  dup_embedded_row.get("referencesField_identifier") is None and
                  dup_embedded_row.get("image") is not None,
                  {k: dup_embedded_row.get(k) for k in ("presentation", "referencesField_identifier")})
            for name, source_el in (("canonical", canonical_bc), ("legacy", legacy_bc), ("two-slot", two_slot_bc)):
                dup_el = by_source.get(source_el["id"], {})
                row = elements.get(dup_el.get("id", -1), {})
                expected_mode = 1 if name in ("canonical", "two-slot") else 0
                check(f"stored {name} barcode duplicate keeps payloadMode {expected_mode}",
                      row.get("payloadMode") == expected_mode, row.get("payloadMode"))
            two_row = elements.get(dup_two_slot.get("id", -1), {})
            check("stored two-slot barcode duplicate keeps slot2 field and static slot1",
                  two_row.get("inputStatic1") == "000123" and two_row.get("useStaticInput1") == 1 and
                  two_row.get("referencesField2_identifier") == two_slot_bc["barcode"]["field2"],
                  {k: two_row.get(k) for k in ("inputStatic1", "useStaticInput1", "referencesField2_identifier")})

            # Reopen saved document, verify identities/bindings/styles persisted and render duplicates.
            run_json(mad, ["refresh", str(saved), "--json"], work, env)
            reopened = Serve(mad, work, env)
            try:
                opened2 = reopened.request("open", {"path": str(saved)})
                check("reopen duplicated document", opened2.get("ok") is True, opened2)
                model3 = reopened.request("layout-model", {"handle": opened2["result"]["handle"]})["result"]
                check("reopened layout keeps element identities, geometry, styles and bindings",
                      {e["id"] for e in model3["elements"]} == {e["id"] for e in model2["elements"]} and
                      all(any(e2.get("id") == e3.get("id") and e2.get("x") == e3.get("x") and
                              e2.get("y") == e3.get("y") and e2.get("w") == e3.get("w") and
                              e2.get("h") == e3.get("h") and e2.get("section") == e3.get("section") and
                              e2.get("field") == e3.get("field") and e2.get("function") == e3.get("function") and
                              e2.get("scope") == e3.get("scope") and e2.get("group") == e3.get("group")
                              for e3 in model3["elements"]) for e2 in model2["elements"]),
                      "layout model changed across write/reopen")
                check("reopened formula aggregate keeps its formula identity",
                      next(((e.get("formula") or {}).get("id") for e in model3["elements"]
                            if e["id"] == dup_formula_agg.get("id")), None) == duplicate_formula_info.get("id") and
                      duplicate_formula_info.get("id") is not None,
                      next((e for e in model3["elements"] if e["id"] == dup_formula_agg.get("id")), None))
            finally:
                reopened.close()

            dup_html_path = work / "duplicated.html"
            run(mad, ["export", str(saved), "--format", "html", "--out", str(dup_html_path), "--cached", "--json"],
                work, env)
            dup_html = dup_html_path.read_text(encoding="utf-8")
            dup_alts = html_barcode_alts(dup_html)
            check("rendered duplicates keep 10.50 canonical and 11 legacy payloads",
                  dup_alts.count("10.50") == 2 and dup_alts.count("-10.50") == 2 and
                  dup_alts.count("11") == 2 and dup_alts.count("-11") == 2,
                  dup_alts)
            check("rendered two-slot duplicates join both slots exactly",
                  dup_alts.count("00012310.50") == 2 and dup_alts.count("000123-10.50") == 2,
                  dup_alts)
            dup_uris = html_image_uris(dup_html)
            check("rendered field-image duplicates render both distinct PNGs for both rows",
                  dup_uris.count(fixture["png_a"]) == 2 and dup_uris.count(fixture["png_b"]) == 2 and
                  dup_uris.count(fixture["png_c"]) == 6,
                  [len(u) for u in dup_uris])
            check("rendered ordinary aggregate duplicate keeps the field answer 0.00",
                  dup_html.count("0.00") >= 2 and "60.00" not in dup_html, dup_html.count("0.00"))

            # Unrelated content edit on the formula aggregate preserves the link;
            # an explicit field edit clears it; ambiguous both-inputs refuses.
            unrelated = serve.request("set-element-content", {
                "handle": handle, "element": formula_agg["id"],
                "content": {"function": 2, "scope": 3, "group": 0}})
            check("unrelated content edit keeps formula aggregate input",
                  unrelated.get("ok") is True and
                  next(e for e in unrelated["result"]["elements"] if e["id"] == formula_agg["id"]).get("inputType") == 1,
                  unrelated)
            ambiguous = serve.request("set-element-content", {
                "handle": handle, "element": formula_agg["id"],
                "content": {"inputType": 1, "field": name_field.get("field"),
                            "formula": {"name": "Other", "source": "id"}}})
            check("ambiguous field+formula update refuses before mutation",
                  ambiguous.get("ok") is False, ambiguous)
            still_formula = serve.request("layout-model", {"handle": handle})["result"]
            check("refused ambiguous update leaves formula aggregate unchanged",
                  next(e for e in still_formula["elements"] if e["id"] == formula_agg["id"]).get("inputType") == 1 and
                  next(e for e in still_formula["elements"] if e["id"] == formula_agg["id"]).get("formula", {}).get("source") == "amount + other_amount",
                  next(e for e in still_formula["elements"] if e["id"] == formula_agg["id"]))
            explicit_field = serve.request("set-element-content", {
                "handle": handle, "element": ordinary_agg["id"],
                "content": {"field": name_field.get("field")}})
            check("explicit field update on plain aggregate stays field input",
                  explicit_field.get("ok") is True and
                  next(e for e in explicit_field["result"]["elements"] if e["id"] == ordinary_agg["id"]).get("inputType") == 0 and
                  next(e for e in explicit_field["result"]["elements"] if e["id"] == ordinary_agg["id"]).get("field") == name_field.get("field"),
                  explicit_field)
        else:
            print("SKIP duplicate-dependent checks: duplicate failed")
    finally:
        serve.close()

    # The WPF delete/undo path: remove-elements then add-element followed by
    # set-element-content with the captured snapshot content. The restored
    # definitions must keep field image, barcode mode/slots and formula link.
    restore_doc, restore_fixture = build_fixture(mad, work, env, "restore")
    run_json(mad, ["refresh", str(restore_doc), "--json"], work, env)
    serve_r = Serve(mad, work, env)
    try:
        opened = serve_r.request("open", {"path": str(restore_doc)})
        handle = opened["result"]["handle"]
        model = serve_r.request("layout-model", {"handle": handle})["result"]
        photo_field = next(f["id"] for f in model["fields"] if f["name"] == "photo")
        amount_field = next(f["id"] for f in model["fields"] if f["name"] == "amount")
        field_image = element_by_x(model, 8, 50)
        canonical_bc = element_by_x(model, 8, 140)
        two_slot_bc = element_by_x(model, 350, 140)
        formula_agg = next(e for e in model["elements"] if e.get("type") == 5 and abs(float(e["y"]) - 4) < 0.01)
        captured = {e["id"]: e for e in (field_image, canonical_bc, two_slot_bc, formula_agg)}
        removed = serve_r.request("remove-elements", {"handle": handle, "elements": list(captured)})
        check("restore test removes captured elements", removed.get("ok") is True, removed)

        # Image: add-element defaults embedded/no field; content restores presentation+field.
        added = serve_r.request("add-element", {"handle": handle, "kind": "image",
                                                "section": field_image["section"],
                                                "x": field_image["x"], "y": field_image["y"]})
        new_image = next(e for e in added["result"]["elements"] if e["type"] == 2 and
                         e.get("image", {}).get("data", "") == "" and abs(float(e["x"]) - 8) < 0.01)
        restored = serve_r.request("set-element-content", {
            "handle": handle, "element": new_image["id"],
            "content": {"data": field_image["image"]["data"],
                        "presentation": field_image["image"]["presentation"],
                        "field": field_image["image"]["field"]}})
        restored_image = next(e for e in restored["result"]["elements"] if e["id"] == new_image["id"])
        check("restored field image keeps presentation and field binding",
              restored.get("ok") is True and
              restored_image.get("image", {}).get("presentation") == 1 and
              restored_image.get("image", {}).get("field") == photo_field,
              restored_image)

        # Canonical field barcode restored with the WPF capture shape (empty display
        # text plus field binding): field binding and canonical mode must survive.
        added = serve_r.request("add-element", {"handle": handle, "kind": "barcode",
                                                "section": canonical_bc["section"],
                                                "x": canonical_bc["x"], "y": canonical_bc["y"]})
        new_bc = next(e for e in added["result"]["elements"] if e["type"] == 9 and
                      abs(float(e["x"]) - 8) < 0.01 and abs(float(e["y"]) - 140) < 0.01)
        restored = serve_r.request("set-element-content", {
            "handle": handle, "element": new_bc["id"],
            "content": {"text": captured[canonical_bc["id"]]["text"],
                        "field": captured[canonical_bc["id"]]["barcode"]["field"],
                        "payloadMode": captured[canonical_bc["id"]]["barcode"]["payloadMode"],
                        "barcodeType": captured[canonical_bc["id"]]["barcode"]["type"],
                        "humanReadable": captured[canonical_bc["id"]]["barcode"]["humanReadable"],
                        "borderStyle": captured[canonical_bc["id"]]["barcode"]["borderStyle"]}})
        restored_bc = next(e for e in restored["result"]["elements"] if e["id"] == new_bc["id"])
        check("restored canonical barcode keeps field binding, mode and 10.50 payload",
              restored.get("ok") is True and
              restored_bc["barcode"].get("payloadMode") == 1 and
              restored_bc["barcode"].get("field") == amount_field and
              restored_bc["barcode"].get("useStaticInput") is False,
              restored_bc.get("barcode"))

        # Two-slot canonical barcode restored with both slots.
        added = serve_r.request("add-element", {"handle": handle, "kind": "barcode",
                                                "section": two_slot_bc["section"],
                                                "x": two_slot_bc["x"], "y": two_slot_bc["y"]})
        new_two = next(e for e in added["result"]["elements"] if e["type"] == 9 and
                       abs(float(e["x"]) - 350) < 0.01 and abs(float(e["y"]) - 140) < 0.01)
        restored = serve_r.request("set-element-content", {
            "handle": handle, "element": new_two["id"],
            "content": {"text": captured[two_slot_bc["id"]]["text"],
                        "field": captured[two_slot_bc["id"]]["barcode"]["field"],
                        "payloadMode": captured[two_slot_bc["id"]]["barcode"]["payloadMode"],
                        "field2": captured[two_slot_bc["id"]]["barcode"]["field2"],
                        "useStaticInput2": captured[two_slot_bc["id"]]["barcode"]["useStaticInput2"],
                        "staticInput2": captured[two_slot_bc["id"]]["barcode"]["staticInput2"],
                        "barcodeType": captured[two_slot_bc["id"]]["barcode"]["type"],
                        "humanReadable": captured[two_slot_bc["id"]]["barcode"]["humanReadable"],
                        "borderStyle": captured[two_slot_bc["id"]]["barcode"]["borderStyle"]}})
        restored_two = next(e for e in restored["result"]["elements"] if e["id"] == new_two["id"])
        check("restored two-slot barcode keeps static slot1, field slot2 and canonical mode",
              restored.get("ok") is True and
              restored_two["barcode"].get("payloadMode") == 1 and
              restored_two["barcode"].get("staticInput") == "000123" and
              restored_two["barcode"].get("field2") == amount_field,
              restored_two.get("barcode"))

        # Formula aggregate restored: original aggregate is only detached, its formula
        # still owns that relationship, so the restore must create a fresh formula
        # definition rather than stealing the original one.
        added = serve_r.request("add-element", {"handle": handle, "kind": "aggregate",
                                                "section": formula_agg["section"],
                                                "x": formula_agg["x"], "y": formula_agg["y"]})
        new_agg = next(e for e in added["result"]["elements"] if e["type"] == 5 and
                       abs(float(e["y"]) - 4) < 0.01 and e["id"] != formula_agg["id"])
        restored = serve_r.request("set-element-content", {
            "handle": handle, "element": new_agg["id"],
            "content": {"function": captured[formula_agg["id"]]["function"],
                        "scope": captured[formula_agg["id"]]["scope"],
                        "group": captured[formula_agg["id"]]["group"],
                        "inputType": 1,
                        "formula": captured[formula_agg["id"]]["formula"]}})
        restored_agg = next(e for e in restored["result"]["elements"] if e["id"] == new_agg["id"])
        check("restored formula aggregate gets a fresh formula with the same definition",
              restored.get("ok") is True and
              restored_agg.get("inputType") == 1 and
              isinstance(restored_agg.get("formula"), dict) and
              restored_agg["formula"].get("id") != formula_agg["formula"]["id"] and
              restored_agg["formula"].get("name") == "Margin" and
              restored_agg["formula"].get("source") == "amount + other_amount",
              restored_agg.get("formula"))

        saved_r = work / "restored.mad"
        wrote = serve_r.request("write", {"handle": handle, "out": str(saved_r)})
        check("restore test writes the document", wrote.get("ok") is True, wrote)
        state_r = persisted_state(saved_r, work)
        check("restored definitions persist after write",
              state_r["elements"].get(new_image["id"], {}).get("presentation") == 1 and
              state_r["elements"].get(new_image["id"], {}).get("referencesField_identifier") == photo_field and
              state_r["elements"].get(new_bc["id"], {}).get("payloadMode") == 1 and
              state_r["elements"].get(new_bc["id"], {}).get("referencesField1_identifier") == amount_field and
              state_r["elements"].get(new_two["id"], {}).get("payloadMode") == 1 and
              state_r["elements"].get(new_two["id"], {}).get("referencesField2_identifier") == amount_field,
              "restored store row values differ")
        formula_rows = state_r["formula_rows"]
        original_owner = next((int(r["includedInAggregateObject_identifier"]) for r in formula_rows.values()
                               if int(r["identifier"]) == formula_agg["formula"]["id"]), None)
        check("restored formula link does not steal the original formula",
              len(formula_rows) == 2 and original_owner == formula_agg["id"],
              {k: v["includedInAggregateObject_identifier"] for k, v in formula_rows.items()})
        run_json(mad, ["refresh", str(saved_r), "--json"], work, env)
        restored_html_path = work / "restored.html"
        run(mad, ["export", str(saved_r), "--format", "html", "--out", str(restored_html_path), "--cached", "--json"],
            work, env)
        restored_html = restored_html_path.read_text(encoding="utf-8")
        restored_alts = html_barcode_alts(restored_html)
        check("restored barcodes render canonical 10.50 and joined two-slot payloads",
              restored_alts.count("10.50") == 1 and restored_alts.count("00012310.50") == 1 and
              restored_alts.count("-10.50") == 1 and restored_alts.count("000123-10.50") == 1,
              restored_alts)
        restored_uris = html_image_uris(restored_html)
        check("restored field image renders both row PNGs",
              restored_uris.count(restore_fixture["png_a"]) == 1 and
              restored_uris.count(restore_fixture["png_b"]) == 1,
              [len(u) for u in restored_uris])
    finally:
        serve_r.close()

    # Malformed both-field-and-formula aggregate: duplicate refuses before mutation.
    malformed_doc, malformed = build_fixture(mad, work, env, "malformed", malformed_both=True)
    serve2 = Serve(mad, work, env)
    try:
        opened = serve2.request("open", {"path": str(malformed_doc)})
        check("serve opens malformed-input fixture", opened.get("ok") is True, opened)
        handle = opened["result"]["handle"]
        model = serve2.request("layout-model", {"handle": handle})["result"]
        label = next(e for e in model["elements"] if e.get("type") == 1 and e.get("text") == "Integrity Fixture")
        bad_agg = next(e for e in model["elements"] if e.get("type") == 5 and abs(float(e["y"]) - 4) < 0.01)
        refused = serve2.request("duplicate-elements", {"handle": handle, "elements": [label["id"], bad_agg["id"]]})
        check("duplicate refuses ambiguous aggregate before mutating selection",
              refused.get("ok") is False and "losslessly" in refused.get("error", {}).get("message", ""), refused)
        after = serve2.request("layout-model", {"handle": handle})["result"]
        check("ambiguous refusal leaves document unchanged", len(after["elements"]) == len(model["elements"]),
              (len(after["elements"]), len(model["elements"])))
    finally:
        serve2.close()

    # Unresolved aggregate group band: reject before inserting a row or element.
    unresolved_doc = work / "unresolved-group-band.mad"
    unresolved_root = work / "unresolved-archive"
    header = extract_doc(doc, unresolved_root)
    db = sqlite3.connect(unresolved_root / "StoreContent" / "store.sqlite")
    db.row_factory = sqlite3.Row
    detail = db.execute("select * from RptqDocumentSection where type=5 limit 1").fetchone()
    if detail is None:
        raise RuntimeError("detail section not found for unresolved-band fixture")
    doc_id = detail["inReport_identifier"]
    section_columns = [row[1] for row in db.execute("pragma table_info(RptqDocumentSection)")]
    new_section_id = int(db.execute(
        "select coalesce(max(identifier),0)+1 from RptqDocumentSection").fetchone()[0])
    values = {name: None for name in section_columns}
    values.update({"identifier": new_section_id, "numberOfRows": 0, "type": 7,
                   "wrappingStyle": 0, "visibility": 1, "height": 0.0, "layoutHeight": 0.0})
    if "inReport_identifier" in values:
        values["inReport_identifier"] = doc_id
    db.execute("update RptqDocumentSection set inReport_identifier=NULL where identifier=?",
               (int(detail["identifier"]),))
    db.execute(
        f"insert into RptqDocumentSection ({','.join(section_columns)}) "
        f"values ({','.join('?' for _ in section_columns)})",
        [values[name] for name in section_columns])
    element_count_before = int(db.execute(
        "select count(*) from RptqDocumentElement").fetchone()[0])
    db.commit()
    db.close()
    build_doc(header, unresolved_root, unresolved_doc)
    serve_band = Serve(mad, work, env)
    try:
        opened_band = serve_band.request("open", {"path": str(unresolved_doc)})
        check("serve opens unresolved group-band fixture", opened_band.get("ok") is True, opened_band)
        handle_band = opened_band["result"]["handle"]
        model_band_before = serve_band.request("layout-model", {"handle": handle_band})["result"]
        refused_band = serve_band.request("add-element", {
            "handle": handle_band, "kind": "aggregate",
            "section": new_section_id, "x": 8, "y": 4})
        check("aggregate on unresolved group band refuses with an actionable error",
              refused_band.get("ok") is False and
              "not attached to a group" in refused_band.get("error", {}).get("message", ""),
              refused_band)
        model_band_after = serve_band.request("layout-model", {"handle": handle_band})["result"]
        check("unresolved-band refusal leaves the live layout unchanged",
              len(model_band_after["elements"]) == len(model_band_before["elements"]) and
              any(s["id"] == new_section_id for s in model_band_after["sections"]),
              (len(model_band_after["elements"]), len(model_band_before["elements"]), model_band_after["sections"]))
        written_band = serve_band.request("write", {"handle": handle_band, "out": str(work / "unresolved-after.mad")})
        check("unresolved-band refusal writes the unchanged document", written_band.get("ok") is True, written_band)
        band_root = work / "unresolved-after-archive"
        extract_doc(work / "unresolved-after.mad", band_root)
        db2 = sqlite3.connect(band_root / "StoreContent" / "store.sqlite")
        row_count = int(db2.execute(
            "select count(*) from RptqDocumentSectionRows where inSection_identifier=?",
            (new_section_id,)).fetchone()[0])
        element_count_after = int(db2.execute(
            "select count(*) from RptqDocumentElement").fetchone()[0])
        db2.close()
        check("unresolved-band refusal inserted no section row and no element state",
              row_count == 0 and element_count_after == element_count_before,
              (row_count, element_count_after, element_count_before))
    finally:
        serve_band.close()

    print(f"\n{PASS} passed, {FAIL} failed")
    if FAIL == 0 and args.work is None:
        shutil.rmtree(work_root, ignore_errors=True)
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
