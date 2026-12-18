#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3E.2B process tests: canonical barcodes, field-backed PNG Data Fields,
layout interchange, capability records, refusal paths, dependency rename/removal
and old-reader refusal.

Every refresh/export/layout call is a separate compiled `mad` process.  The
fixtures are synthetic SQLite sources and generated PNGs; nothing here reads
personal data or credentials.
"""
from __future__ import annotations

import argparse
import base64
import bz2
import hashlib
import io
import json
import os
import plistlib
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

PASS = 0
FAIL = 0
RESULTS: list[dict] = []
REPO_ROOT = Path(__file__).resolve().parents[2]
MESSAGES = REPO_ROOT / "CLI" / "Resources" / "Messages.json"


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


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha256(path: Path) -> str:
    return sha256(path.read_bytes()) if path.exists() else ""


def png_chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def make_png(width: int, height: int, seed: int, pad_to: int = 0) -> bytes:
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows.extend(((seed * 37 + x * 17 + y * 5) & 0xFF,
                         (seed * 53 + y * 23) & 0xFF,
                         (seed * 71 + x * 11 + y * 3) & 0xFF))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr)
    png += png_chunk(b"IDAT", zlib.compress(bytes(rows), 9))
    png += png_chunk(b"IEND", b"")
    if pad_to:
        data_len = pad_to - len(png) - 12
        if data_len < 8:
            raise ValueError(f"pad_to {pad_to} too small for base PNG {len(png)}")
        png = png[:-12] + png_chunk(b"tEXt", b"Comment\x00" + b"p" * (data_len - 8)) + png[-12:]
    return png


def synthetic_huge_png() -> bytes:
    # IHDR 2048x2049 RGB8 with valid chunk CRCs and a tiny IDAT: structural
    # inspection passes, the planned Cairo pixel buffer is 16,785,408 bytes and
    # must be refused before any decode.
    ihdr = struct.pack(">IIBBBBB", 2048, 2049, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) +
            png_chunk(b"IDAT", zlib.compress(b"\x00")) + png_chunk(b"IEND", b""))


def run(mad: Path, args: list[str], cwd: Path, env: dict | None = None, timeout: int = 180) -> subprocess.CompletedProcess:
    full = dict(os.environ)
    if MESSAGES.exists():
        full["MAD_CLI_MESSAGES"] = str(MESSAGES)
    full["NO_COLOR"] = "1"
    full["MAD_LOCALE"] = "en"
    if env:
        full.update(env)
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=full, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def run_json(mad: Path, args: list[str], cwd: Path, env: dict | None = None,
             expect_exit: int | None = 0, timeout: int = 180) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd, env=env, timeout=timeout)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1200], "__stderr__": proc.stderr[:1200]}
    if expect_exit is not None:
        check(f"{args[0]} {args[1] if len(args) > 1 else ''} exit={expect_exit}",
              proc.returncode == expect_exit,
              f"exit {proc.returncode}: {proc.stdout[:400]} {proc.stderr[:300]}")
    return proc, payload


def make_env(home: Path, tmp: Path) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    return {"CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp), "TMP": str(tmp), "TEMP": str(tmp)}


def read_requirements(doc: Path) -> dict | None:
    data = doc.read_bytes()
    if data[:8] == b"MADFILE\x00":
        data = data[16:]
    tar_bytes = bz2.decompress(data)
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as archive:
        for member in archive.getmembers():
            if member.name.endswith("requirements.plist"):
                return plistlib.loads(archive.extractfile(member).read())
    return None


def archive_minor(doc: Path) -> int:
    data = doc.read_bytes()
    if data[:8] != b"MADFILE\x00":
        return 0
    return struct.unpack("<H", data[10:12])[0]


class Workspace:
    def __init__(self, mad: Path, root: Path):
        self.mad = mad
        self.root = root
        self.home = root / "home"
        self.tmp = root / "tmp"
        self.env = make_env(self.home, self.tmp)
        self.work = root / "work"
        self.work.mkdir(parents=True, exist_ok=True)

    def create_source(self, name: str, rows: list[tuple]) -> Path:
        path = self.work / f"{name}.sqlite3"
        if path.exists():
            path.unlink()
        conn = sqlite3.connect(path)
        conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT MAD_DECIMAL(12,2), photo BLOB)")
        conn.executemany("INSERT INTO items(id, name, amount, photo) VALUES (?,?,?,?)", rows)
        conn.commit()
        conn.close()
        return path

    def make_document(self, name: str, rows: list[tuple], layout_builder) -> tuple[Path, dict]:
        source = self.create_source(name, rows)
        bindings = self.work / f"{name}.bindings.json"
        bindings.write_text(json.dumps({"items": {"driver": "sqlite3", "file": source.name}}, indent="\t"))
        program = self.work / f"{name}.madql"
        program.write_text("MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
                           "  SELECT i.id, i.name, i.amount, i.photo FROM items AS i ORDER BY i.id ASC;\n"
                           "ROOT items;\n")
        schema = self.work / f"{name}.schema.json"
        run_json(self.mad, ["sources", "capture", "--bindings", str(bindings), "--source", "items",
                            "--out", str(schema), "--json"], self.work, env=self.env)
        base = self.work / f"{name}-Base.mad"
        run_json(self.mad, ["madql", "save", str(program), "--bindings", str(bindings),
                            "--snapshot", str(schema), "--out", str(base), "--json"], self.work, env=self.env)
        layout_path = self.work / f"{name}.layout.json"
        run_json(self.mad, ["layout", "init", str(base), "--style", "table",
                            "--out", str(layout_path), "--json"], self.work, env=self.env)
        layout = json.loads(layout_path.read_text())
        layout_builder(layout)
        layout_path.write_text(json.dumps(layout, sort_keys=True))
        check_proc, check_payload = run_json(self.mad, ["layout", "check", str(layout_path),
                                                         "--against", str(base), "--json"], self.work, env=self.env)
        if not check_payload.get("valid"):
            print("layout check diagnostics:", json.dumps(check_payload.get("diagnostics"), indent=2)[:3000])
        doc = self.work / f"{name}.mad"
        run_json(self.mad, ["layout", "apply", str(layout_path), "--against", str(base),
                            "--out", str(doc), "--json"], self.work, env=self.env)
        return doc, layout

    def refresh(self, doc: Path) -> dict:
        _, payload = run_json(self.mad, ["refresh", str(doc), "--json"], self.work, env=self.env)
        return payload

    def export(self, doc: Path, fmt: str, out: Path, extra: list[str] | None = None,
               env_extra: dict | None = None, expect_exit: int | None = 0) -> tuple[subprocess.CompletedProcess, dict]:
        env = dict(self.env)
        if env_extra:
            env.update(env_extra)
        args = ["export", str(doc), "--format", fmt, "--out", str(out), "--json"]
        if extra:
            args.extend(extra)
        return run_json(self.mad, args, self.work, env=env, expect_exit=expect_exit)


def section_id(layout: dict, section_type: str) -> int:
    return next(int(s["id"]) for s in layout["sections"] if s["type"] == section_type)


def field_key(layout: dict, name: str) -> str:
    for field in layout["fields"]:
        if field.get("name") == name:
            return field["key"]
    raise KeyError(name)


def next_id(layout: dict) -> int:
    return max([int(e["id"]) for e in layout["elements"]] + [0]) + 1


def remove_photo_data_fields(layout: dict) -> None:
    layout["elements"] = [e for e in layout["elements"]
                          if not (e.get("kind") == "data-field" and
                                  str(e.get("field", "")).split(".")[-1] == "photo")
                          and not (e.get("kind") == "data-field" and
                                   str(e.get("field", "")).endswith(".photo"))]
    # The table generator names keys "<alias>.<field>"; match on the field entry.
    photo_keys = {f["key"] for f in layout["fields"] if f.get("name") == "photo"}
    layout["elements"] = [e for e in layout["elements"] if e.get("field") not in photo_keys]


def add_element(layout: dict, kind: str, section: str, frame: dict, **extra) -> int:
    identifier = next_id(layout)
    element = {"id": identifier, "kind": kind, "section": section_id(layout, section), "frame": frame}
    element.update(extra)
    layout["elements"].append(element)
    return identifier


def html_image_data_uris(html: str) -> list[bytes]:
    raw = re.findall(r'src="data:image/png;base64,([A-Za-z0-9+/=]+)"', html)
    return [base64.b64decode(item) for item in raw]


def html_barcode_alts(html: str) -> list[str]:
    return re.findall(r'<img src="data:image/png;base64,[A-Za-z0-9+/=]+" alt="([^"]*)"', html)


def json_report_lines(text: str) -> list[dict]:
    payload = json.loads(text)
    lines = []
    for page in payload["report"]["pages"]:
        for section in page["sections"]:
            for row in section["rows"]:
                for line in row["lines"]:
                    lines.append(line)
    return lines


def check_barcode_workflow(ws: Workspace, png_a: bytes, png_b: bytes) -> None:
    rows = [
        (1, "Alpha", "10.50", png_a),
        (2, "Beta", "-10.50", png_b),
        (3, "Gamma", None, None),
    ]
    amount_key_holder = {}

    def build(layout):
        remove_photo_data_fields(layout)
        amount_key_holder["key"] = field_key(layout, "amount")
        add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 180, "height": 40},
                    barcode={"type": 20, "humanReadable": True, "field": amount_key_holder["key"],
                             "payloadMode": "canonical", "scale": 1.0, "height": 40})

    doc, layout = ws.make_document("canonical", rows, build)
    ws.refresh(doc)
    html_path = ws.work / "canonical.html"
    ws.export(doc, "html", html_path, ["--cached"])
    html = html_path.read_text(encoding="utf-8")
    alts = html_barcode_alts(html)
    check("canonical barcode renders exact declared-scale decimals",
          alts.count("10.50") == 1 and alts.count("-10.50") == 1 and "11" not in alts,
          alts)
    check("canonical barcode suppresses the entire symbol for SQL NULL",
          not any("Gamma" in alt for alt in alts) and html.count("data:image/png;base64,") == 2,
          alts)

    # Composed outputKey for a canonical barcode is resolved through the shared key path.
    # Layout emit contains explicit payloadMode canonical and the second-slot shape.
    emitted_path = ws.work / "canonical.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(doc), "--out", str(emitted_path), "--json"], ws.work, env=ws.env)
    emitted = json.loads(emitted_path.read_text())
    barcode_elements = [e for e in emitted["elements"] if e.get("kind") == "barcode"]
    check("canonical barcode layout emit records payloadMode canonical",
          len(barcode_elements) == 1 and barcode_elements[0]["barcode"].get("payloadMode") == "canonical",
          barcode_elements)

    # Capability record: canonical-only document declares only the barcode capability.
    requirements = read_requirements(doc)
    check("canonical-only document declares the independent barcode capability",
          requirements is not None and requirements.get("requiredCapabilities") ==
          ["barcode-canonical-payload"] and archive_minor(doc) == 1, requirements)

    # Legacy layout element: explicit payloadMode legacy preserves historical 10.50 -> 11.
    def build_legacy(layout):
        build(layout)

    legacy_doc, _ = ws.make_document("legacy", rows, build_legacy)
    legacy_emit = ws.work / "legacy.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(legacy_doc), "--out", str(legacy_emit), "--json"], ws.work, env=ws.env)
    legacy_model = json.loads(legacy_emit.read_text())
    for element in legacy_model["elements"]:
        if element.get("kind") == "barcode":
            element["barcode"]["payloadMode"] = "legacy"
    legacy_model_path = ws.work / "legacy.model.json"
    legacy_model_path.write_text(json.dumps(legacy_model, sort_keys=True))
    legacy_doc2 = ws.work / "legacy-explicit.mad"
    run_json(ws.mad, ["layout", "apply", str(legacy_model_path), "--against", str(legacy_doc),
                      "--out", str(legacy_doc2), "--json"], ws.work, env=ws.env)
    ws.refresh(legacy_doc2)
    legacy_html = ws.work / "legacy.html"
    ws.export(legacy_doc2, "html", legacy_html, ["--cached"])
    legacy_alts = html_barcode_alts(legacy_html.read_text(encoding="utf-8"))
    check("explicit legacy barcode keeps historical 10.50 -> 11 and locale-free payload",
          sorted(legacy_alts) == ["-11", "11"], legacy_alts)
    legacy_requirements = read_requirements(legacy_doc2)
    check("legacy-only document declares no element feature capability",
          legacy_requirements is None or legacy_requirements.get("requiredCapabilities") == [], legacy_requirements)

    # Emit/apply round trip preserves the legacy mode (no silent upgrade).
    rt_emit = ws.work / "legacy-rt.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(legacy_doc2), "--out", str(rt_emit), "--json"], ws.work, env=ws.env)
    rt_model = json.loads(rt_emit.read_text())
    rt_barcodes = [e for e in rt_model["elements"] if e.get("kind") == "barcode"]
    check("emitted legacy barcode names payloadMode legacy",
          len(rt_barcodes) == 1 and rt_barcodes[0]["barcode"].get("payloadMode") == "legacy", rt_barcodes)
    # Unrelated edit: change a static label caption, apply, legacy barcode stays legacy.
    for element in rt_model["elements"]:
        if element.get("kind") == "static-label" and element.get("text"):
            element["text"] = element["text"] + " edited"
            break
    rt_model_path = ws.work / "legacy-rt.model.json"
    rt_model_path.write_text(json.dumps(rt_model, sort_keys=True))
    legacy_edited = ws.work / "legacy-edited.mad"
    run_json(ws.mad, ["layout", "apply", str(rt_model_path), "--against", str(legacy_doc2),
                      "--out", str(legacy_edited), "--json"], ws.work, env=ws.env)
    ws.refresh(legacy_edited)
    legacy_edited_html = ws.work / "legacy-edited.html"
    ws.export(legacy_edited, "html", legacy_edited_html, ["--cached"])
    check("editing unrelated layout content does not silently upgrade a legacy barcode",
          sorted(html_barcode_alts(legacy_edited_html.read_text(encoding="utf-8"))) == ["-11", "11"],
          html_barcode_alts(legacy_edited_html.read_text(encoding="utf-8")))

    # Explicit upgrade: layout check warns with 10.50/11 preview; apply writes a new
    # file (safe copy) and the original legacy document is unchanged.
    upgrade_model = json.loads(rt_emit.read_text())
    for element in upgrade_model["elements"]:
        if element.get("kind") == "barcode":
            element["barcode"]["payloadMode"] = "canonical"
    upgrade_path = ws.work / "upgrade.model.json"
    upgrade_path.write_text(json.dumps(upgrade_model, sort_keys=True))
    _, check_payload = run_json(ws.mad, ["layout", "check", str(upgrade_path),
                                         "--against", str(legacy_doc2), "--json"], ws.work, env=ws.env)
    warnings = check_payload.get("diagnostics") or []
    upgrade_warnings = [d for d in warnings if d.get("code") == "barcode-payload-upgrade"]
    check("explicit per-element upgrade preview warns about 10.50 formerly 11",
          bool(upgrade_warnings) and "10.50" in upgrade_warnings[0].get("message", "") and
          "11" in upgrade_warnings[0].get("message", "") and check_payload.get("valid") is True,
          check_payload)
    before_digest = file_sha256(legacy_doc2)
    upgraded = ws.work / "upgraded.mad"
    run_json(ws.mad, ["layout", "apply", str(upgrade_path), "--against", str(legacy_doc2),
                      "--out", str(upgraded), "--json"], ws.work, env=ws.env)
    check("the legacy original is byte-identical after upgrading a copy",
          file_sha256(legacy_doc2) == before_digest, before_digest)
    ws.refresh(upgraded)
    upgraded_html = ws.work / "upgraded.html"
    ws.export(upgraded, "html", upgraded_html, ["--cached"])
    check("the explicit upgrade changes the encoded payload to 10.50",
          sorted(html_barcode_alts(upgraded_html.read_text(encoding="utf-8"))) == ["-10.50", "10.50"],
          html_barcode_alts(upgraded_html.read_text(encoding="utf-8")))
    check("the upgraded document declares the canonical capability",
          (read_requirements(upgraded) or {}).get("requiredCapabilities") ==
          ["barcode-canonical-payload"], read_requirements(upgraded))

    # An omitted payloadMode on an existing legacy element preserves legacy (no
    # silent upgrade, no warning); only a new element id defaults to canonical.
    omitted_model = json.loads(rt_emit.read_text())
    for element in omitted_model["elements"]:
        if element.get("kind") == "barcode":
            element["barcode"].pop("payloadMode", None)
    omitted_path = ws.work / "omitted-legacy.model.json"
    omitted_path.write_text(json.dumps(omitted_model, sort_keys=True))
    _, omitted_check = run_json(ws.mad, ["layout", "check", str(omitted_path),
                                         "--against", str(legacy_doc2), "--json"], ws.work, env=ws.env)
    check("omitting payloadMode for an existing legacy barcode emits no upgrade warning",
          not any(d.get("code") == "barcode-payload-upgrade" for d in (omitted_check.get("diagnostics") or [])),
          omitted_check)
    omitted_doc = ws.work / "omitted-legacy.mad"
    run_json(ws.mad, ["layout", "apply", str(omitted_path), "--against", str(legacy_doc2),
                      "--out", str(omitted_doc), "--json"], ws.work, env=ws.env)
    ws.refresh(omitted_doc)
    omitted_html = ws.work / "omitted-legacy.html"
    ws.export(omitted_doc, "html", omitted_html, ["--cached"])
    check("existing legacy barcode stays legacy when apply omits payloadMode",
          sorted(html_barcode_alts(omitted_html.read_text(encoding="utf-8"))) == ["-11", "11"] and
          (read_requirements(omitted_doc) or {}).get("requiredCapabilities") in (None, []),
          html_barcode_alts(omitted_html.read_text(encoding="utf-8")))

    default_model = json.loads(rt_emit.read_text())
    next_barcode_id = max(int(e["id"]) for e in default_model["elements"]) + 1
    for element in default_model["elements"]:
        if element.get("kind") == "barcode":
            element["id"] = next_barcode_id
            element["barcode"].pop("payloadMode", None)
    default_path = ws.work / "default.model.json"
    default_path.write_text(json.dumps(default_model, sort_keys=True))
    default_doc = ws.work / "new-default.mad"
    run_json(ws.mad, ["layout", "apply", str(default_path), "--against", str(legacy_doc2),
                      "--out", str(default_doc), "--json"], ws.work, env=ws.env)
    emitted_default = ws.work / "new-default.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(default_doc), "--out", str(emitted_default), "--json"], ws.work, env=ws.env)
    default_emit = json.loads(emitted_default.read_text())
    check("new barcode creation defaults to canonical payload mode",
          [e["barcode"].get("payloadMode") for e in default_emit["elements"] if e.get("kind") == "barcode"] == ["canonical"],
          default_emit)

    # Two slots and constant/field canonical joining; optional unused second slot;
    # empty configured payload and encoder refusal fail with structured errors.
    def build_slots(layout):
        remove_photo_data_fields(layout)
        amount = field_key(layout, "amount")
        name = field_key(layout, "name")
        add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 200, "height": 40},
                    barcode={"type": 20, "staticInput": "000123", "field2": amount,
                             "payloadMode": "canonical", "humanReadable": True, "height": 40})
        add_element(layout, "barcode", "detail", {"x": 220, "y": 30, "width": 200, "height": 40},
                    barcode={"type": 20, "field": name, "payloadMode": "canonical",
                             "humanReadable": True, "height": 40})

    slots_doc, _ = ws.make_document("slots", rows, build_slots)
    ws.refresh(slots_doc)
    slots_html = ws.work / "slots.html"
    ws.export(slots_doc, "html", slots_html, ["--cached"])
    slot_alts = html_barcode_alts(slots_html.read_text(encoding="utf-8"))
    check("canonical static+field slots join without separator and preserve leading zeros",
          slot_alts.count("00012310.50") == 1 and slot_alts.count("000123-10.50") == 1 and
          "Alpha" in slot_alts and "Beta" in slot_alts, slot_alts)
    slots_emit = ws.work / "slots.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(slots_doc), "--out", str(slots_emit), "--json"], ws.work, env=ws.env)
    slots_model = json.loads(slots_emit.read_text())
    two_slot = [e for e in slots_model["elements"] if e.get("kind") == "barcode" and
                e["barcode"].get("staticInput2", e["barcode"].get("field2"))]
    check("layout emit/apply preserves the canonical second slot",
          any("field2" in e["barcode"] for e in two_slot), slots_model["elements"])

    # Configured empty string payload and encoder capacity/symbology refusal.
    def build_empty(layout):
        remove_photo_data_fields(layout)
        add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 200, "height": 40},
                    barcode={"type": 20, "staticInput": "", "payloadMode": "canonical", "height": 40})

    empty_doc, _ = ws.make_document("empty-barcode", rows, build_empty)
    ws.refresh(empty_doc)
    empty_out = ws.work / "empty.html"
    empty_out.write_bytes(b"sentinel-empty")
    _, empty_payload = ws.export(empty_doc, "html", empty_out, ["--cached"], expect_exit=None)
    check("canonical empty payload fails with a structured export error",
          empty_payload.get("ok") is False and
          "empty" in json.dumps(empty_payload).lower() and
          empty_out.read_bytes() == b"sentinel-empty",
          empty_payload)

    def build_invalid_symbology(layout):
        remove_photo_data_fields(layout)
        add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 200, "height": 40},
                    barcode={"type": 13, "staticInput": "NOT-AN-EAN", "payloadMode": "canonical", "height": 40})

    invalid_doc, _ = ws.make_document("invalid-barcode", rows, build_invalid_symbology)
    ws.refresh(invalid_doc)
    invalid_out = ws.work / "invalid.html"
    invalid_out.write_bytes(b"sentinel-invalid")
    _, invalid_payload = ws.export(invalid_doc, "html", invalid_out, ["--cached"], expect_exit=None)
    check("canonical invalid symbology/capacity fails with a structured export error",
          invalid_payload.get("ok") is False and
          ("barcode" in json.dumps(invalid_payload).lower() or
           "encode" in json.dumps(invalid_payload).lower()) and
          invalid_out.read_bytes() == b"sentinel-invalid",
          invalid_payload)


def check_field_image_workflow(ws: Workspace, png_a: bytes, png_b: bytes, huge_png: bytes) -> None:
    assert len(png_a) == len(png_b) and png_a != png_b
    rows = [
        (1, "Alpha", "10.50", png_a),
        (2, "Beta", "-10.50", png_b),
        (3, "Gamma", "0.00", None),
    ]
    photo_key_holder = {}

    def build(layout):
        photo_key = field_key(layout, "photo")
        photo_key_holder["key"] = photo_key
        remove_photo_data_fields(layout)
        add_element(layout, "data-field", "detail",
                    {"x": 8, "y": 30, "width": 48, "height": 48},
                    showAs="image-png", field=photo_key, text="")

    doc, _ = ws.make_document("field-image", rows, build)
    requirements = read_requirements(doc)
    check("field-image-only document declares the independent field-image capability",
          requirements is not None and requirements.get("requiredCapabilities") ==
          ["field-image-png"] and archive_minor(doc) == 1, requirements)
    emit_path = ws.work / "field-image.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(doc), "--out", str(emit_path), "--json"], ws.work, env=ws.env)
    emitted = json.loads(emit_path.read_text())
    field_elements = [e for e in emitted["elements"] if e.get("kind") == "data-field" and
                      e.get("showAs") == "image-png"]
    check("layout emit spells the field image Data Field showAs image-png",
          len(field_elements) == 1 and field_elements[0].get("field") == photo_key_holder["key"],
          emitted["elements"])
    # Apply the emitted model to a copy (round trip) and render.
    emitted_path_text = emit_path.read_text()
    ws.refresh(doc)
    html_path = ws.work / "field-image.html"
    ws.export(doc, "html", html_path, ["--cached"])
    html = html_path.read_text(encoding="utf-8")
    uris = html_image_data_uris(html)
    check("field image renders validated original bytes for each distinct input",
          len(uris) == 2 and uris[0] == png_a and uris[1] == png_b, [len(u) for u in uris])
    uris_set = list(uri for uri in uris)
    check("same-length different PNG bytes stay distinct in output",
          len(uris_set) == 2 and uris_set[0] != uris_set[1], [sha256(u) for u in uris])
    json_path = ws.work / "field-image.report.json"
    ws.export(doc, "json-report", json_path, ["--cached"])
    lines = json_report_lines(json_path.read_text())
    image_tokens = [line for line in lines if line.get("kind") == "Image" and line.get("image") is True]
    blank_images = [line for line in lines if line.get("kind") == "Image" and line.get("image") is not True]
    check("json-report carries two image tokens and a blank NULL placeholder line",
          len(image_tokens) == 2 and len(blank_images) == 1, lines)
    pdf_path = ws.work / "field-image.pdf"
    ws.export(doc, "pdf", pdf_path, ["--cached"])
    pdf_bytes = pdf_path.read_bytes()
    check("PDF export succeeds with the field images",
          pdf_bytes.startswith(b"%PDF-") and b"%%EOF" in pdf_bytes[-4096:] and b"/Image" in pdf_bytes,
          len(pdf_bytes))

    # Layout round trip preserves the field image presentation and binding.
    rt_doc = ws.work / "field-image-rt.mad"
    # Re-apply emitted layout against the original document.
    run_json(ws.mad, ["layout", "apply", str(emit_path), "--against", str(doc),
                      "--out", str(rt_doc), "--json"], ws.work, env=ws.env)
    rt_emit = ws.work / "field-image-rt.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(rt_doc), "--out", str(rt_emit), "--json"], ws.work, env=ws.env)
    rt_elements = [e for e in json.loads(rt_emit.read_text())["elements"]
                   if e.get("kind") == "data-field" and e.get("showAs") == "image-png"]
    check("field image layout emit/apply round-trips presentation and binding",
          len(rt_elements) == 1 and rt_elements[0].get("field") == photo_key_holder["key"], rt_elements)

    # Offline reviewed results and failed refresh preservation.
    reviewed_digest = file_sha256(html_path)
    source_path = ws.work / "field-image.sqlite3"
    saved_source = ws.work / "field-image.sqlite3.saved"
    source_path.rename(saved_source)
    offline_path = ws.work / "offline.html"
    ws.export(doc, "html", offline_path, ["--cached"])
    check("cached export stays offline and byte-identical without the source",
          file_sha256(offline_path) == reviewed_digest, file_sha256(offline_path))
    failed_refresh, failed_payload = run_json(ws.mad, ["refresh", str(doc), "--json"], ws.work,
                                              env=ws.env, expect_exit=None)
    check("a failed refresh does not destroy the published result",
          failed_payload.get("ok") is False, failed_payload)
    still_offline = ws.work / "offline-after-failure.html"
    ws.export(doc, "html", still_offline, ["--cached"])
    check("the reviewed generation remains exportable after a failed refresh",
          file_sha256(still_offline) == reviewed_digest, file_sha256(still_offline))
    saved_source.rename(source_path)

    # Unselected BLOB remains unselected: a text-only layout on the same source prunes
    # the blob column from the cached result, while the selected field image caches it.
    def build_text_only(layout):
        remove_photo_data_fields(layout)

    text_doc, _ = ws.make_document("unselected-blob", rows, build_text_only)
    ws.refresh(text_doc)
    text_html = ws.work / "unselected-blob.html"
    ws.export(text_doc, "html", text_html, ["--cached"])
    check("unselected BLOB is absent from exports", "data:image/png;base64," not in text_html.read_text())
    def cached_result_files(document: Path) -> list[Path]:
        _, info = run_json(ws.mad, ["inspect", str(document), "--json"], ws.work, env=ws.env, expect_exit=None)
        cache = info.get("cache") or {}
        cache_path = cache.get("path") or ""
        generation = cache.get("generation") or ""
        result: list[Path] = []
        if cache_path:
            directory = Path(cache_path).parent
            if generation:
                candidate = directory / f"{generation}.maddb"
                if candidate.exists():
                    result.append(candidate)
            if not result and directory.exists():
                result = sorted(directory.glob("*.maddb"), key=lambda p: p.stat().st_mtime, reverse=True)[:1]
        return result

    selected_caches = cached_result_files(doc)
    unselected_caches = cached_result_files(text_doc)
    selected_contains_blob = any(png_a in (c.read_bytes() if c.stat().st_size < 64 * 1024 * 1024 else b"")
                                 for c in selected_caches)
    unselected_contains_blob = any(png_a in (c.read_bytes() if c.stat().st_size < 64 * 1024 * 1024 else b"")
                                   for c in unselected_caches)
    check("selected field image bytes are materialized in its cached result",
          bool(selected_caches) and selected_contains_blob, selected_caches)
    check("unselected document omits the BLOB bytes from its cached result",
          bool(unselected_caches) and not unselected_contains_blob, unselected_caches)

    # Refusals: zero-length BLOB, corrupt bytes with embedded NUL, 4 MiB opaque blob,
    # pathological dimensions, wrong field type, missing binding.
    refusal_cases = [
        ("zero-length", [(1, "Zero", "1.00", b"")], "zero-length", "empty"),
        ("corrupt-nul", [(1, "Corrupt", "1.00", b"five\x00bytes")], "not a supported image", ""),
        ("four-mib", [(1, "HugeBlob", "1.00", b"Q" * (4 * 1024 * 1024))], "not a supported image", ""),
        ("oversized-header", [(1, "Pathological", "1.00", huge_png)], "exceeds the allowed size", ""),
    ]
    for case_name, case_rows, phrase1, phrase2 in refusal_cases:
        def build_refusal(layout, _name=case_name):
            photo_key = field_key(layout, "photo")
            remove_photo_data_fields(layout)
            add_element(layout, "data-field", "detail",
                        {"x": 8, "y": 30, "width": 48, "height": 48},
                        showAs="image-png", field=photo_key, text="")
        case_doc, _ = ws.make_document(f"refuse-{case_name}", case_rows, build_refusal)
        ws.refresh(case_doc)
        dest = ws.work / f"refuse-{case_name}.html"
        dest.write_bytes(b"destination-sentinel")
        proc, payload = ws.export(case_doc, "html", dest, ["--cached"], expect_exit=None)
        text = json.dumps(payload)
        check(f"field image refusal ({case_name}) fails and preserves the destination",
              proc.returncode != 0 and payload.get("ok") is False and dest.read_bytes() == b"destination-sentinel" and
              phrase1 in text and (phrase2 in text if phrase2 else True),
              text[:800])
        siblings = [p.name for p in ws.work.iterdir() if p.name.startswith((".mad-pdf-", ".mad-export-"))]
        check(f"field image refusal ({case_name}) leaves no staging", not siblings, siblings)

    # Wrong field type and missing binding are refused at layout check.
    def build_wrong_type(layout):
        remove_photo_data_fields(layout)
        add_element(layout, "data-field", "detail",
                    {"x": 8, "y": 30, "width": 48, "height": 48},
                    showAs="image-png", field=field_key(layout, "name"), text="")

    base_wrong = ws.work / "field-image-Base.mad"
    layout_wrong_path = ws.work / "wrong-type.layout.json"
    run_json(ws.mad, ["layout", "init", str(ws.work / "field-image-Base.mad"), "--style", "table",
                      "--out", str(layout_wrong_path), "--json"], ws.work, env=ws.env)
    wrong_layout = json.loads(layout_wrong_path.read_text())
    build_wrong_type(wrong_layout)
    layout_wrong_path.write_text(json.dumps(wrong_layout, sort_keys=True))
    _, wrong_payload = run_json(ws.mad, ["layout", "check", str(layout_wrong_path),
                                         "--against", str(base_wrong), "--json"],
                                ws.work, env=ws.env, expect_exit=None)
    diagnostics = wrong_payload.get("diagnostics") or []
    check("Image (PNG) on a text field is refused at layout check",
          wrong_payload.get("valid") is False and
          any(d.get("code") == "incompatible-field-type" for d in diagnostics), wrong_payload)

    missing_layout = json.loads(layout_wrong_path.read_text())
    for element in missing_layout["elements"]:
        if element.get("showAs") == "image-png":
            element.pop("field", None)
    missing_layout_path = ws.work / "missing-binding.layout.json"
    missing_layout_path.write_text(json.dumps(missing_layout, sort_keys=True))
    _, missing_payload = run_json(ws.mad, ["layout", "check", str(missing_layout_path),
                                           "--against", str(base_wrong), "--json"],
                                  ws.work, env=ws.env, expect_exit=None)
    missing_diags = missing_payload.get("diagnostics") or []
    check("Image (PNG) without a field binding is refused at layout check",
          missing_payload.get("valid") is False and
          any(d.get("code") == "missing-field" for d in missing_diags), missing_payload)

    # Dependency rename: migrate the schema field name photo -> avatar and verify the
    # field image binding follows the stable query-field identity.
    rename_dir = ws.work / "rename"
    rename_dir.mkdir(exist_ok=True)
    old_db = rename_dir / "rename_old.sqlite3"
    conn = sqlite3.connect(old_db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT MAD_DECIMAL(12,2), photo BLOB)")
    conn.executemany("INSERT INTO items(id, name, amount, photo) VALUES (?,?,?,?)", rows)
    conn.commit(); conn.close()
    old_bindings = rename_dir / "old.bindings.json"
    old_bindings.write_text(json.dumps({"items": {"driver": "sqlite3", "file": old_db.name}}))
    prog = rename_dir / "rename.madql"
    prog.write_text("MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
                    "  SELECT i.id, i.name, i.amount, i.photo FROM items AS i ORDER BY i.id ASC;\n"
                    "ROOT items;\n")
    old_schema = rename_dir / "old.schema.json"
    run_json(ws.mad, ["sources", "capture", "--bindings", str(old_bindings), "--source", "items",
                      "--out", str(old_schema), "--json"], rename_dir, env=ws.env)
    base_rename = rename_dir / "RenameBase.mad"
    run_json(ws.mad, ["madql", "save", str(prog), "--bindings", str(old_bindings),
                      "--snapshot", str(old_schema), "--out", str(base_rename), "--json"],
             rename_dir, env=ws.env)
    rename_layout_path = rename_dir / "rename.layout.json"
    run_json(ws.mad, ["layout", "init", str(base_rename), "--style", "table",
                      "--out", str(rename_layout_path), "--json"], rename_dir, env=ws.env)
    rename_layout = json.loads(rename_layout_path.read_text())
    old_photo_key = field_key(rename_layout, "photo")
    remove_photo_data_fields(rename_layout)
    add_element(rename_layout, "data-field", "detail", {"x": 8, "y": 30, "width": 48, "height": 48},
                showAs="image-png", field=old_photo_key, text="")
    rename_layout_path.write_text(json.dumps(rename_layout, sort_keys=True))
    rename_doc = rename_dir / "Rename.mad"
    run_json(ws.mad, ["layout", "apply", str(rename_layout_path), "--against", str(base_rename),
                      "--out", str(rename_doc), "--json"], rename_dir, env=ws.env)
    ws.refresh(rename_doc)
    new_db = rename_dir / "rename_new.sqlite3"
    conn = sqlite3.connect(new_db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT MAD_DECIMAL(12,2), avatar BLOB)")
    conn.executemany("INSERT INTO items(id, name, amount, avatar) VALUES (?,?,?,?)", rows)
    conn.commit(); conn.close()
    new_bindings = rename_dir / "new.bindings.json"
    new_bindings.write_text(json.dumps({"items": {"driver": "sqlite3", "file": new_db.name}}))
    new_schema = rename_dir / "new.schema.json"
    run_json(ws.mad, ["sources", "capture", "--bindings", str(new_bindings), "--source", "items",
                      "--out", str(new_schema), "--json"], rename_dir, env=ws.env)
    plan_path = rename_dir / "plan.json"
    run_json(ws.mad, ["sources", "compare", str(rename_doc), "--source", "1", "--target", "items",
                      "--bindings", str(new_bindings), "--snapshot", str(new_schema),
                      "--out", str(plan_path), "--json"], rename_dir, env=ws.env)
    plan = json.loads(plan_path.read_text())
    for change in plan.get("changes", []):
        for table in change.get("tables", []):
            for field in table.get("fields", []):
                if field.get("from") == "photo" or field.get("name") == "photo":
                    field["decision"] = "map"
                    field["to"] = "avatar"
    plan_path.write_text(json.dumps(plan, sort_keys=True))
    run_json(ws.mad, ["sources", "check", str(plan_path), "--against", str(rename_doc),
                      "--bindings", str(new_bindings), "--snapshot", str(new_schema), "--json"],
             rename_dir, env=ws.env)
    renamed_doc = rename_dir / "Renamed.mad"
    _, apply_payload = run_json(ws.mad, ["sources", "apply", str(plan_path), "--against", str(rename_doc),
                                         "--bindings", str(new_bindings), "--snapshot", str(new_schema),
                                         "--out", str(renamed_doc), "--json"],
                                rename_dir, env=ws.env, expect_exit=None)
    rename_emit = rename_dir / "renamed.emitted.json"
    run_json(ws.mad, ["layout", "emit", str(renamed_doc), "--out", str(rename_emit), "--json"],
             rename_dir, env=ws.env, expect_exit=None)
    renamed_model = json.loads(rename_emit.read_text()) if rename_emit.exists() and rename_emit.stat().st_size > 0 else {}
    renamed_fields = [e for e in renamed_model.get("elements", [])
                      if e.get("kind") == "data-field" and e.get("showAs") == "image-png"]
    check("field image binding follows a schema field rename to its new key",
          apply_payload.get("ok") is True and len(renamed_fields) == 1 and
          renamed_fields[0].get("field", "").endswith("avatar"), (apply_payload, renamed_fields))
    if renamed_fields:
        ws.refresh(renamed_doc)
        renamed_html = rename_dir / "renamed.html"
        ws.export(renamed_doc, "html", renamed_html, ["--cached"])
        uris = html_image_data_uris(renamed_html.read_text(encoding="utf-8"))
        check("the renamed field image still renders the same validated bytes",
              uris == [png_a, png_b], [sha256(u) for u in uris])

    # Dependency removal: dropping the field a field image depends on is refused as a
    # designer conflict rather than silently unlinking the element.
    removed_dir = ws.work / "removed"
    removed_dir.mkdir(exist_ok=True)
    removed_db = removed_dir / "removed.sqlite3"
    conn = sqlite3.connect(removed_db)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, amount TEXT MAD_DECIMAL(12,2))")
    conn.executemany("INSERT INTO items(id, name, amount) VALUES (?,?,?)",
                     [(r[0], r[1], r[2]) for r in rows])
    conn.commit(); conn.close()
    removed_bindings = removed_dir / "removed.bindings.json"
    removed_bindings.write_text(json.dumps({"items": {"driver": "sqlite3", "file": removed_db.name}}))
    removed_schema = removed_dir / "removed.schema.json"
    run_json(ws.mad, ["sources", "capture", "--bindings", str(removed_bindings), "--source", "items",
                      "--out", str(removed_schema), "--json"], removed_dir, env=ws.env)
    removed_plan = removed_dir / "plan.json"
    run_json(ws.mad, ["sources", "compare", str(rename_doc), "--source", "1", "--target", "items",
                      "--bindings", str(removed_bindings), "--snapshot", str(removed_schema),
                      "--out", str(removed_plan), "--json"], removed_dir, env=ws.env)
    removed_before = file_sha256(rename_doc)
    removed_out = removed_dir / "Removed.mad"
    proc, payload = run_json(ws.mad, ["sources", "apply", str(removed_plan), "--against", str(rename_doc),
                                      "--bindings", str(removed_bindings), "--snapshot", str(removed_schema),
                                      "--out", str(removed_out), "--json"],
                             removed_dir, env=ws.env, expect_exit=None)
    check("removing a field still referenced by a field image is refused, leaving the document unchanged",
          payload.get("ok") is False and not removed_out.exists() and
          file_sha256(rename_doc) == removed_before,
          (payload, removed_out.exists()))


def check_old_reader(ws: Workspace, old_mad: Path, png_a: bytes) -> None:
    # Canonical-only, field-image-only and legacy-only documents.
    rows = [(1, "Alpha", "10.50", png_a)]

    def barcode_model(payload_mode: str):
        def build(layout):
            remove_photo_data_fields(layout)
            add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 180, "height": 40},
                        barcode={"type": 20, "humanReadable": True, "field": field_key(layout, "amount"),
                                 "payloadMode": payload_mode, "scale": 1.0, "height": 40})
        return build

    canonical_doc, _ = ws.make_document("old-canonical", rows, barcode_model("canonical"))
    field_doc, _ = ws.make_document("old-field", rows, lambda layout: (
        remove_photo_data_fields(layout),
        add_element(layout, "data-field", "detail", {"x": 8, "y": 30, "width": 48, "height": 48},
                    showAs="image-png", field=field_key(layout, "photo"), text="")))
    legacy_doc, _ = ws.make_document("old-legacy", rows, barcode_model("legacy"))
    ws.refresh(legacy_doc)
    legacy_out = ws.work / "old-legacy.html"
    proc = run(old_mad, ["export", str(legacy_doc), "--cached", "--format", "html",
                         "--out", str(legacy_out), "--json"], ws.work, env=ws.env)
    check("unmodified legacy-only document still opens and renders in the old reader",
          proc.returncode == 0 and sorted(html_barcode_alts(legacy_out.read_text(encoding="utf-8"))) == ["11"],
          f"rc={proc.returncode} {proc.stdout[:400]} {proc.stderr[:300]}")
    for label, doc, capability in (("canonical", canonical_doc, "barcode-canonical-payload"),
                                   ("field-image", field_doc, "field-image-png")):
        dest = ws.work / f"old-{label}.html"
        proc = run(old_mad, ["export", str(doc), "--cached", "--format", "html",
                             "--out", str(dest), "--json"], ws.work, env=ws.env)
        combined = proc.stdout + proc.stderr
        check(f"old reader refuses a {label} document before extraction/output",
              proc.returncode != 0 and capability in combined and not dest.exists(),
              f"rc={proc.returncode} out={proc.stdout[:400]} err={proc.stderr[:300]}")
    # Both capabilities independent: a doc carrying both lists both names.
    def both_build(layout):
        remove_photo_data_fields(layout)
        add_element(layout, "barcode", "detail", {"x": 8, "y": 30, "width": 180, "height": 40},
                    barcode={"type": 20, "humanReadable": True, "field": field_key(layout, "amount"),
                             "payloadMode": "canonical", "height": 40})
        add_element(layout, "data-field", "detail", {"x": 8, "y": 80, "width": 48, "height": 48},
                    showAs="image-png", field=field_key(layout, "photo"), text="")
    both_doc, _ = ws.make_document("both-features", rows, both_build)
    requirements = read_requirements(both_doc)
    check("a document with both features lists both independent capabilities",
          requirements is not None and
          set(requirements.get("requiredCapabilities") or []) ==
          {"barcode-canonical-payload", "field-image-png"} and
          len(requirements.get("requiredCapabilities") or []) == 2, requirements)
    proc = run(old_mad, ["inspect", str(both_doc), "--json"], ws.work, env=ws.env)
    combined = proc.stdout + proc.stderr
    check("old reader refuses a combined-feature document safely",
          proc.returncode != 0 and
          ("field-image-png" in combined or "barcode-canonical-payload" in combined) and
          "does not support" in combined,
          f"rc={proc.returncode} out={proc.stdout[:400]} err={proc.stderr[:300]}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True, type=Path)
    parser.add_argument("--old-mad", type=Path, default=None)
    parser.add_argument("--report", type=Path, default=None)
    args = parser.parse_args()
    mad = args.mad.resolve()
    old_mad = args.old_mad.resolve() if args.old_mad else None
    if not mad.exists():
        print(f"ERROR: mad binary not found: {mad}")
        return 2
    root = Path(tempfile.mkdtemp(prefix="mad-3e2b-elements-"))
    try:
        ws = Workspace(mad, root)
        png_a = make_png(8, 8, 1)
        png_b = make_png(8, 8, 2)
        target = max(len(png_a), len(png_b)) + 32
        png_a = make_png(8, 8, 1, pad_to=target)
        png_b = make_png(8, 8, 2, pad_to=target)
        check("fixture PNGs are valid, same length and distinct",
              len(png_a) == len(png_b) and png_a != png_b and png_a.startswith(b"\x89PNG"),
              (len(png_a), len(png_b)))
        huge_png = synthetic_huge_png()
        check_barcode_workflow(ws, png_a, png_b)
        check_field_image_workflow(ws, png_a, png_b, huge_png)
        if old_mad is not None:
            check_old_reader(ws, old_mad, png_a)
        else:
            print("skip old-reader checks (--old-mad not supplied)")
    finally:
        shutil.rmtree(root, ignore_errors=True)
        if args.report:
            args.report.write_text(json.dumps({"checks": RESULTS}, indent=2) + "\n")
    print(f"\nELEMENTS3E2B {PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
