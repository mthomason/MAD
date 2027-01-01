#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0D5 verified rendering and derived layout identity acceptance tests.

Internal verified rendering is reached only through the test-only compiled
harness (`mad-verified-delivery-harness`): real internal v3 publications are
written by the D4 writer provider and rendered through the engine formatter,
page builder, print renderer, CLI and serve routes. The released public `mad`
binary keeps refusing v3 without fallback. Expected values (rows, amounts,
totals, page membership, hashes) are computed independently in Python.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, HERE / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


d3b = _load("mad_d3b_acceptance", "run-result-integrity-r10d3b-tests.py")
d4 = _load("mad_d4_acceptance", "run-result-integrity-r10d4-tests.py")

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
        print(f"FAIL {name}: {str(detail)[:2400]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


def sha256_file(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def derived_files(cache: Path):
    return sorted(p for p in cache.iterdir()
                  if p.is_file() and "_v2_" in p.name and p.name.endswith(".madac"))


def copy_cache_directory_private(source: Path, destination: Path):
    """Copy a cache namespace so its destination is owner-private on every OS.

    On Windows a plain copytree creates inherited, unprotected ACEs; the
    verified reader correctly refuses an unprotected cache directory. Create
    each copied directory with an explicit protected current-user/SYSTEM/
    Administrators DACL (the same principals the engine permits) and copy files
    into it so they inherit only those explicit ACEs.
    """
    if os.name != "nt":
        shutil.copytree(source, destination)
        os.chmod(destination, 0o700)
        return
    user = subprocess.check_output(["whoami"], text=True).strip()

    def copy_directory(src: Path, dst: Path):
        os.makedirs(dst)
        result = subprocess.run(
            ["icacls", str(dst), "/inheritance:r", "/grant:r",
             "*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F",
             f"{user}:(OI)(CI)F"],
            capture_output=True, text=True)
        if result.returncode != 0:
            raise RuntimeError(
                f"could not make copied cache directory private: {result.stdout} {result.stderr}")
        for entry in os.scandir(src):
            target = dst / entry.name
            if entry.is_dir(follow_symlinks=False):
                copy_directory(Path(entry.path), target)
            else:
                shutil.copy2(entry.path, target)

    copy_directory(source, destination)

def layout_file_state(cache: Path):
    out = []
    for p in derived_files(cache):
        st = p.stat()
        out.append({"name": p.name, "size": st.st_size, "mtime_ns": st.st_mtime_ns, "sha256": sha256_file(p)})
    return out


# Grouped C5-05-equivalent synthetic data: 7 groups, 4 pages (2/2/2/1 via
# uniform 300pt group blocks on a 792pt page), 12 aggregate placements
# (7 group sums, 4 page sums, 1 report sum); sale_id 2001 amount 30.37;
# independent grand total 1155.36.
GROUPED_ROWS = [
    (2001, "R2", "sale-2001", 1, "30.37", "note"),
    (2002, "R1", "sale-2002", 1, "50.25", "note"),
    (2003, "R1", "sale-2003", 1, "100.00", "note"),
    (2004, "R2", "sale-2004", 1, "60.00", "note"),
    (2005, "R3", "sale-2005", 1, "200.00", "note"),
    (2006, "R3", "sale-2006", 1, "40.00", "note"),
    (2007, "R4", "sale-2007", 1, "75.50", "note"),
    (2008, "R4", "sale-2008", 1, "25.11", "note"),
    (2009, "R5", "sale-2009", 1, "300.00", "note"),
    (2013, "R5", "sale-2013", 1, "0.00", "note"),
    (2010, "R6", "sale-2010", 1, "120.00", "note"),
    (2011, "R6", "sale-2011", 1, "80.00", "note"),
    (2012, "R7", "sale-2012", 1, "74.13", "note"),
]
GROUPED_GROUPS = ["R1", "R2", "R3", "R4", "R5", "R6", "R7"]
GROUPED_PAGE_GROUPS = [["R1", "R2"], ["R3", "R4"], ["R5", "R6"], ["R7"]]
GROUPED_TOTAL = Decimal("1155.36")
GROUPED_MUTATED_TOTAL = Decimal("1224.98")
GROUPED_GROUP_TOTALS = {
    "R1": Decimal("150.25"), "R2": Decimal("90.37"), "R3": Decimal("240.00"),
    "R4": Decimal("100.61"), "R5": Decimal("300.00"), "R6": Decimal("200.00"),
    "R7": Decimal("74.13"),
}
GROUPED_PAGE_TOTALS = [Decimal("240.62"), Decimal("340.61"), Decimal("500.00"), Decimal("74.13")]


def field_map(layout, doc_data=None):
    fields = layout.get("fields") or []
    mapping = {}
    for f in fields:
        key = f.get("key", "")
        mapping[key.split(".")[-1].strip('"')] = key
    return mapping


def make_grouped_layout(init_layout: dict, amount_field, id_field, region_field,
                        detail_height=50, header_height=180, footer_height=20):
    layout = json.loads(json.dumps(init_layout))
    by_type = {s["type"]: s for s in layout["sections"]}
    detail = by_type["detail"]
    rfooter = by_type.get("report-footer") or next(s for s in layout["sections"] if s["type"] == "report-footer")
    pfooter = by_type.get("page-footer") or next(s for s in layout["sections"] if s["type"] == "page-footer")
    layout["elements"] = []
    layout["sections"] = [s for s in layout["sections"] if s["type"] not in ("group-header", "group-footer")]
    header_id = max(s["id"] for s in layout["sections"]) + 1
    footer_id = header_id + 1
    layout["groups"] = [{"index": 1, "field": region_field, "sections": [header_id, footer_id],
                         "sort": 0, "weight": 1}]
    layout["sections"] += [
        {"group": 1, "groupField": region_field, "height": header_height, "id": header_id,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 1, "groupField": region_field, "height": footer_height, "id": footer_id,
         "pageBreak": False, "type": "group-footer", "visible": True},
    ]
    eid = 1

    def add(kind, section, x, y, w, h, extra):
        nonlocal eid
        base = {"id": eid, "kind": kind, "section": section,
                "frame": {"x": x, "y": y, "width": w, "height": h}, "style": {"size": 8}}
        base.update(extra)
        eid += 1
        layout["elements"].append(base)

    add("group-key", header_id, 8, 0, 160, header_height, {"group": 1})
    add("static-label", header_id, 220, 0, 120, 20, {"text": "Region", "style": {"size": 8}})
    add("data-field", detail["id"], 8, 0, 100, detail_height, {"field": id_field, "text": "[id]"})
    add("data-field", detail["id"], 140, 0, 120, detail_height, {"field": amount_field, "text": "[amount]"})
    add("aggregate", footer_id, 8, 0, 160, footer_height,
        {"aggregate": {"function": "sum", "field": amount_field, "scope": "group", "group": 1}})
    add("aggregate", rfooter["id"], 8, 0, 160, footer_height,
        {"aggregate": {"function": "sum", "field": amount_field, "scope": "report"}})
    add("aggregate", pfooter["id"], 8, 0, 160, footer_height,
        {"aggregate": {"function": "sum", "field": amount_field, "scope": "page"}})
    add("static-label", pfooter["id"], 220, 0, 120, footer_height, {"text": "PAGE FOOT"})
    return layout


def apply_layout_in_place(fixture: d3b.Fixture, layout: dict, query=None):
    case = fixture.case
    (case / "layout.json").write_text(json.dumps(layout, sort_keys=True), encoding="utf-8")
    against = fixture.doc.name
    out_name = "LayoutApplied.mad"
    for args in (
        ["layout", "check", "layout.json", "--against", against, "--json"],
        ["layout", "apply", "layout.json", "--against", against, "--out", out_name, "--json"],
    ):
        cmd = args[:]
        if query is not None:
            cmd += ["--query", str(query)]
        proc = fixture.run(cmd)
        if proc.returncode != 0:
            raise RuntimeError(f"layout command failed: {cmd} {proc.stdout[-500:]} {proc.stderr[-500:]}")
    os.replace(case / out_name, fixture.doc)


def author_layout_for_query(fixture: d3b.Fixture, query=None, style="table"):
    try:
        (fixture.case / "init.json").unlink()
    except FileNotFoundError:
        pass
    cmd = ["layout", "init", fixture.doc.name, "--style", style, "--out", "init.json", "--json"]
    if query is not None:
        cmd += ["--query", str(query)]
    proc = fixture.run(cmd)
    if proc.returncode != 0:
        raise RuntimeError(f"layout init failed: {proc.stdout[-400:]} {proc.stderr[-400:]}")
    return json.loads((fixture.case / "init.json").read_text(encoding="utf-8"))


class D5Fixture:
    """A real internal v3 publication over a synthetic layout-bearing document."""

    def __init__(self, mad: d3b.Mad, harness: d4.Harness, work: Path, name: str,
                 rows=GROUPED_ROWS, composed=False, layout_kind="grouped",
                 parameterized=False, seed_shipping_layout=False):
        self.mad = mad
        self.harness = harness
        self.parameterized = parameterized
        self.base = d3b.Fixture(mad, work, name, rows=rows, composed=composed,
                                parameterized=parameterized)
        self.case = self.base.case
        self.doc = self.base.doc
        self.home = self.base.home
        self.cache = self.base.cache
        self.name = name
        self.composed = composed
        self.seeded_layout = []
        if composed:
            self._layout_composed()
        elif layout_kind == "grouped":
            self._layout_grouped()
        elif layout_kind == "table":
            self._layout_table()
        saved_layout = {}
        if seed_shipping_layout:
            self.base.refresh()
            seed_out = self.case / "seed-old-layout.json"
            proc = self.base.run(["export", self.doc.name, "--cached", "--format", "json-report",
                                  "--out", seed_out.name, "--json"])
            if proc.returncode != 0:
                raise RuntimeError(f"seed shipping layout export failed: {proc.stdout[-400:]} {proc.stderr[-400:]}")
            for path in derived_files(self.cache):
                saved_layout[path.name] = path.read_bytes()
        d4.clean_cache(self.base)
        self.publish()
        if saved_layout:
            for name_, data in saved_layout.items():
                restored = self.cache / name_
                restored.write_bytes(data)
                self.seeded_layout.append(name_)
        self.receipt = json.loads((self.cache / "generation.json").read_text(encoding="utf-8"))
        self.publication_id = self.receipt["publicationId"]
        self.root_generation = self.receipt["generation"]

    def _layout_grouped(self):
        init = author_layout_for_query(self.base)
        fields = field_map(init)
        if not fields:
            proc = self.base.run(["describe", self.doc.name, "--json"])
            desc = d3b.run_json(proc)
            fields = {f["key"].split(".")[-1].strip('"'): f["key"] for f in desc.get("fields", [])}
        amount = fields.get("amount") or next(v for k, v in fields.items() if "amount" in k)
        ident = fields.get("entry_id") or fields.get("sale_id") or next(
            (v for k, v in fields.items() if "entry_id" in k or "sale_id" in k), amount)
        region = fields.get("region") or next(v for k, v in fields.items() if "region" in k)
        layout = make_grouped_layout(init, amount, ident, region)
        apply_layout_in_place(self.base, layout)

    def _layout_table(self):
        init = author_layout_for_query(self.base)
        apply_layout_in_place(self.base, init)

    def _layout_composed(self):
        # Root and child-node layouts so composed root and node-scoped renders
        # each have an authored layout over their own result entry.
        root_id = self.base.root_query_id
        init = author_layout_for_query(self.base, query=root_id)
        apply_layout_in_place(self.base, init, query=root_id)
        self.query_layouts = {"root": root_id}
        for role in ("inventory", "invoices"):
            query_id = self.base.query_ids_by_name.get(role)
            if query_id is None:
                continue
            child_init = author_layout_for_query(self.base, query=query_id)
            apply_layout_in_place(self.base, child_init, query=query_id)
            self.query_layouts[role] = query_id

    def publish(self, tag="publish", writer=None, args_extra=None):
        if self.parameterized and args_extra is None:
            args_extra = ["--param", "minimum=1"]
        proc, report = d4.run_writer_refresh(self.harness, self.base, tag, writer=writer,
                                             args_extra=args_extra)
        result = d4.first_writer_result(report)
        if proc.returncode != 0 or result.get("outcome") != "committed":
            raise RuntimeError(f"writer refresh failed: rc={proc.returncode} result={result} stderr={proc.stderr[-500:]}")
        self.receipt = json.loads((self.cache / "generation.json").read_text(encoding="utf-8"))
        self.publication_id = self.receipt["publicationId"]
        self.root_generation = self.receipt["generation"]
        self.report = report
        return report

    def document_sha(self):
        return sha256_file(self.doc)

    def reader_spec(self, evidence=None, options=None, binding=None, trusted=None, extra=None):
        if self.parameterized:
            param = self.receipt.get("parameter") or {}
            if binding is None:
                binding = {
                    "parameterDeclarationDigest": param.get("declarationDigest"),
                    "normalizedParameterValues": {"minimum": 1},
                }
            values = binding.get("normalizedParameterValues") or {}
            minimum = values.get("minimum", 1)
            fp = d4.param_value_fingerprint(self.cache, binding.get("parameterDeclarationDigest"),
                                            "minimum", minimum)
            evidence = dict(evidence or {})
            evidence["parameterValueFingerprint"] = fp
        spec = d4.reader_spec(self.doc, evidence=evidence, options=options, binding=binding,
                              trusted=trusted)
        if extra:
            spec.update(extra)
        return spec

    def run_render(self, render=None, spec=None, tag="render", env_extra=None, timeout=300,
                   work_dir=None, keep_provision=False):
        spec = dict(spec or self.reader_spec())
        if not keep_provision:
            spec.pop("provision", None)
        spec["render"] = render or {}
        spec_path = (work_dir or self.case) / f"spec-{tag}.json"
        report_path = (work_dir or self.case) / f"report-{tag}.json"
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        env = self.harness.env(self.home)
        if env_extra:
            env.update(env_extra)
        proc = subprocess.run(
            [str(self.harness.binary), "--spec", str(spec_path), "--report", str(report_path), "--render"],
            cwd=str(self.case), env=env, input="", capture_output=True, text=True, timeout=timeout)
        report = {}
        if report_path.exists():
            try:
                report = json.loads(report_path.read_text(encoding="utf-8"))
            except Exception:
                report = {}
        rendered = report.get("renderMode") or {}
        return proc, rendered, report

    def run_cli(self, args, spec=None, tag="cli", env_extra=None, timeout=300):
        spec = dict(spec or self.reader_spec())
        spec.pop("provision", None)
        spec_path = self.case / f"spec-{tag}.json"
        report_path = self.case / f"report-{tag}.json"
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        env = self.harness.env(self.home)
        if env_extra:
            env.update(env_extra)
        proc = subprocess.run(
            [str(self.harness.binary), "--spec", str(spec_path), "--report", str(report_path), "--", *args],
            cwd=str(self.case), env=env, input="", capture_output=True, text=True, timeout=timeout)
        report = {}
        if report_path.exists():
            try:
                report = json.loads(report_path.read_text(encoding="utf-8"))
            except Exception:
                report = {}
        return proc, report


def page_texts(render_record, page_index=None):
    out = []
    for page in render_record.get("pages") or []:
        if page_index is not None and page.get("index") != page_index:
            continue
        for section in page.get("sections", []):
            for row in section.get("rows", []):
                for line in row:
                    out.append(line.get("text"))
    return out


def all_texts(render_record):
    return page_texts(render_record, None)


def amount_values(texts):
    vals = []
    for t in texts:
        if not isinstance(t, str):
            continue
        try:
            if "." in t and t.replace(".", "", 1).lstrip("-").isdigit():
                vals.append(Decimal(t))
        except Exception:
            pass
    return vals


def row_file_for(cache: Path, receipt: dict):
    return cache / receipt["rowFile"]


def patch_real_cell(row_path: Path, old_value, new_value):
    """Same-length in-place patch of one authoritative numeric cell.

    v3 exact decimal row storage keeps canonical decimal text; shipping v1/v2
    NUMERIC cells are SQLite serial-type-7 big-endian IEEE-754 doubles. Both are
    same-length patches that leave schema, row count, generation, map and
    receipt unchanged.
    """
    data = bytearray(row_path.read_bytes())
    if isinstance(old_value, str):
        candidates = [(old_value.encode("utf-8"), new_value.encode("utf-8"))]
    else:
        candidates = [(struct.pack(">d", old_value), struct.pack(">d", new_value)),
                      (struct.pack("<d", old_value), struct.pack("<d", new_value))]
    for needle, replacement in candidates:
        positions = []
        start = 0
        while True:
            found = data.find(needle, start)
            if found < 0:
                break
            positions.append(found)
            start = found + 1
        if len(positions) == 1:
            data[positions[0]:positions[0] + len(replacement)] = replacement
            with open(row_path, "r+b") as handle:
                handle.write(data)
            return len(data)
    raise RuntimeError(f"expected one matching cell for {old_value!r} in evidence row file")


# ---------------------------------------------------------------------------
# A. Establish the failure and the positive control
# ---------------------------------------------------------------------------

def section_positive_and_mutation(mad: d3b.Mad, harness: d4.Harness, work: Path):
    f = D5Fixture(mad, harness, work, "A-grouped")
    trace = f.case / "trace-render.tsv"
    trace.write_text("", encoding="utf-8")
    spec0 = f.reader_spec(extra={"layoutTrace": str(trace)})
    # Cold render through the shared layout cache (no preview override).
    proc, rec, report = f.run_render(render={"layoutTrace": str(trace)}, spec=spec0, tag="cold")
    check("A cold verified render succeeds with a fresh whole-entry verification",
          proc.returncode == 0 and rec.get("ok") is True and rec.get("error") is None
          and rec.get("formatterError") is None and rec.get("pageError") is None,
          {"rc": proc.returncode, "render": {k: rec.get(k) for k in ("ok", "error", "formatterError", "pageError")},
           "stderr": proc.stderr[:500]})
    check("A cold render built the layout once and recorded a content-verified V2 identity",
          rec.get("layoutTrace") and any(t.startswith("build ") for t in rec.get("layoutTrace"))
          and rec.get("binding", {}).get("verificationClass") == "content-verified"
          and len(rec.get("binding", {}).get("consumedEntries") or []) == 1
          and rec["binding"]["consumedEntries"][0]["queryIdentifier"] == "0"
          and rec["binding"]["consumedEntries"][0]["verificationClass"] == "content-verified",
          {"trace": rec.get("layoutTrace"), "binding": rec.get("binding")})
    digest0 = rec.get("layoutDigest")
    check("A cold render output matches independent group/page/report totals",
          rec.get("pageCount") == 4
          and all(f"{v:.2f}" in all_texts(rec) for v in (GROUPED_TOTAL, *GROUPED_GROUP_TOTALS.values(),
                                                        *GROUPED_PAGE_TOTALS))
          and "30.37" in all_texts(rec) and "2001" in all_texts(rec),
          {"pages": rec.get("pageCount"), "texts": all_texts(rec)})
    layout_state = layout_file_state(f.cache)
    check("A cold render published two content-verified layout namespaces", len(layout_state) == 2, layout_state)
    check("A cold render leaves authoritative receipt/map/rows unchanged",
          sha256_file(f.cache / "generation.json") == sha256_file(f.cache / "generation.json")
          and sha256_file(row_file_for(f.cache, f.receipt)) == f.receipt["integrity"]["rowFileSha256"]
          and sha256_file(f.cache / f.receipt["columnMapFile"]) == f.receipt["integrity"]["columnMapSha256"],
          "document hashes")

    # Warm reuse in a new process: same identity, layout hit, fresh verification.
    trace.write_text("", encoding="utf-8")
    proc, rec_warm, report = f.run_render(render={"layoutTrace": str(trace)}, spec=spec0, tag="warm")
    check("A warm verified render in a new process reuses the healthy layout",
          proc.returncode == 0 and rec_warm.get("ok") is True
          and rec_warm.get("layoutDigest") == digest0
          and rec_warm.get("layoutTrace") == [f"hit {digest0}"],
          {"rc": proc.returncode, "digest": rec_warm.get("layoutDigest"),
           "trace": rec_warm.get("layoutTrace"), "ok": rec_warm.get("ok")})
    check("A warm hit still performs fresh whole-entry verification once (no stale epoch trust)",
          (rec_warm.get("binding", {}).get("consumeView", {}).get("rowBytesHashedDuringObservation") or 0)
          >= f.receipt["integrity"]["rowFileBytes"]
          and (rec_warm.get("binding", {}).get("consumeView", {}).get("rowBytesHashedDuringObservation") or 0)
          <= f.receipt["integrity"]["rowFileBytes"] * 4,
          rec_warm.get("binding", {}).get("consumeView"))
    check("A warm verified render output matches the independent expected totals",
          rec_warm.get("pageCount") == 4 and all_texts(rec_warm) == all_texts(rec)
          and "1155.36" in all_texts(rec_warm) and "30.37" in all_texts(rec_warm),
          {"pages": rec_warm.get("pageCount"), "texts": all_texts(rec_warm)})
    check("A warm render leaves the derived layout files unchanged (reuse, no rebuild)",
          layout_file_state(f.cache) == layout_state, layout_file_state(f.cache))

    # Mutate authoritative rows in place (same length); schema/count/generation/map/
    # receipt unchanged; healthy layout remains.
    row_path = row_file_for(f.cache, f.receipt)
    receipt_sha = sha256_file(f.cache / "generation.json")
    map_sha = sha256_file(f.cache / f.receipt["columnMapFile"])
    size_before = row_path.stat().st_size
    patch_real_cell(row_path, "30.37", "99.99")
    check("A mutation keeps row length, map and receipt unchanged",
          row_path.stat().st_size == size_before
          and sha256_file(row_path) != f.receipt["integrity"]["rowFileSha256"]
          and sha256_file(f.cache / "generation.json") == receipt_sha
          and sha256_file(f.cache / f.receipt["columnMapFile"]) == map_sha,
          {"size": row_path.stat().st_size, "receipt": sha256_file(f.cache / "generation.json") == receipt_sha})

    # New verified operation refuses even with the healthy warm layout present.
    proc, rec_bad, report = f.run_render(render={"pages": "none",
                                                 "layoutTrace": str(trace)}, spec=spec0, tag="damaged")
    err = rec_bad.get("error") or rec_bad.get("formatterError") or rec_bad.get("pageError")
    check("A damaged authoritative result refuses a new verified render despite the healthy layout",
          rec_bad.get("ok") is False and err is not None
          and any(tok in json.dumps(err) for tok in ("content_digest_mismatch", "digest", "structural_damage",
                                                      "MADVerifiedResultErrorDomain"))
          and "99.99" not in all_texts(rec_bad) and rec_bad.get("pageCount") in (None, 0),
          {"render": {k: rec_bad.get(k) for k in ("ok", "error", "formatterError", "pageError", "stage")}})
    check("A refusal does not rebuild or damage the healthy layout namespace",
          layout_file_state(f.cache) == layout_state, layout_file_state(f.cache))
    check("A refusal does not fall back to unbound/session reads (no pages rendered)",
          rec_bad.get("pages") in (None, [], [])
          and "99.99" not in all_texts(rec_bad),
          rec_bad.get("pages"))

    # Restore valid rows: the same layout identity works again (warm hit).
    patch_real_cell(row_path, "99.99", "30.37")
    trace.write_text("", encoding="utf-8")
    proc, rec_restored, report = f.run_render(render={"layoutTrace": str(trace)}, spec=spec0, tag="restored")
    check("A restored intact row data reuses the original layout identity with correct output",
          proc.returncode == 0 and rec_restored.get("ok") is True
          and rec_restored.get("layoutDigest") == digest0
          and rec_restored.get("layoutTrace") == [f"hit {digest0}"]
          and "1155.36" in all_texts(rec_restored) and "30.37" in all_texts(rec_restored)
          and "99.99" not in all_texts(rec_restored),
          {"rc": proc.returncode, "trace": rec_restored.get("layoutTrace"), "digest": rec_restored.get("layoutDigest")})


def _render_error_blob(rec):
    return json.dumps({k: rec.get(k) for k in
                       ("error", "formatterError", "pageError", "verifiedRenderFailure", "exception")})


def _refused_without_output(rec, tokens):
    err = _render_error_blob(rec)
    return (rec.get("ok") is False
            and any(tok in err for tok in tokens)
            and rec.get("pageCount") in (None, 0)
            and rec.get("pages") in (None, [])
            and "2001" not in all_texts(rec) and "1155.36" not in all_texts(rec))


# ---------------------------------------------------------------------------
# A4. Authoritative damage states and non-downgrade
# ---------------------------------------------------------------------------

def section_damage_states(mad: d3b.Mad, harness: d4.Harness, work: Path):
    f = D5Fixture(mad, harness, work, "A4-grouped")
    trace = f.case / "trace-a4.tsv"
    trace.write_text("", encoding="utf-8")
    spec = f.reader_spec(extra={"layoutTrace": str(trace)})
    proc, base, _ = f.run_render(render={"layoutTrace": str(trace)}, spec=spec, tag="base")
    check("A4 baseline cold render and build",
          proc.returncode == 0 and base.get("ok") is True
          and base.get("pageCount") == 4 and "1155.36" in all_texts(base),
          {"rc": proc.returncode, "base": base.get("error")})
    digest0 = base.get("layoutDigest")
    layout_state = layout_file_state(f.cache)
    receipt_state = sha256_file(f.cache / "generation.json")

    # Coordinated retained map damage (same length; receipt/rows unchanged).
    map_path = f.cache / f.receipt["columnMapFile"]
    orig_map = map_path.read_bytes()
    damaged_map = bytearray(orig_map)
    damaged_map[len(damaged_map) // 2] ^= 0x5A
    map_path.write_bytes(damaged_map)
    trace.write_text("", encoding="utf-8")
    proc, rec_map, _ = f.run_render(render={"pages": "none", "layoutTrace": str(trace)}, spec=spec, tag="map")
    check("A4 damaged retained map refuses before layout reuse or fallback",
          proc.returncode != 0 and _refused_without_output(
              rec_map, ("content_digest_mismatch", "column_map", "structural_damage", "digest", "map"))
          and "build " not in "\n".join(rec_map.get("layoutTrace") or [])
          and layout_file_state(f.cache) == layout_state
          and sha256_file(f.cache / "generation.json") == receipt_state,
          {"rc": proc.returncode, "rec": {k: rec_map.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")},
           "trace": rec_map.get("layoutTrace")})
    map_path.write_bytes(orig_map)

    # Same-size substitution of the authoritative row file (replacement, not a
    # cell mutation) leaves generation/map/size unchanged.
    row_path = f.cache / f.receipt["rowFile"]
    orig_row = row_path.read_bytes()
    substitute = bytearray(orig_row)
    substitute[-1] ^= 0x33
    row_path.write_bytes(substitute)
    trace.write_text("", encoding="utf-8")
    proc, rec_sub, _ = f.run_render(render={"pages": "none", "layoutTrace": str(trace)}, spec=spec, tag="substitute")
    check("A4 same-size row substitute refuses as confirmed invalid without downgrade",
          proc.returncode != 0 and _refused_without_output(
              rec_sub, ("content_digest_mismatch", "row_file", "digest", "structural_damage"))
          and layout_file_state(f.cache) == layout_state,
          {"rc": proc.returncode, "rec": {k: rec_sub.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")}})
    row_path.write_bytes(orig_row)

    # Missing file state: remove a composed child node row file and render that node.
    cf = D5Fixture(mad, harness, work, "A4-composed", composed=True)
    child_qid = str(cf.query_layouts["inventory"])
    child_spec = cf.reader_spec(extra={"layoutTrace": str(cf.case / "trace-child.tsv")})
    trace_c = cf.case / "trace-child.tsv"
    trace_c.write_text("", encoding="utf-8")
    proc, child_ok, _ = cf.run_render(render={"queryIdentifier": child_qid, "layoutTrace": str(trace_c)},
                                      spec=child_spec, tag="child-ok")
    check("A4 composed child node renders from its own content-verified entry",
          proc.returncode == 0 and child_ok.get("ok") is True
          and child_ok.get("binding", {}).get("queryIdentifier") == child_qid
          and len(child_ok.get("binding", {}).get("consumedEntries") or []) == 1
          and child_ok["binding"]["consumedEntries"][0]["queryIdentifier"] == child_qid
          and child_ok.get("pageCount", 0) >= 1 and any(t for t in all_texts(child_ok)),
          {"rc": proc.returncode, "rec": {k: child_ok.get(k) for k in ("ok", "error", "formatterError", "pageError", "pageCount")},
           "binding": child_ok.get("binding")})
    child_entry = cf.receipt["nodes"][child_qid]
    child_row = cf.cache / child_entry["rowFile"]
    saved_child_row = child_row.read_bytes()
    child_row.unlink()
    trace_c.write_text("", encoding="utf-8")
    proc, child_missing, _ = cf.run_render(render={"queryIdentifier": child_qid, "pages": "none", "layoutTrace": str(trace_c)},
                                           spec=child_spec, tag="child-missing")
    check("A4 removed child node file refuses as unavailable without session fallback",
          proc.returncode != 0 and child_missing.get("ok") is False
          and any(tok in _render_error_blob(child_missing)
                  for tok in ("row_file_unavailable", "entry_not_usable", "missing", "unavailable"))
          and child_missing.get("pages") in (None, [])
          and child_missing.get("pageCount") in (None, 0),
          {"rc": proc.returncode, "rec": {k: child_missing.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")}})
    child_row.write_bytes(saved_child_row)

    # Context-incompatible state refuses at open before any rows or pages.
    bad_context = {"keyId": d4.CTX_KEY_A, "binding": d4.CTX_BIND_B, "sourceKey": d4.SOURCE_KEY_A}
    bad_spec = f.reader_spec(trusted=bad_context, extra={"layoutTrace": str(trace)})
    trace.write_text("", encoding="utf-8")
    proc, rec_ctx, _ = f.run_render(render={"pages": "none", "layoutTrace": str(trace)}, spec=bad_spec, tag="context")
    check("A4 context-incompatible trust input refuses with a distinct context reason",
          proc.returncode != 0 and _refused_without_output(
              rec_ctx, ("context_incompatible", "context_binding_mismatch", "context"))
          and layout_file_state(f.cache) == layout_state,
          {"rc": proc.returncode, "rec": {k: rec_ctx.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")}})

    # Cancellation during layout build: sticky failure, no pages, no completed
    # partial layout; a clean retry rebuilds the same identity with correct totals.
    for layout_path in derived_files(f.cache):
        layout_path.unlink()
    trace.write_text("", encoding="utf-8")
    proc, rec_cancel, _ = f.run_render(render={"layoutTrace": str(trace), "cancelAfterRows": 2},
                                       spec=spec, tag="cancel")
    cancel_blob = _render_error_blob(rec_cancel).lower()
    cancel_err = rec_cancel.get("formatterError") or {}
    cancel_identified = (any(tok in cancel_blob for tok in ("cancel", "user_cancelled", "operationcancelled"))
                         or (cancel_err.get("domain") == "MADReportExport" and cancel_err.get("code") == 11))
    check("A4 cancellation during layout build refuses with no pages and no corrupted output",
          proc.returncode != 0 and rec_cancel.get("ok") is False
          and cancel_identified
          and rec_cancel.get("pages") in (None, [])
          and rec_cancel.get("pageCount") in (None, 0)
          and "1155.36" not in all_texts(rec_cancel),
          {"rc": proc.returncode, "rec": {k: rec_cancel.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")}})
    trace.write_text("", encoding="utf-8")
    proc, rec_retry, _ = f.run_render(render={"layoutTrace": str(trace)}, spec=spec, tag="cancel-retry")
    check("A4 clean retry after cancellation rebuilds the same layout identity with correct totals",
          proc.returncode == 0 and rec_retry.get("ok") is True
          and rec_retry.get("layoutDigest") == digest0
          and any(t.startswith("build ") for t in rec_retry.get("layoutTrace") or [])
          and "1155.36" in all_texts(rec_retry) and rec_retry.get("pageCount") == 4,
          {"rc": proc.returncode, "trace": rec_retry.get("layoutTrace"), "ok": rec_retry.get("ok")})


def update_ledger_amount(f: D5Fixture, entry_id: int, amount: str):
    con = sqlite3.connect(f.case / "ledger.sqlite3")
    con.execute("UPDATE ledger SET amount = ? WHERE entry_id = ?", (amount, entry_id))
    con.commit()
    con.close()


def update_inventory_amount(f: D5Fixture, amount_id: int, amount: int):
    con = sqlite3.connect(f.case / "inventory.sqlite3")
    con.execute("UPDATE amounts SET amount = ? WHERE id = ?", (amount, amount_id))
    con.commit()
    con.close()


def render_trace(f: D5Fixture, spec: dict, tag: str, render=None):
    trace = f.case / f"trace-{tag}.tsv"
    trace.write_text("", encoding="utf-8")
    spec_t = dict(spec)
    render_t = dict(render or {})
    render_t["layoutTrace"] = str(trace)
    proc, rec, report = f.run_render(render=render_t, spec=spec_t, tag=tag)
    return proc, rec, report, rec.get("layoutTrace") or []


def refresh_trace_values(rec):
    """Return fresh verification byte counts and handle totals for a render record."""
    binding = rec.get("binding") or {}
    view = binding.get("consumeView") or {}
    after_bind = rec.get("handleTotalsAfterBind") or {}
    before_close = rec.get("handleBeforeClose") or {}
    after_close = rec.get("handleAfterClose") or {}
    return view, after_bind, before_close, after_close


# ---------------------------------------------------------------------------
# B. Identity, ownership and page correctness
# ---------------------------------------------------------------------------

def section_identity_and_ownership(mad: d3b.Mad, harness: d4.Harness, work: Path):
    # B1: composed fixture with distinguishable root and child values.
    cf = D5Fixture(mad, harness, work, "B1-composed", composed=True)
    child_qid = str(cf.query_layouts["inventory"])
    root_spec = cf.reader_spec()
    proc, root0, _, trace0 = render_trace(cf, root_spec, "root0")
    proc_c, child0, _, trace_c0 = render_trace(cf, root_spec, "child0",
                                               render={"queryIdentifier": child_qid})
    child_texts0 = all_texts(child0)
    root_texts0 = all_texts(root0)
    check("B1 composed root renders content-verified values from its root entry only",
          proc.returncode == 0 and root0.get("ok") is True
          and root0.get("binding", {}).get("queryIdentifier") == "0"
          and [e.get("queryIdentifier") for e in root0.get("binding", {}).get("consumedEntries") or []] == ["0"]
          and any(tok in root_texts0 for tok in ("100.00", "1234.56"))
          and any(t.startswith("build ") for t in trace0),
          {"rc": proc.returncode, "binding": root0.get("binding"), "texts": root_texts0[:30]})
    check("B1 composed child node renders from its own consumed entry with a distinct identity",
          proc_c.returncode == 0 and child0.get("ok") is True
          and child0.get("binding", {}).get("queryIdentifier") == child_qid
          and [e.get("queryIdentifier") for e in child0.get("binding", {}).get("consumedEntries") or []] == [child_qid]
          and child0.get("layoutDigest") != root0.get("layoutDigest")
          and ("5" in child_texts0 or "10" in child_texts0)
          and any(t.startswith("build ") for t in trace_c0),
          {"rc": proc_c.returncode, "binding": child0.get("binding"),
           "texts": child_texts0[:30], "rootDigest": root0.get("layoutDigest")})
    root_digest0 = root0.get("layoutDigest")
    child_digest0 = child0.get("layoutDigest")
    child_generation0 = child0.get("binding", {}).get("generation")
    # Warm child hit in a new process.
    proc_cw, child0w, _, trace_cw = render_trace(cf, root_spec, "child0w",
                                                 render={"queryIdentifier": child_qid})
    check("B1 warm child node reuses its layout with fresh verification",
          proc_cw.returncode == 0 and child0w.get("ok") is True
          and child0w.get("layoutDigest") == child_digest0
          and trace_cw == [f"hit {child_digest0}"]
          and (child0w.get("binding", {}).get("consumeView", {}).get("rowBytesHashedDuringObservation") or 0)
          >= cf.receipt["nodes"][child_qid]["integrity"]["rowFileBytes"],
          {"trace": trace_cw, "view": child0w.get("binding", {}).get("consumeView")})

    # Change only the consumed child's source content and publish a valid new
    # composition; the child must invalidate, show the new value and never reuse
    # the old child layout.
    update_inventory_amount(cf, 1, 7)
    cf.publish(tag="publish-child-changed")
    proc_new, root_new, _, _ = render_trace(cf, cf.reader_spec(), "root-new")
    proc_cn, child_new, _, trace_cn = render_trace(cf, cf.reader_spec(), "child-new",
                                                   render={"queryIdentifier": child_qid})
    child_texts_new = all_texts(child_new)
    check("B1 changed child content in a new publication invalidates the child layout and value",
          proc_cn.returncode == 0 and child_new.get("ok") is True
          and child_new.get("layoutDigest") != child_digest0
          and child_new.get("binding", {}).get("generation") != child_generation0
          and ("7" in child_texts_new or "7" in " ".join(child_texts_new))
          and "5" not in child_texts_new
          and any(t.startswith("build ") for t in trace_cn),
          {"rc": proc_cn.returncode, "digest": child_new.get("layoutDigest"),
           "texts": child_texts_new[:30], "trace": trace_cn})
    check("B1 composed root renders the new publication independently",
          proc_new.returncode == 0 and root_new.get("ok") is True
          and root_new.get("layoutDigest") != root_digest0,
          {"rc": proc_new.returncode, "digest": root_new.get("layoutDigest")})
    # Damage only the child's existing bytes: child refuses; root-only render stays valid.
    child_entry = cf.receipt["nodes"][child_qid]
    child_row = cf.cache / child_entry["rowFile"]
    saved_child_row = child_row.read_bytes()
    child_row.write_bytes(saved_child_row[:-1] + bytes([saved_child_row[-1] ^ 0x22]))
    proc_cd, child_damaged, _, _ = render_trace(cf, cf.reader_spec(), "child-damaged",
                                                render={"queryIdentifier": child_qid, "pages": "none"})
    check("B1 damaged child node refuses with its existing layout healthy",
          proc_cd.returncode != 0 and child_damaged.get("ok") is False
          and any(tok in _render_error_blob(child_damaged)
                  for tok in ("content_digest_mismatch", "row_file", "digest"))
          and child_damaged.get("pages") in (None, [])
          and child_damaged.get("pageCount") in (None, 0)
          and "7" not in all_texts(child_damaged),
          {"rc": proc_cd.returncode, "rec": {k: child_damaged.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure")}})
    proc_rd, root_damaged_child, _, _ = render_trace(cf, cf.reader_spec(), "root-damaged-child")
    check("B1 root-only render does not consume the damaged child node file",
          proc_rd.returncode == 0 and root_damaged_child.get("ok") is True
          and root_damaged_child.get("binding", {}).get("queryIdentifier") == "0"
          and [e.get("queryIdentifier") for e in root_damaged_child.get("binding", {}).get("consumedEntries") or []] == ["0"]
          and len(root_damaged_child.get("pages") or []) >= 1,
          {"rc": proc_rd.returncode, "binding": root_damaged_child.get("binding")})
    child_row.write_bytes(saved_child_row)

    # One-query-per-binding: a binding for one entry must refuse a render scoped
    # to a different role instead of reading another independent entry.
    proc_mr, rec_mr, _, _ = render_trace(cf, cf.reader_spec(), "mixed-role-root-binding-child-render",
                                         render={"queryIdentifier": child_qid,
                                                 "bindingQueryIdentifier": "0", "pages": "none"})
    proc_mr2, rec_mr2, _, _ = render_trace(cf, cf.reader_spec(), "mixed-role-child-binding-root-render",
                                           render={"queryIdentifier": "0",
                                                   "bindingQueryIdentifier": child_qid, "pages": "none"})
    check("B1 a binding for one entry refuses a render scoped to another role",
          proc_mr.returncode != 0 and rec_mr.get("ok") is False
          and rec_mr.get("pages") in (None, []) and rec_mr.get("pageCount") in (None, 0)
          and "render_dependency_mismatch" in _render_error_blob(rec_mr)
          and proc_mr2.returncode != 0 and rec_mr2.get("ok") is False
          and rec_mr2.get("pages") in (None, []) and rec_mr2.get("pageCount") in (None, 0)
          and "render_dependency_mismatch" in _render_error_blob(rec_mr2),
          {"rootBindingChildRender": {k: rec_mr.get(k) for k in ("ok", "error", "formatterError", "pageError", "binding")},
           "childBindingRootRender": {k: rec_mr2.get(k) for k in ("ok", "error", "formatterError", "pageError", "binding")}})

    # B2: warm reuse with later-page dependencies and whole-entry verification.
    f = D5Fixture(mad, harness, work, "B2-grouped")
    spec = f.reader_spec()
    proc_p0, rec_p0, _, trace_p0 = render_trace(f, spec, "page0", render={"pages": [0]})
    check("B2 cold render of only page 0 builds the complete layout identity",
          proc_p0.returncode == 0 and rec_p0.get("ok") is True
          and rec_p0.get("pageCount") == 4 and rec_p0.get("pagesRequested") == [0]
          and "240.62" in all_texts(rec_p0) and any(t.startswith("build ") for t in trace_p0),
          {"rc": proc_p0.returncode, "pages": rec_p0.get("pagesRequested"),
           "texts": all_texts(rec_p0)[:20], "trace": trace_p0})
    digest = rec_p0.get("layoutDigest")
    proc_p3, rec_p3, _, trace_p3 = render_trace(f, spec, "page3-warm", render={"pages": [3]})
    view3 = rec_p3.get("binding", {}).get("consumeView", {})
    check("B2 warm process rendering only the last page hits the layout and fully verifies the entry",
          proc_p3.returncode == 0 and rec_p3.get("ok") is True
          and rec_p3.get("layoutDigest") == digest
          and trace_p3 == [f"hit {digest}"]
          and rec_p3.get("pagesRequested") == [3]
          and "74.13" in all_texts(rec_p3) and "74.13" not in all_texts(rec_p0)
          and (view3.get("rowBytesHashedDuringObservation") or 0) >= f.receipt["integrity"]["rowFileBytes"],
          {"rc": proc_p3.returncode, "trace": trace_p3, "texts": all_texts(rec_p3)[:20],
           "view": view3})
    proc_fl, rec_fl, _, trace_fl = render_trace(f, spec, "firstlast-warm", render={"pages": "firstlast"})
    check("B2 later/random page access has ordering-independent identity and fresh verification",
          proc_fl.returncode == 0 and rec_fl.get("ok") is True
          and rec_fl.get("layoutDigest") == digest
          and trace_fl == [f"hit {digest}"]
          and sorted(rec_fl.get("pagesRequested") or []) == [0, 3]
          and "30.37" in all_texts(rec_fl) and "74.13" in all_texts(rec_fl),
          {"rc": proc_fl.returncode, "trace": trace_fl, "pages": rec_fl.get("pagesRequested")})
    # Mutate a row shown on page 0, then request only page 3: the late-page
    # request must still refuse rather than trust the previous layout/verification.
    row_path = f.cache / f.receipt["rowFile"]
    orig_row = row_path.read_bytes()
    patch_real_cell(row_path, "30.37", "99.99")
    proc_late, rec_late, _, _ = render_trace(f, spec, "late-damaged", render={"pages": [3]})
    check("B2 a late-page-only request cannot skip verification of a damaged entry",
          proc_late.returncode != 0 and rec_late.get("ok") is False
          and rec_late.get("pages") in (None, [])
          and "74.13" not in all_texts(rec_late)
          and any(tok in _render_error_blob(rec_late)
                  for tok in ("content_digest_mismatch", "digest", "structural_damage")),
          {"rc": proc_late.returncode, "rec": {k: rec_late.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure")}})
    row_path.write_bytes(orig_row)

    # B3: effective inputs individually change identity and repeat for hits.
    b3 = D5Fixture(mad, harness, work, "B3-inputs")
    bspec = b3.reader_spec()
    _, base_rec, _, _ = render_trace(b3, bspec, "base")
    digest0 = base_rec.get("layoutDigest")
    check("B3 baseline layout identity exists", base_rec.get("ok") is True and bool(digest0), base_rec.get("error"))

    def expect_input_miss_and_hit(label, render_spec, expected_distinct=True, reference=digest0):
        proc1, rec1, _, trace1 = render_trace(b3, bspec, label + "-1", render=render_spec)
        proc2, rec2, _, trace2 = render_trace(b3, bspec, label + "-2", render=render_spec)
        d1 = rec1.get("layoutDigest")
        same_build = proc1.returncode == 0 and rec1.get("ok") is True and any(t.startswith("build ") for t in trace1)
        hit = proc2.returncode == 0 and rec2.get("ok") is True and trace2 == [f"hit {d1}"]
        distinct = (d1 != reference) if expected_distinct else (d1 == reference)
        check(f"B3 {label} changes the layout identity on first use and repeats as a hit",
              same_build and hit and distinct,
              {"first": trace1, "second": trace2, "digest": d1, "reference": reference,
               "firstOk": rec1.get("ok"), "secondOk": rec2.get("ok"),
               "error": rec1.get("error") or rec1.get("formatterError")})
        return d1

    d_pages = expect_input_miss_and_hit("pageSize", {"pageSize": [500, 700]})
    d_margins = expect_input_miss_and_hit("margins", {"margins": [10, 10, 10, 10]})
    d_options = expect_input_miss_and_hit("formatterOptions", {"formatterOptions": 1})
    d_font = expect_input_miss_and_hit("unsaved-font", {"mutateDefinition": "font"})
    d_geometry = expect_input_miss_and_hit("unsaved-geometry", {"mutateDefinition": "geometry", "geometryHeight": 8.0})
    d_locale = expect_input_miss_and_hit("unsaved-locale", {"mutateDefinition": "locale"})
    check("B3 distinct effective inputs produce distinct layout identities",
          len({digest0, d_pages, d_margins, d_options, d_font, d_geometry, d_locale}) == 7,
          {"digests": [digest0, d_pages, d_margins, d_options, d_font, d_geometry, d_locale]})
    proc_orig, rec_orig, _, trace_orig = render_trace(b3, bspec, "original-again")
    check("B3 unchanged original inputs still hit their original identity",
          proc_orig.returncode == 0 and rec_orig.get("ok") is True
          and rec_orig.get("layoutDigest") == digest0 and trace_orig == [f"hit {digest0}"],
          {"trace": trace_orig, "digest": rec_orig.get("layoutDigest")})

    # Bound execution input (parameterized publication): matching input hits;
    # a different bound input refuses without using the stale publication.
    try:
        pf = D5Fixture(mad, harness, work, "B3-param", layout_kind="table", parameterized=True)
        pp = pf.reader_spec()
        proc_p1, rec_p1, _, trace_p1 = render_trace(pf, pp, "param-ok-1")
        proc_p2, rec_p2, _, trace_p2 = render_trace(pf, pp, "param-ok-2")
        decl = pf.receipt.get("parameter", {}).get("declarationDigest")
        bad_binding = {"parameterDeclarationDigest": decl,
                       "normalizedParameterValues": {"minimum": 2}}
        bad_spec = pf.reader_spec(binding=bad_binding)
        trace_bad = pf.case / "trace-param-bad.tsv"
        trace_bad.write_text("", encoding="utf-8")
        proc_bad, rec_bad, _ = pf.run_render(render={"layoutTrace": str(trace_bad)}, spec=bad_spec,
                                             tag="param-bad")
        check("B3 bound execution input publishes, repeats as a hit, and a mismatched input refuses",
              proc_p1.returncode == 0 and rec_p1.get("ok") is True
              and proc_p2.returncode == 0 and rec_p2.get("ok") is True
              and rec_p2.get("layoutDigest") == rec_p1.get("layoutDigest")
              and trace_p2 == [f"hit {rec_p1.get('layoutDigest')}"]
              and proc_bad.returncode != 0 and rec_bad.get("ok") is False
              and rec_bad.get("pages") in (None, [])
              and any(tok in _render_error_blob(rec_bad)
                      for tok in ("parameter_mismatch", "parameter", "context_incompatible", "inconsistent_metadata")),
              {"p1": rec_p1.get("ok"), "p2": rec_p2.get("ok"), "traces": [trace_p1, trace_p2],
               "bad": {k: rec_bad.get(k) for k in ("ok", "error", "formatterError", "binding")},
               "badSpecError": proc_bad.stderr[:400]})
    except Exception as exc:
        check("B3 parameterized fixture setup", False, repr(exc))

    # Column contract mismatch: a publication whose retained column contract
    # disagrees with the document declaration is refused structurally.
    try:
        bf = d3b.Fixture(mad, work, "B3-contract")
        d4.clean_cache(bf)
        pub = bf.build_publication("wrong_schema_digest",
                                   options_overrides={"verificationDepth": "content-verified"})
        spec_data = json.loads(Path(pub["spec"]).read_text(encoding="utf-8"))
        proc_bad, rec_bad, _ = run_generic_render(
            harness, bf.case, bf.home, spec_data, {"pages": "none"}, "contract-wrong", keep_provision=True)
        check("B3 mismatched column contract refuses before pages or layout reuse",
              proc_bad.returncode != 0 and rec_bad.get("ok") is False
              and any(tok in _render_error_blob(rec_bad)
                      for tok in ("column_contract", "structural_damage", "column", "column_map"))
              and rec_bad.get("pages") in (None, [])
              and rec_bad.get("pageCount") in (None, 0),
              {"rc": proc_bad.returncode, "rec": {k: rec_bad.get(k) for k in ("ok", "error", "formatterError", "pageError", "verifiedRenderFailure", "stage")}})
    except Exception as exc:
        check("B3 column contract fixture setup", False, repr(exc))

    # B4: trust boundaries, seeded old/unbound identities, preview cleanup and
    # ordinary v1/v2 behavior.
    seeded = D5Fixture(mad, harness, work, "B4-boundaries")
    spec_s = seeded.reader_spec()
    proc_u0, rec_u0, _, tv_u0 = render_trace(seeded, spec_s, "unbound-first", render={"unbound": True})
    unbound_digest = rec_u0.get("layoutDigest")
    check("B4 unbound/session render builds its own identity before any verified operation",
          proc_u0.returncode == 0 and rec_u0.get("ok") is True and rec_u0.get("unbound") is True
          and any(t.startswith("build ") for t in tv_u0),
          {"rc": proc_u0.returncode, "trace": tv_u0, "digest": unbound_digest})
    seeded_old = {}
    for path in derived_files(seeded.cache):
        if "_v2_" not in path.name:
            continue
        head, tail = path.name.split("_v2_", 1)
        old_name = head + "_v2_" + ("0" * 64) + ".madac"
        old_path = seeded.cache / old_name
        old_path.write_bytes(path.read_bytes())
        seeded_old[old_name] = sha256_file(old_path)
    seeded_unbound = {p.name: sha256_file(p) for p in derived_files(seeded.cache)
                      if p.name not in seeded_old}
    check("B4 seeded old-identity records and unbound layout files exist",
          len(seeded_old) >= 2 and len(seeded_unbound) >= 2,
          {"old": list(seeded_old), "unbound": list(seeded_unbound)})
    proc_v, rec_v, _, tv = render_trace(seeded, spec_s, "verified")
    check("B4 verified render ignores seeded old/unbound layouts and builds a content-verified V2 identity",
          proc_v.returncode == 0 and rec_v.get("ok") is True
          and rec_v.get("binding", {}).get("verificationClass") == "content-verified"
          and any(t.startswith("build ") for t in tv)
          and not any(t.startswith("hit ") for t in tv)
          and rec_v.get("layoutDigest") != unbound_digest,
          {"rc": proc_v.returncode, "trace": tv, "digest": rec_v.get("layoutDigest"),
           "unboundDigest": unbound_digest})
    check("B4 seeded old/unbound layout files are preserved unchanged",
          all((seeded.cache / n).exists() and sha256_file(seeded.cache / n) == digest
              for n, digest in {**seeded_old, **seeded_unbound}.items()),
          {"old": seeded_old, "unbound": seeded_unbound})
    verified_digest = rec_v.get("layoutDigest")
    proc_v2, rec_v2, _, tv2 = render_trace(seeded, spec_s, "verified-again")
    proc_u2, rec_u2, _, tv_u2 = render_trace(seeded, spec_s, "unbound-again", render={"unbound": True})
    check("B4 verified and unbound operations remain isolated across repeated use",
          proc_v2.returncode == 0 and rec_v2.get("ok") is True
          and rec_v2.get("layoutDigest") == verified_digest
          and tv2 == [f"hit {verified_digest}"]
          and proc_u2.returncode == 0 and rec_u2.get("ok") is True
          and rec_u2.get("layoutDigest") == unbound_digest
          and tv_u2 == [f"hit {unbound_digest}"],
          {"verifiedTrace": tv2, "unboundTrace": tv_u2})
    auth_before_preview = {
        "receipt": sha256_file(seeded.cache / "generation.json"),
        "row": sha256_file(seeded.cache / seeded.receipt["rowFile"]),
        "map": sha256_file(seeded.cache / seeded.receipt["columnMapFile"]),
    }
    layout_before_preview = layout_file_state(seeded.cache)
    proc_pv, rec_pv, _, _ = render_trace(seeded, spec_s, "preview", render={"preview": True})
    check("B4 preview cleanup leaves the persistent publication and shared layout intact",
          rec_pv.get("ok") is True and rec_pv.get("preview") is True
          and rec_pv.get("pageCount") == 4 and "1155.36" in all_texts(rec_pv)
          and auth_before_preview == {
              "receipt": sha256_file(seeded.cache / "generation.json"),
              "row": sha256_file(seeded.cache / seeded.receipt["rowFile"]),
              "map": sha256_file(seeded.cache / seeded.receipt["columnMapFile"]),
          }
          and layout_file_state(seeded.cache) == layout_before_preview
          and (rec_pv.get("handleAfterClose") or {}).get("isClosed") is True,
          {"rc": proc_pv.returncode, "rec": {k: rec_pv.get(k) for k in ("ok", "error", "formatterError", "pageError")},
           "layoutsSame": layout_file_state(seeded.cache) == layout_before_preview,
           "pages": rec_pv.get("pageCount"), "texts": all_texts(rec_pv)[:20]})
    ordinary = d3b.Fixture(mad, work, "B4-ordinary")
    out = ordinary.case / "ordinary-html.html"
    proc_ord = ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "html", "--out", out.name])
    check("B4 ordinary v1/v2 document rendering keeps shipping behavior",
          proc_ord.returncode == 0 and out.is_file() and out.stat().st_size > 0,
          {"rc": proc_ord.returncode, "stdout": proc_ord.stdout[-300:], "stderr": proc_ord.stderr[-300:]})

    # B5: concurrent refresh/prune/path replacement while a verified operation is paused.
    b5 = D5Fixture(mad, harness, work, "B5-concurrent")
    spec_a = b5.reader_spec()
    ready = b5.case / "paused.ready"
    go = b5.case / "paused.go"
    report_a = b5.case / "report-A.json"
    spec_paused = dict(spec_a)
    spec_paused.pop("provision", None)
    spec_paused["render"] = {"barrierAfterBind": {"ready": str(ready), "go": str(go), "timeout": 60},
                             "pages": "all"}
    spec_path_a = b5.case / "spec-A.json"
    spec_path_a.write_text(json.dumps(spec_paused), encoding="utf-8")
    env_a = harness.env(b5.home)
    proc_a = subprocess.Popen([str(harness.binary), "--spec", str(spec_path_a), "--report", str(report_a), "--render"],
                              cwd=str(b5.case), env=env_a, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    deadline = time.time() + 30
    while not ready.exists() and time.time() < deadline and proc_a.poll() is None:
        time.sleep(0.02)
    paused_ok = ready.exists()
    old_receipt = dict(b5.receipt)
    old_row_path = b5.cache / old_receipt["rowFile"]
    old_map_path = b5.cache / old_receipt["columnMapFile"]
    old_row_bytes = old_row_path.read_bytes() if old_row_path.exists() else None
    old_map_bytes = old_map_path.read_bytes() if old_map_path.exists() else None
    update_ledger_amount(b5, 2001, "55.55")
    b5.publish(tag="publish-B")
    b_new = dict(b5.receipt)
    # Publish B and prune/replace the old A row/map paths while A is paused.
    if old_row_bytes is not None:
        contaminated = bytearray(old_row_bytes)
        pos = bytes(contaminated).find(b"30.37")
        if pos >= 0:
            contaminated[pos:pos + 5] = b"99.99"
        else:
            contaminated[-1] ^= 0x11
        old_row_path.write_bytes(bytes(contaminated))
    if old_map_bytes is not None:
        old_map_path.write_bytes(old_map_bytes)
    go.write_text("go\n", encoding="utf-8")
    try:
        out_a, err_a = proc_a.communicate(timeout=120)
    except subprocess.TimeoutExpired:
        proc_a.kill()
        out_a, err_a = proc_a.communicate()
    rec_a = {}
    if report_a.exists():
        try:
            rec_a = json.loads(report_a.read_text(encoding="utf-8")).get("renderMode") or {}
        except Exception:
            rec_a = {}
    a_texts = "\n".join(str(t) for t in all_texts(rec_a))
    a_clean = ("55.55" not in a_texts and "99.99" not in a_texts and "1180.54" not in a_texts)
    a_success = (rec_a.get("ok") is True and rec_a.get("pageCount") == 4
                 and "1155.36" in a_texts and "30.37" in a_texts)
    a_failed_safely = bool(rec_a.get("ok") is False and rec_a.get("pages") in (None, [])
                           and (rec_a.get("error") or rec_a.get("formatterError") or rec_a.get("pageError") or rec_a.get("verifiedRenderFailure")))
    check("B5 paused operation across publication B/prune/path replacement stays A or fails safely",
          paused_ok and old_receipt["generation"] != b_new["generation"]
          and old_receipt["publicationId"] != b_new["publicationId"]
          and a_clean and (a_success or a_failed_safely),
          {"paused": paused_ok, "rc": proc_a.returncode, "ok": rec_a.get("ok"),
           "a_success": a_success, "a_failed_safely": a_failed_safely,
           "error": {k: rec_a.get(k) for k in ("error", "formatterError", "pageError", "verifiedRenderFailure")},
           "oldRowExists": old_row_path.exists(), "newGen": b_new["generation"]})
    proc_b, rec_b, _, trace_b = render_trace(b5, b5.reader_spec(), "B-new-op")
    b_texts = all_texts(rec_b)
    check("B5 a new operation after B sees B values and never reuses A's layout identity",
          proc_b.returncode == 0 and rec_b.get("ok") is True
          and "55.55" in b_texts and "1180.54" in b_texts and "115.55" in b_texts
          and "265.80" in b_texts and "30.37" not in b_texts and "1155.36" not in b_texts
          and any(t.startswith("build ") for t in trace_b)
          and rec_b.get("binding", {}).get("generation") == b_new["generation"],
          {"rc": proc_b.returncode, "texts": b_texts, "trace": trace_b,
           "error": rec_b.get("error") or rec_b.get("formatterError")})
    # Path replacement between binding validation and use: paused operation
    # continues with its authorized snapshot/table or fails safely.
    proc_a_ok_or_fail = (rec_a.get("ok") is True and rec_a.get("layoutDigest") and "1155.36" in all_texts(rec_a)) \
        or rec_a.get("ok") is False
    check("B5 path replacement between validation and use never yielded mixed/corrupt page values",
          proc_a_ok_or_fail and a_clean,
          {"ok": rec_a.get("ok"), "pages": rec_a.get("pages"), "error": rec_a.get("error")})

    # B6: lifetime reuse in one process across repeated A/B ordinary/composed renders.
    b6a = D5Fixture(mad, harness, work, "B6-ordinary")
    b6c = D5Fixture(mad, harness, work, "B6-composed", composed=True)
    if b6c.home in b6c.cache.parents:
        shared_cache = b6a.home / b6c.cache.relative_to(b6c.home)
        if not shared_cache.exists():
            copy_cache_directory_private(b6c.cache, shared_cache)
    else:
        # GNUstep/Linux resolves its cache root independently of HOME, so both
        # fixture publications already share the process cache root.
        shared_cache = b6c.cache
    trace_o = b6a.case / "trace-ordinary.tsv"
    trace_c = b6c.case / "trace-composed.tsv"
    trace_o.write_text("", encoding="utf-8")
    trace_c.write_text("", encoding="utf-8")
    session_spec = {
        "documents": {
            "ordinary": b6a.reader_spec(extra={"layoutTrace": str(trace_o)}),
            "composed": b6c.reader_spec(extra={"layoutTrace": str(trace_c)}),
        }
    }
    session_spec_path = b6a.case / "session-spec.json"
    session_report = b6a.case / "session-report.json"
    session_spec_path.write_text(json.dumps(session_spec), encoding="utf-8")
    # GNUstep logs to stderr; an undrained pipe deadlocks the session on Windows.
    ses_err_path = b6a.case / "session-stderr.log"
    ses_err = open(ses_err_path, "wb")
    ses = subprocess.Popen([str(harness.binary), "--spec", str(session_spec_path),
                            "--report", str(session_report), "--render-session"],
                           cwd=str(b6a.case), env=harness.env(b6a.home),
                           stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=ses_err,
                           text=True, bufsize=1)
    step_results = []
    sequence = ["ordinary", "composed"] * 4
    try:
        for idx, doc_name in enumerate(sequence):
            req = {"cmd": "render", "document": doc_name,
                   "render": {"pages": "all", "exercisePins": True,
                              "layoutTrace": str(trace_o if doc_name == "ordinary" else trace_c)}}
            ses.stdin.write(json.dumps(req) + "\n")
            ses.stdin.flush()
            line = ses.stdout.readline()
            try:
                resp = json.loads(line) if line else {}
            except Exception:
                resp = {"raw": line[:500]}
            step_results.append(resp)
        ses.stdin.write(json.dumps({"cmd": "quit"}) + "\n")
        ses.stdin.flush()
        ses.communicate(timeout=60)
    except Exception:
        ses.kill()
        ses.communicate()
    finally:
        ses_err.close()
    session_rep = {}
    if session_report.exists():
        try:
            session_rep = json.loads(session_report.read_text(encoding="utf-8"))
        except Exception:
            session_rep = {}
    session_rep = session_rep.get("renderMode") or session_rep
    steps_ok = all(r.get("ok") is True and (r.get("render") or {}).get("ok") is True for r in step_results) \
        and len(step_results) == len(sequence)
    metrics = [r.get("metricsAfterRelease") or r.get("metrics") or {} for r in step_results]
    fds = [m.get("openFDs") for m in metrics if isinstance(m.get("openFDs"), int)]
    rss = [m.get("maxRSSKiB") for m in metrics if isinstance(m.get("maxRSSKiB"), int)]
    final_metrics = session_rep.get("metricsAfter") or {}
    lines_o = [v for v in trace_o.read_text(encoding="utf-8").splitlines() if v]
    lines_c = [v for v in trace_c.read_text(encoding="utf-8").splitlines() if v]
    traces_ok = (len(lines_o) == 4 and len(lines_c) == 4
                 and lines_o[0].startswith("build ") and lines_c[0].startswith("build ")
                 and all(t.startswith("hit ") for t in lines_o[1:] + lines_c[1:]))
    pins_ok = all(
        isinstance((r.get("render", {}).get("binding") or {}).get("exercisePins"), dict)
        and bool(r["render"]["binding"]["exercisePins"].get("hasPinnedResult"))
        and bool(r["render"]["binding"]["exercisePins"].get("pinnedIsVerified"))
        and bool(r["render"]["binding"]["exercisePins"].get("explicitAfterPin"))
        and bool(r["render"]["binding"]["exercisePins"].get("explicitAfterUnpin"))
        and bool(r["render"]["binding"]["exercisePins"].get("resultStillVerified"))
        and bool(r["render"]["binding"]["exercisePins"].get("explicitLeftPinned"))
        for r in step_results)
    check("B6 one process completes eight alternating A/B ordinary/composed verified renders",
          ses.returncode == 0 and steps_ok and len(step_results) == 8 and pins_ok,
          {"rc": ses.returncode, "steps": len(step_results),
           "bad": [r for r in step_results if not (r.get("ok") is True and (r.get("render") or {}).get("ok") is True)][:2],
           "pins": [(r.get("render", {}).get("binding") or {}).get("exercisePins") for r in step_results][:2]})
    check("B6 repeated operations reuse warm layouts and leave no temp/snapshot/lease growth",
          traces_ok
          and all(m.get("tempRenderDirs") == 0 and m.get("snapshotDirs") == 0 for m in metrics)
          and bool(fds) and (max(fds) - min(fds)) <= 2
          and bool(rss) and (max(rss) - min(rss)) <= 131072
          and final_metrics.get("tempRenderDirs") == 0 and final_metrics.get("snapshotDirs") == 0
          and all((r.get("render", {}).get("handleAfterClose") or {}).get("isClosed") is True
                  and (r.get("render", {}).get("handleAfterClose") or {}).get("activeLeaseCount") == 0
                  and (r.get("render", {}).get("handleAfterClose") or {}).get("snapshotDirectoryExists") is False
                  for r in step_results),
          {"traces": [lines_o, lines_c], "fds": fds, "rss": rss, "final": final_metrics,
           "closed": [((r.get("render", {}).get("handleAfterClose") or {}).get("isClosed")) for r in step_results]})
    # Reusing the same two publications must not grow layout cache files per operation.
    final_layout_count = len(derived_files(b6a.cache)) + len(derived_files(shared_cache))
    check("B6 layout cache file count remains bounded across repeated identical operations",
          final_layout_count == 4,
          {"ordinary": len(derived_files(b6a.cache)), "composed": len(derived_files(shared_cache))})


def run_generic_render(harness: d4.Harness, case: Path, home: Path, spec: dict,
                       render: dict, tag: str, keep_provision=False, env_extra=None, timeout=300):
    spec = dict(spec)
    if not keep_provision:
        spec.pop("provision", None)
    spec["render"] = render or {}
    spec_path = case / f"spec-generic-{tag}.json"
    report_path = case / f"report-generic-{tag}.json"
    spec_path.write_text(json.dumps(spec), encoding="utf-8")
    env = harness.env(home)
    if env_extra:
        env.update(env_extra)
    proc = subprocess.run([str(harness.binary), "--spec", str(spec_path),
                           "--report", str(report_path), "--render"],
                          cwd=str(case), env=env, input="", capture_output=True, text=True,
                          timeout=timeout)
    report = {}
    if report_path.exists():
        try:
            report = json.loads(report_path.read_text(encoding="utf-8"))
        except Exception:
            report = {}
    return proc, report.get("renderMode") or {}, report


def layout_manifests(cache: Path):
    out = {}
    for path in derived_files(cache):
        info = {"size": path.stat().st_size}
        try:
            con = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True)
            try:
                row = con.execute("SELECT completed, page_count, identity_digest FROM layout_manifest_v1").fetchone()
                info.update({"completed": row[0], "page_count": row[1], "digest": row[2]})
                info["pages"] = con.execute("SELECT COUNT(*) FROM layout_pages_v1").fetchone()[0]
            finally:
                con.close()
        except Exception as exc:
            info["error"] = str(exc)
        out[path.name] = info
    return out


def set_layout_manifest_incomplete(cache: Path):
    for path in derived_files(cache):
        con = sqlite3.connect(str(path))
        con.execute("UPDATE layout_manifest_v1 SET completed = 0")
        con.commit()
        con.close()


def flip_layout_page_payload(cache: Path, which="layout", page_index=None):
    """Flip a byte inside one decoded page payload of the requested store."""
    changed = 0
    for path in derived_files(cache):
        if which == "layout" and "lh" not in path.name:
            continue
        if which == "index" and "ih" not in path.name:
            continue
        con = sqlite3.connect(str(path))
        try:
            kind = con.execute("SELECT kind FROM layout_manifest_v1").fetchone()[0]
            page_count = con.execute("SELECT page_count FROM layout_manifest_v1").fetchone()[0]
            target = page_index if page_index is not None else max(page_count - 1, 0)
            row = con.execute("SELECT record FROM layout_pages_v1 WHERE page_index = ? AND kind = ?",
                              (target, kind)).fetchone()
            if row is None:
                continue
            blob = bytearray(row[0])
            blob[-1] ^= 0x5A
            con.execute("UPDATE layout_pages_v1 SET record = ? WHERE page_index = ? AND kind = ?",
                        (bytes(blob), target, kind))
            con.commit()
            changed += 1
        finally:
            con.close()
    return changed


def _handles_clean(report: dict):
    handles = report.get("handles") or []
    return all(isinstance(h, dict) and h.get("isClosed") is True
               and h.get("hasActivePins") is False
               and h.get("activeLeaseCount") == 0
               and h.get("leasedConnectionCount") == 0
               and h.get("pendingConnectionCount") == 0
               and h.get("snapshotDirectoryExists") is False for h in handles)


def serve_open(serve, doc):
    return serve.request("open", {"path": str(doc)})


def serve_export(serve, handle, fmt, generation=None, path=None):
    params = {"handle": handle, "format": fmt}
    if generation is not None:
        params["generation"] = generation
    if path is not None:
        params["path"] = str(path)
    return serve.request("export", params)


def _pdf_pages(path: Path):
    pdfinfo = shutil.which("pdfinfo")
    if pdfinfo:
        try:
            out = subprocess.run([pdfinfo, str(path)], capture_output=True, text=True, timeout=30).stdout
            for line in out.splitlines():
                if line.startswith("Pages:"):
                    return int(line.split(":", 1)[1].strip().split()[0])
        except Exception:
            pass
    return None


def _pdf_text(path: Path):
    pdftotext = shutil.which("pdftotext")
    if not pdftotext:
        return ""
    try:
        return subprocess.run([pdftotext, str(path), "-"], capture_output=True, text=True,
                              timeout=30).stdout
    except Exception:
        return ""


# ---------------------------------------------------------------------------
# C. Derived damage, print callbacks, rendered delivery and offline/definition
# ---------------------------------------------------------------------------

def section_delivery(mad: d3b.Mad, harness: d4.Harness, work: Path, shipping_bin: Path | None = None):
    # Derived-only damage and bounded recovery.
    f = D5Fixture(mad, harness, work, "C-derived")
    spec = f.reader_spec()
    proc_clean, clean, _, trace_clean = render_trace(f, spec, "clean")
    clean_texts = all_texts(clean)
    digest0 = clean.get("layoutDigest")
    check("C baseline verified render builds a healthy layout and expected pages",
          proc_clean.returncode == 0 and clean.get("ok") is True
          and clean.get("pageCount") == 4 and "1155.36" in clean_texts
          and any(t.startswith("build ") for t in trace_clean),
          {"rc": proc_clean.returncode, "trace": trace_clean, "error": clean.get("error")})
    auth_files = {
        "receipt": (f.cache / "generation.json", sha256_file(f.cache / "generation.json")),
        "row": (f.cache / f.receipt["rowFile"], sha256_file(f.cache / f.receipt["rowFile"])),
        "map": (f.cache / f.receipt["columnMapFile"], sha256_file(f.cache / f.receipt["columnMapFile"])),
    }

    def auth_unchanged():
        return all(sha256_file(p) == digest for p, digest in auth_files.values())

    # Incomplete transaction manifest: discard only derived identity and rebuild once.
    set_layout_manifest_incomplete(f.cache)
    proc_inc, rec_inc, _, trace_inc = render_trace(f, spec, "incomplete")
    check("C incomplete derived manifest recovers by rebuilding once without touching result data",
          proc_inc.returncode == 0 and rec_inc.get("ok") is True
          and rec_inc.get("layoutDigest") == digest0
          and all_texts(rec_inc) == clean_texts
          and any(t.startswith("recover ") for t in trace_inc)
          and auth_unchanged()
          and all(m.get("completed") == 1 for m in layout_manifests(f.cache).values()),
          {"rc": proc_inc.returncode, "trace": trace_inc, "ok": rec_inc.get("ok"),
           "error": rec_inc.get("error") or rec_inc.get("formatterError"),
           "manifests": layout_manifests(f.cache)})

    # Damaged decoded late page payload: validate-and-rebuild once.
    changed = flip_layout_page_payload(f.cache, which="layout", page_index=3)
    proc_pg, rec_pg, _, trace_pg = render_trace(f, spec, "late-page")
    check("C damaged decoded late page recovers once with identical output and intact authoritative bytes",
          changed >= 1 and proc_pg.returncode == 0 and rec_pg.get("ok") is True
          and rec_pg.get("layoutDigest") == digest0
          and all_texts(rec_pg) == clean_texts
          and any(t.startswith("recover ") for t in trace_pg)
          and auth_unchanged(),
          {"changed": changed, "rc": proc_pg.returncode, "trace": trace_pg,
           "error": rec_pg.get("error") or rec_pg.get("formatterError")})

    # Damaged index page payload also recovers coherently.
    changed_i = flip_layout_page_payload(f.cache, which="index", page_index=2)
    proc_ix, rec_ix, _, trace_ix = render_trace(f, spec, "late-index")
    check("C damaged decoded index page recovers coherently",
          changed_i >= 1 and proc_ix.returncode == 0 and rec_ix.get("ok") is True
          and rec_ix.get("layoutDigest") == digest0 and all_texts(rec_ix) == clean_texts
          and any(t.startswith("recover ") for t in trace_ix) and auth_unchanged(),
          {"changed": changed_i, "trace": trace_ix, "ok": rec_ix.get("ok"),
           "error": rec_ix.get("error") or rec_ix.get("formatterError")})

    # Persistent second failure surfaces MADReportRenderErrorDerivedLayoutCorrupt.
    changed_f = flip_layout_page_payload(f.cache, which="layout", page_index=3)
    proc_fail, rec_fail, _, trace_fail = render_trace(
        f, spec, "persistent-fail", render={"pages": "all", "failLayoutRebuild": True})
    fail_blob = _render_error_blob(rec_fail)
    fail_pages = rec_fail.get("pages") or []
    fail_texts = all_texts(rec_fail)
    check("C persistent rebuild failure surfaces derived-layout corruption with no corrupted or final page",
          changed_f >= 1 and proc_fail.returncode != 0 and rec_fail.get("ok") is False
          and ("'code': 7" in fail_blob or '"code": 7' in fail_blob or "DerivedLayoutCorrupt" in fail_blob)
          and ("MADReportRenderErrorDomain" in fail_blob or "com.everydayapps.mad.render" in fail_blob)
          and len(fail_pages) <= 3 and all(pg.get("index") != 3 for pg in fail_pages)
          and "99.99" not in fail_texts and "1224.98" not in fail_texts
          and auth_unchanged()
          and all(m.get("completed") != 1 for m in layout_manifests(f.cache).values()),
          {"rc": proc_fail.returncode, "trace": trace_fail, "error": fail_blob,
           "pages": len(fail_pages), "manifests": layout_manifests(f.cache)})

    # Cancel during recovery rebuild: clean cancellation, no completed layout, retry succeeds.
    # Restore a healthy layout first.
    proc_rest, rec_rest, _, _ = render_trace(f, spec, "restore-before-cancel")
    flip_layout_page_payload(f.cache, which="layout", page_index=3)
    proc_can, rec_can, _, trace_can = render_trace(
        f, spec, "cancel-recovery", render={"pages": "all", "cancelAfterRows": 2})
    can_blob = _render_error_blob(rec_can)
    can_err = rec_can.get("formatterError") or rec_can.get("pageError") or rec_can.get("error") or {}
    can_ident = any(tok in can_blob.lower() for tok in ("cancel", "user_cancelled", "operationcancelled")) \
        or (isinstance(can_err, dict) and can_err.get("domain") == "MADReportExport" and can_err.get("code") == 11)
    manifests_after_cancel = layout_manifests(f.cache)
    can_pages = rec_can.get("pages") or []
    can_texts = all_texts(rec_can)
    check("C cancellation during recovery refuses cleanly with no completed partial layout",
          proc_rest.returncode == 0 and proc_can.returncode != 0 and rec_can.get("ok") is False
          and can_ident and len(can_pages) <= 3 and all(pg.get("index") != 3 for pg in can_pages)
          and "99.99" not in can_texts and "1224.98" not in can_texts
          and all(m.get("completed") != 1 for m in manifests_after_cancel.values())
          and auth_unchanged(),
          {"rc": proc_can.returncode, "trace": trace_can, "error": can_blob,
           "manifests": manifests_after_cancel,
           "flags": {"rest": rec_rest.get("ok"), "canIdent": can_ident,
                     "noPages": rec_can.get("pages") in (None, []),
                     "noCompleted": all(m.get("completed") != 1 for m in manifests_after_cancel.values()),
                     "auth": auth_unchanged(),
                     "pages": rec_can.get("pages"), "texts": all_texts(rec_can)[:5]}})
    proc_retry, rec_retry, _, trace_retry = render_trace(f, spec, "after-cancel-retry")
    check("C clean retry after cancelled recovery rebuilds and renders correct output",
          proc_retry.returncode == 0 and rec_retry.get("ok") is True
          and rec_retry.get("layoutDigest") == digest0 and all_texts(rec_retry) == clean_texts
          and auth_unchanged() and any(m.get("completed") == 1 for m in layout_manifests(f.cache).values()),
          {"trace": trace_retry, "ok": rec_retry.get("ok"),
           "error": rec_retry.get("error") or rec_retry.get("formatterError")})

    # Sibling layout isolation in a composed document: damage one node's layout,
    # verify the other node's layout files are untouched.
    cf = D5Fixture(mad, harness, work, "C-sibling", composed=True)
    child_qid = str(cf.query_layouts["inventory"])
    root_spec = cf.reader_spec()
    _, root_warm, _, _ = render_trace(cf, root_spec, "root-warm")
    child_warm_proc, child_warm, _, trace_child = render_trace(
        cf, root_spec, "child-warm", render={"queryIdentifier": child_qid})
    root_digest = root_warm.get("layoutDigest")
    child_digest = child_warm.get("layoutDigest")
    sibling_files = [p for p in derived_files(cf.cache) if root_digest in p.name]
    child_files = [p for p in derived_files(cf.cache) if child_digest in p.name]
    sibling_state = {p.name: sha256_file(p) for p in sibling_files}
    # Damage only the child identity's layout store.
    flipped_sibling = 0
    for path in child_files:
        if "lh" not in path.name:
            continue
        con = sqlite3.connect(str(path))
        try:
            kind, pc = con.execute("SELECT kind, page_count FROM layout_manifest_v1").fetchone()
            row = con.execute("SELECT record FROM layout_pages_v1 WHERE page_index = 0 AND kind = ?", (kind,)).fetchone()
            if row:
                blob = bytearray(row[0]); blob[-1] ^= 0x5A
                con.execute("UPDATE layout_pages_v1 SET record = ? WHERE page_index = 0 AND kind = ?",
                            (bytes(blob), kind))
                con.commit(); flipped_sibling += 1
        finally:
            con.close()
    child_recover_proc, child_recover, _, trace_child_rec = render_trace(
        cf, root_spec, "child-recover", render={"queryIdentifier": child_qid})
    check("C child derived-layout damage recovers without touching the root sibling layout",
          flipped_sibling >= 1 and child_recover_proc.returncode == 0 and child_recover.get("ok") is True
          and child_recover.get("layoutDigest") == child_digest
          and all_texts(child_recover) == all_texts(child_warm)
          and all((cf.cache / n).exists() and sha256_file(cf.cache / n) == h for n, h in sibling_state.items())
          and any(t.startswith("recover ") for t in trace_child_rec),
          {"trace": trace_child_rec, "siblings": sibling_state, "flipped": flipped_sibling,
           "error": child_recover.get("error") or child_recover.get("formatterError")})

    # Active reader pending during layout replacement/recovery stays coherent or fails safely.
    if os.name != "nt":
        proc_prep, prep_rec, _, _ = render_trace(f, spec, "active-prep")
        saved_layouts = {p.name: p.read_bytes() for p in derived_files(f.cache)}
        ready = f.case / "layout-reader.ready"
        go = f.case / "layout-reader.go"
        report_reader = f.case / "report-active-reader.json"
        spec_reader = dict(spec)
        spec_reader.pop("provision", None)
        spec_reader["render"] = {"barrierBeforePages": {"ready": str(ready), "go": str(go), "timeout": 60},
                                 "pages": "all"}
        spec_path_r = f.case / "spec-active-reader.json"
        spec_path_r.write_text(json.dumps(spec_reader), encoding="utf-8")
        reader_proc = subprocess.Popen(
            [str(harness.binary), "--spec", str(spec_path_r), "--report", str(report_reader), "--render"],
            cwd=str(f.case), env=harness.env(f.home), stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        deadline = time.time() + 30
        while not ready.exists() and time.time() < deadline and reader_proc.poll() is None:
            time.sleep(0.02)
        paused = ready.exists()
        # Replace the files at the same paths with a damaged fresh copy while the
        # reader holds its old open layout namespace.
        for name_, data in saved_layouts.items():
            path = f.cache / name_
            path.unlink(missing_ok=True)
            path.write_bytes(data)
        flip_layout_page_payload(f.cache, which="layout", page_index=3)
        proc_rep, rec_rep, _, trace_rep = render_trace(f, spec, "replacement-reader")
        go.write_text("go\n", encoding="utf-8")
        try:
            reader_proc.communicate(timeout=120)
        except subprocess.TimeoutExpired:
            reader_proc.kill(); reader_proc.communicate()
        active_rec = {}
        if report_reader.exists():
            try:
                active_rec = json.loads(report_reader.read_text(encoding="utf-8")).get("renderMode") or {}
            except Exception:
                active_rec = {}
        active_texts = all_texts(active_rec)
        active_clean = ("99.99" not in active_texts and "1224.98" not in active_texts)
        active_ok = (active_rec.get("ok") is True and active_rec.get("layoutDigest") == digest0
                     and "1155.36" in active_texts and "30.37" in active_texts)
        active_safe_fail = bool(active_rec.get("ok") is False and active_rec.get("pages") in (None, []))
        check("C active reader during derived replacement/recovery remains coherent or fails safely",
              paused and proc_prep.returncode == 0 and proc_rep.returncode == 0 and rec_rep.get("ok") is True
              and all_texts(rec_rep) == clean_texts and active_clean and (active_ok or active_safe_fail),
              {"paused": paused, "activeOk": active_rec.get("ok"), "activeDigest": active_rec.get("layoutDigest"),
               "activeTextsCount": len(active_texts), "activeClean": active_clean,
               "activeError": {k: active_rec.get(k) for k in ("error", "formatterError", "pageError")},
               "replacementTrace": trace_rep})
        proc_new, rec_new, _, trace_new = render_trace(f, spec, "active-clean-reader")
        check("C new reader after replacement uses the rebuilt intact layout identity",
              proc_new.returncode == 0 and rec_new.get("ok") is True
              and rec_new.get("layoutDigest") == digest0 and all_texts(rec_new) == clean_texts
              and trace_new == [f"hit {digest0}"],
              {"trace": trace_new, "error": rec_new.get("error") or rec_new.get("formatterError")})
    else:
        skip("C active reader during derived replacement/recovery",
             "Windows cannot replace files held open by another reader; covered on macOS/Linux")

    # Print drawing callbacks (Apple only; the renderer is Apple-only).
    if sys.platform == "darwin":
        pf = D5Fixture(mad, harness, work, "C-print")
        pspec = pf.reader_spec()
        _, pready, _, _ = render_trace(pf, pspec, "print-build")
        proc_pr, rec_pr, _, _ = render_trace(
            pf, pspec, "print-late",
            render={"pages": "none", "printMode": {"pages": 4, "invalidateAfter": 1}})
        pr = rec_pr.get("print") or {}
        draws = pr.get("draws") or []
        draw0 = draws[0] if len(draws) > 0 else {}
        draw1 = draws[1] if len(draws) > 1 else {}
        draw2 = draws[2] if len(draws) > 2 else {}
        pr_err = pr.get("renderError")
        sticky_same = (isinstance(pr_err, dict) and isinstance(draw1.get("errorAfter"), dict)
                       and draw1["errorAfter"] == pr_err
                       and isinstance(draw2.get("errorAfter"), dict)
                       and draw2["errorAfter"] == pr_err)
        check("C print late failure through void callback is sticky and prevents further damaged pages",
              pready.get("ok") is True
              and proc_pr.returncode != 0 and rec_pr.get("ok") is False
              and len(draws) == 4
              and draw0.get("errorAfter") is None and bool(draw0.get("pageRecorded"))
              and isinstance(draw1.get("errorAfter"), dict) and not bool(draw1.get("pageRecorded"))
              and isinstance(draw2.get("errorAfter"), dict) and not bool(draw2.get("pageRecorded"))
              and sticky_same
              and pr.get("buildPageSequence") == [0, 1]
              and pr.get("actualBuildEntries") == 2
              and bool(pr.get("page0Recorded")) and not bool(pr.get("page1Recorded"))
              and not bool(pr.get("page2Recorded")),
              {"rc": proc_pr.returncode, "print": pr, "formatterError": rec_pr.get("formatterError"),
               "pageError": rec_pr.get("pageError")})
        proc_ph, rec_ph, _, _ = render_trace(
            pf, pspec, "print-healthy",
            render={"pages": "none", "printMode": {"pages": 4}})
        prh = rec_ph.get("print") or {}
        check("C healthy print draws all pages without sticky failure and closes cleanly",
              proc_ph.returncode == 0 and rec_ph.get("ok") is True
              and prh.get("renderError") is None
              and prh.get("actualBuildEntries") == 4
              and prh.get("buildPageSequence") == [0, 1, 2, 3]
              and len(prh.get("draws") or []) == 4
              and _handles_clean({"handles": [rec_ph.get("handleAfterClose") or {}]}),
              {"rc": proc_ph.returncode, "print": prh, "ok": rec_ph.get("ok")})
    else:
        skip("C print drawing callbacks", "MADPrintPageRenderer is Apple-only; not available on this platform")

    # CLI rendered routes: positive, exact generation, refusal, sentinel/absent paths,
    # CSV/exact JSON parity, offline reopen, child restrictions, zero-row/no-result.
    cli = D5Fixture(mad, harness, work, "C-cli")
    cspec = cli.reader_spec()
    cli_expected_texts = None
    cli_outputs = {}
    cli_content = {}
    for fmt, fname in (("json-report", "out.json"), ("html", "out.html"),
                       ("html-flow", "flow.html"), ("pdf", "out.pdf")):
        out = cli.case / fname
        proc, report = cli.run_cli(
            ["export", cli.doc.name, "--format", fmt, "--out", str(out),
             "--generation", cli.root_generation, "--json"],
            spec=cspec, tag="cli-" + fmt)
        payload = {}
        try:
            payload = json.loads(proc.stdout or "{}")
        except Exception:
            payload = {}
        ok = proc.returncode == 0 and out.is_file() and out.stat().st_size > 0 and _handles_clean(report)
        if fmt == "json-report" and ok:
            data = json.loads(out.read_text(encoding="utf-8"))
            pages = (data.get("report") or {}).get("pages") or []
            texts = json.dumps(data)
            cli_expected_texts = texts
            ok = ok and len(pages) == 4 and "1155.36" in texts and "30.37" in texts
        elif fmt in ("html", "html-flow") and ok:
            texts = out.read_text(encoding="utf-8", errors="replace")
            cli_content[fmt] = texts
            ok = ok and "1155.36" in texts and "30.37" in texts and "240.62" in texts
        elif fmt == "pdf" and ok:
            head = out.read_bytes()[:5]
            pages = _pdf_pages(out)
            ptext = _pdf_text(out)
            ok = ok and head == b"%PDF-" and (pages is None or pages == 4) \
                and (not ptext or ("1155.36" in ptext and "30.37" in ptext))
            cli_content["pdf_pages"] = pages
            cli_content["pdf_text"] = ptext[:500]
        cli_outputs[fmt] = {"rc": proc.returncode, "ok": payload.get("ok"), "error": payload.get("error"),
                            "path": str(out), "bytes": out.stat().st_size if out.exists() else 0,
                            "handlesClean": _handles_clean(report)}
        check(f"C CLI rendered export {fmt} succeeds for exact generation with clean ownership",
              ok,
              cli_outputs[fmt])
    check("C CLI rendered formats agree on page count and totals",
          ("1155.36" in cli_content.get("html", "") and "1155.36" in cli_content.get("html-flow", "")
           and (cli_content.get("pdf_pages") in (None, 4))
           and (not cli_content.get("pdf_text") or "1155.36" in cli_content.get("pdf_text", ""))
           and cli_expected_texts is not None),
          {"html": "1155.36" in cli_content.get("html", ""),
           "flow": "1155.36" in cli_content.get("html-flow", ""),
           "pdfPages": cli_content.get("pdf_pages")})

    # Stale/mismatched requested generation refuses with sentinel/absent preserved.
    sentinel = b"PRIOR VERIFIED DESTINATION SENTINEL\n"
    stale_sentinel = cli.case / "stale-sentinel.html"
    stale_sentinel.write_bytes(sentinel)
    stale_absent = cli.case / "stale-absent.html"
    stale_absent.unlink(missing_ok=True)
    bad_gen = "00000000-0000-4000-8000-000000000000"
    proc_sg, report_sg = cli.run_cli(
        ["export", cli.doc.name, "--format", "html", "--out", str(stale_sentinel),
         "--generation", bad_gen, "--json"], spec=cspec, tag="cli-stale-sentinel")
    proc_sa, report_sa = cli.run_cli(
        ["export", cli.doc.name, "--format", "html", "--out", str(stale_absent),
         "--generation", bad_gen, "--json"], spec=cspec, tag="cli-stale-absent")
    stale_payload = {}
    try:
        stale_payload = json.loads(proc_sg.stdout or "{}")
    except Exception:
        pass
    check("C CLI stale requested generation refuses, preserving sentinel and creating no output",
          proc_sg.returncode != 0 and proc_sa.returncode != 0
          and stale_payload.get("ok") is False
          and stale_sentinel.read_bytes() == sentinel
          and not stale_absent.exists()
          and _handles_clean(report_sg) and _handles_clean(report_sa),
          {"rc": proc_sg.returncode, "payload": stale_payload,
           "sentinelSame": stale_sentinel.read_bytes() == sentinel,
           "absent": stale_absent.exists()})

    # Damaged authoritative row refuses rendered routes before any destination write.
    row_path = cli.cache / cli.receipt["rowFile"]
    original_row = row_path.read_bytes()
    patch_real_cell(row_path, "30.37", "99.99")
    refusal_results = []
    for fmt in ("json-report", "html", "html-flow", "pdf"):
        sent = cli.case / f"refuse-{fmt}.sentinel"
        absent = cli.case / f"refuse-{fmt}.absent"
        sent.write_bytes(sentinel)
        absent.unlink(missing_ok=True)
        proc_s, rep_s = cli.run_cli(
            ["export", cli.doc.name, "--format", fmt, "--out", str(sent),
             "--generation", cli.root_generation, "--json"], spec=cspec, tag=f"cli-refuse-s-{fmt}")
        proc_a, rep_a = cli.run_cli(
            ["export", cli.doc.name, "--format", fmt, "--out", str(absent),
             "--generation", cli.root_generation, "--json"], spec=cspec, tag=f"cli-refuse-a-{fmt}")
        payload = {}
        try:
            payload = json.loads(proc_s.stdout or "{}")
        except Exception:
            pass
        combined = (proc_s.stdout or "") + (proc_s.stderr or "") + (proc_a.stdout or "") + (proc_a.stderr or "")
        err_code = (payload.get("error") or {}).get("code") if isinstance(payload.get("error"), dict) else None
        refusal_results.append({
            "fmt": fmt, "rcS": proc_s.returncode, "rcA": proc_a.returncode,
            "code": err_code, "ok": payload.get("ok"),
            "sentinelSame": sent.read_bytes() == sentinel, "absent": absent.exists(),
            "clean": _handles_clean(rep_s) and _handles_clean(rep_a),
            "leak": ("99.99" in combined or "1224.98" in combined),
        })
    check("C CLI damaged authoritative input refuses every rendered route with no destination write",
          all(r["rcS"] != 0 and r["rcA"] != 0 and r["ok"] is False
              and r["code"] in ("E_GENERATION", "E_CANCELLED", "E_NO_RESULT")
              and r["sentinelSame"] and not r["absent"] and not r["leak"] and r["clean"]
              for r in refusal_results),
          refusal_results)
    # Early layout label/directory failure for output path? Covered by absent/sentinel.
    patch_real_cell(row_path, "99.99", "30.37")

    # Late streaming cancellation preserves sentinel and reports unambiguous failure.
    late_sentinel = cli.case / "late.sentinel.html"
    late_sentinel.write_bytes(sentinel)
    late_absent = cli.case / "late.absent.html"
    late_absent.unlink(missing_ok=True)
    proc_late, rep_late = cli.run_cli(
        ["export", cli.doc.name, "--format", "html-flow", "--out", str(late_sentinel),
         "--generation", cli.root_generation, "--json"], spec=cspec, tag="cli-late-cancel-sentinel",
        env_extra={"MAD_TEST_LAYOUT_CANCEL_AFTER": "2"})
    proc_late_a, rep_late_a = cli.run_cli(
        ["export", cli.doc.name, "--format", "html-flow", "--out", str(late_absent),
         "--generation", cli.root_generation, "--json"], spec=cspec, tag="cli-late-cancel-absent",
        env_extra={"MAD_TEST_LAYOUT_CANCEL_AFTER": "2"})
    late_payload = {}
    try:
        late_payload = json.loads(proc_late.stdout or "{}")
    except Exception:
        pass
    late_err_code = (late_payload.get("error") or {}).get("code") if isinstance(late_payload.get("error"), dict) else None
    check("C CLI late cancellation fails unambiguously and preserves prior destination",
          proc_late.returncode != 0 and proc_late_a.returncode != 0
          and late_payload.get("ok") is False
          and late_err_code in ("E_CANCELLED", "E_GENERATION", "E_OUTPUT")
          and late_sentinel.read_bytes() == sentinel and not late_absent.exists()
          and _handles_clean(rep_late) and _handles_clean(rep_late_a),
          {"rc": proc_late.returncode, "payload": late_payload,
           "sentinelSame": late_sentinel.read_bytes() == sentinel,
           "absent": late_absent.exists()})

    # Offline rendered export has no source contact; explicit refresh is the positive control.
    cli_trace = cli.case / "cli-trace-offline.tsv"
    cli_trace.write_text("", encoding="utf-8")
    proc_off, _ = cli.run_cli(
        ["export", cli.doc.name, "--format", "html", "--out", str(cli.case / "offline.html"),
         "--generation", cli.root_generation, "--json"], spec=cspec, tag="cli-offline",
        env_extra={"MAD_CLI_TEST_TRACE": str(cli_trace)})
    offline_trace = cli_trace.read_text(encoding="utf-8", errors="replace")
    check("C CLI rendered offline export succeeds without source or credential contact",
          proc_off.returncode == 0 and (cli.case / "offline.html").is_file()
          and "source-open" not in offline_trace and "secret-acquire" not in offline_trace,
          {"rc": proc_off.returncode, "trace": offline_trace[:400]})
    # Offline reopen with source database removed.
    source_db = cli.case / "ledger.sqlite3"
    hidden_db = cli.case / "ledger.sqlite3.hidden"
    os.replace(source_db, hidden_db)
    try:
        proc_no_src, _ = cli.run_cli(
            ["export", cli.doc.name, "--format", "json-report",
             "--out", str(cli.case / "offline-no-source.json"),
             "--generation", cli.root_generation, "--json"], spec=cspec, tag="cli-no-source")
        no_src_ok = proc_no_src.returncode == 0 and (cli.case / "offline-no-source.json").is_file()
    finally:
        os.replace(hidden_db, source_db)
    check("C populated offline reopen succeeds with the source database absent",
          no_src_ok, {"rc": proc_no_src.returncode, "stdout": proc_no_src.stdout[-300:]})

    # Positive explicit Refresh control opens the source.
    control = d3b.Fixture(mad, work, "C-refresh-control")
    d4.clean_cache(control)
    trace_refresh = control.case / "trace-refresh.tsv"
    trace_refresh.write_text("", encoding="utf-8")
    wp, wrep = d4.run_writer_refresh(harness, control, "refresh-control",
                                     extra_env={"MAD_CLI_TEST_TRACE": str(trace_refresh)})
    refresh_trace = trace_refresh.read_text(encoding="utf-8", errors="replace")
    check("C positive explicit Refresh control records source contact",
          wp.returncode == 0 and "source-open" in refresh_trace,
          {"rc": wp.returncode, "trace": refresh_trace[:400]})

    # CSV and exact JSON unchanged between shipping and verified paths.
    parity = d3b.Fixture(mad, work, "C-parity")
    shipping_csv = parity.case / "shipping.csv"
    shipping_exact = parity.case / "shipping-exact.json"
    p1 = parity.run(["export", parity.doc.name, "--cached", "--format", "csv",
                     "--out", shipping_csv.name, "--json"])
    p2 = parity.run(["export", parity.doc.name, "--cached", "--format", "json", "--exact",
                     "--out", shipping_exact.name, "--json"])
    shipping_csv_bytes = shipping_csv.read_bytes() if shipping_csv.is_file() else b""
    shipping_exact_bytes = shipping_exact.read_bytes() if shipping_exact.is_file() else b""
    d4.clean_cache(parity)
    wp2, wrep2 = d4.run_writer_refresh(harness, parity, "parity-v3")
    parity_spec = d4.reader_spec(parity.doc)
    verified_csv = parity.case / "verified.csv"
    verified_exact = parity.case / "verified-exact.json"
    proc_vc, rep_vc = harness.run_spec(
        parity.case, parity.home, parity_spec,
        ["export", parity.doc.name, "--cached", "--format", "csv",
         "--out", str(verified_csv), "--json"], "parity-csv")
    proc_ve, rep_ve = harness.run_spec(
        parity.case, parity.home, parity_spec,
        ["export", parity.doc.name, "--cached", "--format", "json", "--exact",
         "--out", str(verified_exact), "--json"], "parity-exact")
    check("C data CSV and exact JSON outputs are unchanged between shipping and verified paths",
          p1.returncode == 0 and p2.returncode == 0 and wp2.returncode == 0
          and proc_vc.returncode == 0 and proc_ve.returncode == 0
          and verified_csv.is_file() and verified_exact.is_file()
          and verified_csv.read_bytes() == shipping_csv_bytes
          and verified_exact.read_bytes() == shipping_exact_bytes
          and _handles_clean(rep_vc) and _handles_clean(rep_ve),
          {"shipping": [p1.returncode, p2.returncode], "verified": [proc_vc.returncode, proc_ve.returncode],
           "csvSame": verified_csv.read_bytes() == shipping_csv_bytes if verified_csv.is_file() else False,
           "exactSame": verified_exact.read_bytes() == shipping_exact_bytes if verified_exact.is_file() else False,
           "stderr": (proc_vc.stderr + proc_ve.stderr)[:400]})

    # Child export restrictions and node-scoped rendered exports.
    cfg = D5Fixture(mad, harness, work, "C-child", composed=True)
    child_qid = str(cfg.query_layouts["inventory"])
    gspec = cfg.reader_spec()
    child_sentinel = cfg.case / "child-json.sentinel"
    child_sentinel.write_bytes(sentinel)
    proc_cj, rep_cj = cfg.run_cli(
        ["export", cfg.doc.name, "--cached", "--format", "json-report", "--query", child_qid,
         "--out", str(child_sentinel), "--json"], spec=gspec, tag="child-json-report")
    child_json_payload = {}
    try:
        child_json_payload = json.loads(proc_cj.stdout or "{}")
    except Exception:
        pass
    proc_ccsv, rep_ccsv = cfg.run_cli(
        ["export", cfg.doc.name, "--cached", "--format", "csv", "--query", child_qid,
         "--out", str(cfg.case / "child.csv"), "--json"], spec=gspec, tag="child-csv")
    child_csv_text = (cfg.case / "child.csv").read_text(encoding="utf-8") if (cfg.case / "child.csv").is_file() else ""
    proc_ch, rep_ch = cfg.run_cli(
        ["export", cfg.doc.name, "--cached", "--format", "html", "--query", child_qid,
         "--out", str(cfg.case / "child.html"), "--json"], spec=gspec, tag="child-html")
    child_html_text = (cfg.case / "child.html").read_text(encoding="utf-8", errors="replace") if (cfg.case / "child.html").is_file() else ""
    proc_cp, rep_cp = cfg.run_cli(
        ["export", cfg.doc.name, "--cached", "--format", "pdf", "--query", child_qid,
         "--out", str(cfg.case / "child.pdf"), "--json"], spec=gspec, tag="child-pdf")
    child_pdf = cfg.case / "child.pdf"
    check("C node-scoped rendered export refuses json-report but allows child HTML/PDF with child values",
          proc_cj.returncode != 0 and child_json_payload.get("ok") is False
          and child_sentinel.read_bytes() == sentinel
          and proc_ch.returncode == 0 and (cfg.case / "child.html").is_file()
          and "10" in child_html_text and "-2" in child_html_text
          and proc_cp.returncode == 0 and child_pdf.is_file() and child_pdf.read_bytes()[:5] == b"%PDF-"
          and _handles_clean(rep_cj) and _handles_clean(rep_ch) and _handles_clean(rep_cp),
          {"json": {"rc": proc_cj.returncode, "payload": child_json_payload,
                    "sentinelSame": child_sentinel.read_bytes() == sentinel},
           "html": {"rc": proc_ch.returncode, "has10": "10" in child_html_text,
                    "hasNeg2": "-2" in child_html_text},
           "pdf": proc_cp.returncode, "clean": [_handles_clean(rep_cj), _handles_clean(rep_ch), _handles_clean(rep_cp)]})
    check("C node-scoped CSV export remains available and returns child rows only",
          proc_ccsv.returncode == 0 and "id" in child_csv_text.lower() and "amount" in child_csv_text.lower()
          and all(v in child_csv_text for v in ("5", "-2", "10", "1"))
          and _handles_clean(rep_ccsv),
          {"rc": proc_ccsv.returncode, "csv": child_csv_text[:300], "clean": _handles_clean(rep_ccsv)})

    # Serve rendered routes positive/refusal/cleanup.
    serve_fixture = D5Fixture(mad, harness, work, "C-serve")
    serve_spec = serve_fixture.reader_spec()
    serve_out = {}
    serve_dest = serve_fixture.case / "serve-out.html"
    try:
        with d4.ServeHarness(harness, serve_fixture.case, serve_fixture.home, serve_spec, "d5-serve") as serve:
            for fmt, name in (("json-report", "serve-out.json"), ("html", "serve-out.html"),
                              ("html-flow", "serve-flow.html"), ("pdf", "serve-out.pdf")):
                dest = serve_fixture.case / name
                opened = serve_open(serve, serve_fixture.doc)
                handle = (opened.get("result") or {}).get("handle")
                exp = serve_export(serve, handle, fmt, generation=serve_fixture.root_generation, path=dest)
                res = exp.get("result") or {}
                ok = (opened.get("ok") is True and exp.get("ok") is True
                      and dest.is_file() and dest.stat().st_size > 0
                      and res.get("generation") == serve_fixture.root_generation
                      and res.get("format") == fmt)
                if fmt == "json-report" and ok:
                    txt = dest.read_text(encoding="utf-8")
                    ok = ok and "1155.36" in txt and "30.37" in txt
                elif fmt in ("html", "html-flow") and ok:
                    txt = dest.read_text(encoding="utf-8", errors="replace")
                    ok = ok and "1155.36" in txt and "30.37" in txt
                elif fmt == "pdf" and ok:
                    pg = _pdf_pages(dest)
                    ok = ok and dest.read_bytes()[:5] == b"%PDF-" and pg in (None, 4)
                serve_out[fmt] = {"ok": exp.get("ok"), "rc": exp.get("error"), "result": res,
                                  "bytes": dest.stat().st_size if dest.exists() else 0}
                check(f"C serve rendered export {fmt} succeeds for exact generation",
                      ok, serve_out[fmt])
            # Wrong generation via serve, destination preserved.
            opened = serve_open(serve, serve_fixture.doc)
            handle = (opened.get("result") or {}).get("handle")
            sent = serve_fixture.case / "serve-sentinel.html"
            sent.write_bytes(sentinel)
            wrong = serve_export(serve, handle, "html", generation=bad_gen, path=sent)
            check("C serve wrong generation refuses and preserves destination",
                  wrong.get("ok") is False and sent.read_bytes() == sentinel,
                  {"resp": wrong, "sentinelSame": sent.read_bytes() == sentinel})
            serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
        serve_report = {}
        rp = serve_fixture.case / "serve-report-d5-serve.json"
        if rp.exists():
            try:
                serve_report = json.loads(rp.read_text(encoding="utf-8"))
            except Exception:
                serve_report = {}
        check("C serve rendered routes clean up handles, pins and snapshots",
              _handles_clean(serve_report), serve_report.get("handles"))
    except Exception as exc:
        check("C serve rendered routes harness", False, repr(exc))

    # Serve damaged authoritative refusal across rendered formats.
    srow = serve_fixture.cache / serve_fixture.receipt["rowFile"]
    sorig = srow.read_bytes()
    patch_real_cell(srow, "30.37", "99.99")
    serve_refusals = []
    try:
        with d4.ServeHarness(harness, serve_fixture.case, serve_fixture.home, serve_spec, "d5-serve-refuse") as serve:
            for fmt in ("json-report", "html", "html-flow", "pdf"):
                opened = serve_open(serve, serve_fixture.doc)
                handle = (opened.get("result") or {}).get("handle")
                sent = serve_fixture.case / f"serve-refuse-{fmt}.sentinel"
                sent.write_bytes(sentinel)
                absent = serve_fixture.case / f"serve-refuse-{fmt}.absent"
                absent.unlink(missing_ok=True)
                r_sent = serve_export(serve, handle, fmt, generation=serve_fixture.root_generation,
                                      path=sent)
                r_abs = serve_export(serve, handle, fmt, generation=serve_fixture.root_generation,
                                     path=absent)
                er = r_sent.get("error") if isinstance(r_sent.get("error"), dict) else {}
                serve_refusals.append({"fmt": fmt, "sent": r_sent.get("ok"), "abs": r_abs.get("ok"),
                                       "code": er.get("code"), "sentinelSame": sent.read_bytes() == sentinel,
                                       "absent": absent.exists()})
                serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
    finally:
        srow.write_bytes(sorig)
    check("C serve damaged rendered exports refuse with no output and preserve destinations",
          all(r["sent"] is False and r["abs"] is False and r["code"] == 4
              and r["sentinelSame"] and not r["absent"] for r in serve_refusals),
          serve_refusals)

    # No-result vs successful empty result.
    noresult = d3b.Fixture(mad, work, "C-noresult")
    d4.clean_cache(noresult)
    nr_sent = noresult.case / "noresult.sentinel"
    nr_sent.write_bytes(sentinel)
    nr_absent = noresult.case / "noresult.absent.html"
    nr_absent.unlink(missing_ok=True)
    nr_spec = d4.reader_spec(noresult.doc)
    proc_nr, rep_nr = harness.run_spec(noresult.case, noresult.home, nr_spec,
                                       ["export", noresult.doc.name, "--cached", "--format", "html",
                                        "--out", str(nr_sent), "--json"], "noresult-sentinel")
    proc_nra, rep_nra = harness.run_spec(noresult.case, noresult.home, nr_spec,
                                         ["export", noresult.doc.name, "--cached", "--format", "html",
                                          "--out", str(nr_absent), "--json"], "noresult-absent")
    nr_payload = {}
    try:
        nr_payload = json.loads(proc_nr.stdout or "{}")
    except Exception:
        pass
    nr_err = (nr_payload.get("error") or {}).get("code") if isinstance(nr_payload.get("error"), dict) else None
    check("C absent publication refuses rendered export distinctly without fallback",
          proc_nr.returncode != 0 and proc_nra.returncode != 0 and nr_payload.get("ok") is False
          and nr_err in ("E_NO_RESULT", "E_GENERATION")
          and nr_sent.read_bytes() == sentinel and not nr_absent.exists(),
          {"rc": proc_nr.returncode, "payload": nr_payload,
           "sentinelSame": nr_sent.read_bytes() == sentinel, "absent": nr_absent.exists()})
    try:
        empty = D5Fixture(mad, harness, work, "C-empty", rows=[], layout_kind="table")
        espec = empty.reader_spec()
        proc_er, er_rec, _, _ = render_trace(empty, espec, "empty-render")
        eout_html = empty.case / "empty.html"
        eout_json = empty.case / "empty.json"
        eout_pdf = empty.case / "empty.pdf"
        proc_eh, rep_eh = empty.run_cli(
            ["export", empty.doc.name, "--format", "html", "--out", str(eout_html),
             "--generation", empty.root_generation, "--json"], spec=espec, tag="empty-html")
        proc_ej, rep_ej = empty.run_cli(
            ["export", empty.doc.name, "--format", "json-report", "--out", str(eout_json),
             "--generation", empty.root_generation, "--json"], spec=espec, tag="empty-json")
        proc_ep, rep_ep = empty.run_cli(
            ["export", empty.doc.name, "--format", "pdf", "--out", str(eout_pdf),
             "--generation", empty.root_generation, "--json"], spec=espec, tag="empty-pdf")
        ej_data = json.loads(eout_json.read_text(encoding="utf-8")) if eout_json.is_file() else {}
        erows = (ej_data.get("rows") if isinstance(ej_data, dict) else None)
        e_report_pages = ((ej_data.get("report") or {}).get("pages") if isinstance(ej_data, dict) else None)
        check("C successful zero-row publication renders and exports valid empty output",
              proc_er.returncode == 0 and er_rec.get("ok") is True
              and "2001" not in all_texts(er_rec)
              and proc_eh.returncode == 0 and eout_html.is_file() and eout_html.stat().st_size > 0
              and proc_ej.returncode == 0 and eout_json.is_file() and isinstance(erows, list) and len(erows) == 0
              and isinstance(e_report_pages, list)
              and proc_ep.returncode == 0 and eout_pdf.is_file() and eout_pdf.read_bytes()[:5] == b"%PDF-"
              and _handles_clean(rep_eh) and _handles_clean(rep_ej) and _handles_clean(rep_ep),
              {"render": {"rc": proc_er.returncode, "ok": er_rec.get("ok"), "error": er_rec.get("error")},
               "html": proc_eh.returncode, "json": [proc_ej.returncode, erows, len(e_report_pages or [])],
               "pdf": proc_ep.returncode, "emptyTexts": all_texts(er_rec)[:10]})
    except Exception as exc:
        check("C zero-row fixture setup", False, repr(exc))

    # Definition-only Save (write copy) preserves original publication and cache.
    def_doc = cli.case / "definition-copy.mad"
    receipt_before = sha256_file(cli.cache / "generation.json")
    orig_doc_before = sha256_file(cli.doc)
    proc_wr = subprocess.run([str(mad.binary), "write", cli.doc.name, "--out", def_doc.name,
                              "--reproducible", "--json"], cwd=str(cli.case), env=mad.env(cli.home),
                             input="", capture_output=True, text=True, timeout=60)
    check("C definition-only Save writes a readable copy without altering cached publication",
          proc_wr.returncode == 0 and def_doc.is_file() and sha256_file(cli.doc) == orig_doc_before
          and sha256_file(cli.cache / "generation.json") == receipt_before
          and sha256_file(cli.cache / cli.receipt["rowFile"]) == cli.receipt["integrity"]["rowFileSha256"],
          {"rc": proc_wr.returncode, "stdout": proc_wr.stdout[-300:], "stderr": proc_wr.stderr[-300:]})

    # Production isolation: shipping CLI refuses v3 without fallback.
    if shipping_bin is None or not Path(shipping_bin).is_file():
        skip("C shipping production isolation", "shipping `mad` binary not provided/built")
    else:
        ship = d3b.Mad(Path(shipping_bin))
        ship_sent = cli.case / "shipping.sentinel.html"
        ship_sent.write_bytes(sentinel)
        proc_ship = ship.run(["export", cli.doc.name, "--cached", "--format", "html",
                              "--out", ship_sent.name, "--generation", cli.root_generation, "--json"],
                             cli.case, cli.home)
        ship_payload = {}
        try:
            ship_payload = json.loads(proc_ship.stdout or "{}")
        except Exception:
            pass
        check("C shipping CLI refuses v3 rendered export without fallback or destination replacement",
              proc_ship.returncode != 0 and ship_payload.get("ok") is False
              and ship_sent.read_bytes() == sentinel
              and "99.99" not in (proc_ship.stdout + proc_ship.stderr),
              {"rc": proc_ship.returncode, "payload": ship_payload,
               "sentinelSame": ship_sent.read_bytes() == sentinel})

        # Distributed Apple header boundary (R1.0D5 corrective): a normal
        # external consumer sees the established public delivery surface but
        # cannot select the verified stream-reuse shortcut or construct an
        # internal render binding through installed headers.
        clang_path = shutil.which("clang")
        frameworks_dir = Path(shipping_bin).resolve().parent / "Frameworks"
        if clang_path and sys.platform == "darwin" and (frameworks_dir / "MAD.framework").is_dir():
            consumer_dir = cli.case / "header-boundary"
            consumer_dir.mkdir(exist_ok=True)
            mad_headers = frameworks_dir / "MAD.framework" / "Headers"
            fast_headers = frameworks_dir / "MADSqlite3.framework" / "Headers"
            internal_headers_absent = (not (mad_headers / "MADVerifiedRenderingInternal.h").exists()
                                       and not (fast_headers / "MADDataTableFastInternal.h").exists())
            positive = consumer_dir / "PublicConsumer.m"
            positive.write_text(
                "#import <MAD/MADVerifiedResultDelivery.h>\n"
                "static void probe(MADVerifiedResultDelivery *delivery) {\n"
                "  (void)delivery.documentURLPath;\n"
                "  (void)delivery.publicationId;\n"
                "}\n", encoding="utf-8")
            pos_proc = subprocess.run(
                [clang_path, "-fsyntax-only", "-fobjc-arc", "-F", str(frameworks_dir),
                 "-framework", "Foundation", str(positive)], capture_output=True, text=True, timeout=60)
            setter = consumer_dir / "SetterConsumer.m"
            setter.write_text(
                "#import <MADSqlite3/MADDataTableFast.h>\n"
                "void probe(MADDataTableFast *table) { table.verifiedStreamReusesFreshEpoch = YES; }\n",
                encoding="utf-8")
            setter_proc = subprocess.run(
                [clang_path, "-fsyntax-only", "-fobjc-arc", "-F", str(frameworks_dir),
                 "-framework", "Foundation", "-framework", "MADSqlite3", str(setter)],
                capture_output=True, text=True, timeout=60)
            binding = consumer_dir / "BindingConsumer.m"
            binding.write_text(
                "#import <MAD/MADVerifiedResultDelivery.h>\n"
                "void probe(MADVerifiedResultDelivery *delivery, id document) {\n"
                "  (void)[delivery newRenderBindingForQueryIdentifier:@\"0\" document:document query:nil error:NULL];\n"
                "}\n", encoding="utf-8")
            binding_proc = subprocess.run(
                [clang_path, "-fsyntax-only", "-fobjc-arc", "-F", str(frameworks_dir),
                 "-framework", "Foundation", "-framework", "MAD", str(binding)],
                capture_output=True, text=True, timeout=60)
            binding_out = binding_proc.stderr + binding_proc.stdout
            setter_out = setter_proc.stderr + setter_proc.stdout
            check("C installed Apple headers hide the internal render-binding and stream-reuse controls",
                  internal_headers_absent and pos_proc.returncode == 0
                  and setter_proc.returncode != 0 and "verifiedStreamReusesFreshEpoch" in setter_out
                  and binding_proc.returncode != 0
                  and "newRenderBindingForQueryIdentifier" in binding_out,
                  {"internalHeadersAbsent": internal_headers_absent,
                   "positiveRc": pos_proc.returncode, "positiveOut": (pos_proc.stderr + pos_proc.stdout)[:300],
                   "setterRc": setter_proc.returncode, "setterOut": setter_out[:400],
                   "bindingRc": binding_proc.returncode, "bindingOut": binding_out[:400]})
        else:
            skip("C installed Apple header boundary check", "macOS frameworks or clang unavailable")


# ---------------------------------------------------------------------------
# D. Bounded work, verification amortization and counters
# ---------------------------------------------------------------------------

def section_counters(mad: d3b.Mad, harness: d4.Harness, work: Path):
    f = D5Fixture(mad, harness, work, "D-counters")
    spec = f.reader_spec()
    row_bytes = f.receipt["integrity"]["rowFileBytes"]
    map_bytes = f.receipt["integrity"]["columnMapBytes"]

    proc_cold, cold, _, trace_cold = render_trace(f, spec, "cold-build")
    digest = cold.get("layoutDigest")
    check("D cold verified render builds layout once and records fresh content verification",
          proc_cold.returncode == 0 and cold.get("ok") is True
          and any(t.startswith("build ") for t in trace_cold)
          and len(cold.get("binding", {}).get("consumedEntries") or []) == 1,
          {"trace": trace_cold, "ok": cold.get("ok")})
    view_cold = cold.get("binding", {}).get("consumeView", {})
    check("D cold operation hashes each authoritative row byte once for the fresh observe and map once at open",
          view_cold.get("rowBytesHashedDuringObservation") == row_bytes
          and view_cold.get("reusedCurrentVerification") is False
          and view_cold.get("contentVerified") is True
          and (cold.get("handleTotalsAfterBind") or {}).get("map") == map_bytes
          and (cold.get("handleTotalsAfterBind") or {}).get("row") <= row_bytes * 4
          and (cold.get("handleTotalsAfterBind") or {}).get("snapshot") <= row_bytes,
          {"view": view_cold, "afterBind": cold.get("handleTotalsAfterBind"),
           "rowBytes": row_bytes, "mapBytes": map_bytes})

    trace_single = f.case / "trace-single.tsv"
    trace_single.write_text("", encoding="utf-8")
    proc_s, single, _, _ = render_trace(f, spec, "single-page", render={"pages": [0]})
    trace_r = f.case / "trace-repeat.tsv"
    trace_r.write_text("", encoding="utf-8")
    repeat_pages = [0, 1, 2, 3] * 5
    proc_r, repeat, _, trace_repeat = render_trace(f, spec, "repeated-turns",
                                                   render={"pages": repeat_pages})
    view_s = single.get("binding", {}).get("consumeView", {})
    view_r = repeat.get("binding", {}).get("consumeView", {})
    ab_s = single.get("handleTotalsAfterBind") or {}
    ab_r = repeat.get("handleTotalsAfterBind") or {}
    bc_r = repeat.get("handleBeforeClose") or {}
    ac_r = repeat.get("handleAfterClose") or {}
    check("D repeated page turns reuse the layout and amortize one verification per operation",
          proc_s.returncode == 0 and single.get("ok") is True and single.get("layoutDigest") == digest
          and proc_r.returncode == 0 and repeat.get("ok") is True and repeat.get("layoutDigest") == digest
          and (single.get("layoutTrace") or []) == [f"hit {digest}"]
          and trace_repeat == [f"hit {digest}"]
          and repeat.get("pagesRequested") == repeat_pages and len(repeat.get("pages") or []) == 20
          and repeat.get("pageCount") == 4,
          {"singleTrace": single.get("layoutTrace"), "repeatTrace": trace_repeat,
           "pages": len(repeat.get("pages") or []), "requested": repeat.get("pagesRequested")})
    check("D twenty page turns perform no extra whole-result hash, copy or scan per page",
          view_s.get("rowBytesHashedDuringObservation") == row_bytes
          and view_r.get("rowBytesHashedDuringObservation") == row_bytes
          and view_r.get("reusedCurrentVerification") is False
          and ab_r.get("row") == ab_s.get("row") == bc_r.get("totalRowBytesVerified")
          and ab_r.get("map") == ab_s.get("map") == map_bytes == bc_r.get("totalMapBytesVerified")
          and ab_r.get("snapshot") == ab_s.get("snapshot") == bc_r.get("totalSnapshotBytesCopied")
          and ab_r.get("snapshot") <= row_bytes
          and repeat.get("layoutDigest") == single.get("layoutDigest"),
          {"single": {"view": view_s, "afterBind": ab_s},
           "repeat": {"view": view_r, "afterBind": ab_r,
                      "beforeCloseRow": bc_r.get("totalRowBytesVerified"),
                      "beforeCloseMap": bc_r.get("totalMapBytesVerified"),
                      "beforeCloseSnapshot": bc_r.get("totalSnapshotBytesCopied")},
           "rowBytes": row_bytes, "mapBytes": map_bytes})
    check("D operation release closes leases, snapshots and temporary derived scratch",
          ac_r.get("isClosed") is True and ac_r.get("activeLeaseCount") == 0
          and ac_r.get("leasedConnectionCount") == 0 and ac_r.get("pendingConnectionCount") == 0
          and ac_r.get("snapshotDirectoryExists") is False
          and ac_r.get("hasActivePins") is False
          and repeat.get("deliveryClosed") is True
          and len(derived_files(f.cache)) == 2,
          {"afterClose": ac_r, "deliveryClosed": repeat.get("deliveryClosed"),
           "layoutFiles": len(derived_files(f.cache))})
    # Re-running the identical warm operation reports the same bounded counters (no growth).
    proc_r2, repeat2, _, _ = render_trace(f, spec, "repeated-turns-again", render={"pages": repeat_pages})
    ab_r2 = repeat2.get("handleTotalsAfterBind") or {}
    view_r2 = repeat2.get("binding", {}).get("consumeView", {})
    check("D a second identical twenty-turn operation repeats the same bounded verification cost",
          proc_r2.returncode == 0 and repeat2.get("ok") is True
          and view_r2.get("rowBytesHashedDuringObservation") == row_bytes
          and ab_r2.get("row") == ab_r.get("row") and ab_r2.get("map") == ab_r.get("map")
          and ab_r2.get("snapshot") == ab_r.get("snapshot")
          and len(derived_files(f.cache)) == 2,
          {"view": view_r2, "afterBind": ab_r2})


def _authority_texts(step) -> list:
    if not isinstance(step, dict):
        return []
    page = step.get("page")
    if not isinstance(page, dict):
        return []
    out = []
    for section in page.get("sections", []):
        for row in section.get("rows", []):
            for line in row:
                out.append(line.get("text"))
    return out


def _authority_refused(step) -> bool:
    error = step.get("error") if isinstance(step, dict) else None
    formatter_error = step.get("formatterError") if isinstance(step, dict) else None
    return (isinstance(step, dict) and step.get("pageReturned") is False
            and step.get("ok") is False
            and (isinstance(error, dict) and error.get("code") is not None
                 or isinstance(formatter_error, dict) and formatter_error.get("code") is not None))


def _authority_direct_refused(record) -> bool:
    return (isinstance(record, dict) and record.get("validatedLayoutNil") is True
            and record.get("rowIDsNil") is True
            and record.get("builderNullErrorPageNil") is True
            and isinstance(record.get("formatterError"), dict)
            and record["formatterError"].get("code") is not None)


def section_authority(mad, harness, work):
    """E: one document, formatter and deferred page/print object across A/unbind/B."""
    fixture = D5Fixture(mad, harness, work, "E-authority")
    spec = fixture.reader_spec()
    b_source = fixture.case / "ledger-b.sqlite3"
    shutil.copyfile(fixture.base.source, b_source)
    con = sqlite3.connect(str(b_source))
    con.execute("UPDATE ledger SET amount = ?, region = ? WHERE entry_id = 2001", ("42.42", "R1"))
    con.execute("UPDATE ledger SET amount = ? WHERE entry_id = 2012", ("11.11",))
    con.commit()
    con.close()
    spec["writer"] = dict(d4.WRITER_A)
    spec["sourceSwapFrom"] = str(b_source)
    spec["sourceSwapTo"] = str(fixture.base.source)
    spec_path = fixture.case / "spec-authority.json"
    report_path = fixture.case / "report-authority.json"
    spec_path.write_text(json.dumps(spec), encoding="utf-8")
    proc = subprocess.run([str(harness.binary), "--spec", str(spec_path), "--report", str(report_path),
                           "--render-authority"], cwd=str(fixture.case), env=harness.env(fixture.home),
                          input="", capture_output=True, text=True, timeout=600)
    report = {}
    if report_path.exists():
        try:
            report = json.loads(report_path.read_text(encoding="utf-8"))
        except Exception:
            report = {}
    rec = report.get("renderMode") or {}

    check("E authority sequence completes on one document with A formatted",
          proc.returncode == 0 and report.get("exitStatus") == 0 and rec.get("ok") is True
          and (rec.get("formatA") or {}).get("ok") is True
          and (rec.get("formatA") or {}).get("pageCount", 0) >= 2
          and (rec.get("bindingA") or {}).get("consumedEntries") == ["0"],
          {"rc": proc.returncode, "stderr": proc.stderr[-400:],
           "formatA": rec.get("formatA"), "bindingA": rec.get("bindingA"),
           "error": rec.get("error"), "exception": rec.get("exception")})
    a_first = _authority_texts(rec.get("readAFirst"))
    a_last = _authority_texts(rec.get("readALast"))
    check("E A reads the same and late page with coherent A values",
          rec.get("readAFirst", {}).get("ok") is True and rec.get("readALast", {}).get("ok") is True
          and "30.37" in a_first and "1155.36" in a_last and "74.13" in a_last,
          {"first": a_first[:20], "last": a_last[:20]})

    check("E ordinary result is restored/current after unbinding A and no binding remains",
          rec.get("currentBindingAfterUnbindA", {}).get("present") is False
          and rec.get("ordinaryResultPresent") is True
          and rec.get("ordinaryResultIsCurrent") is True,
          {"current": rec.get("currentBindingAfterUnbindA"),
           "ordinary": rec.get("ordinaryResultPresent"), "currentResult": rec.get("ordinaryResultIsCurrent"),
           "ordinaryError": rec.get("ordinaryError")})
    check("E same and late page requests after unbind are refused (error and error:NULL paths)",
          _authority_refused(rec.get("readAFirstStaleUnbound"))
          and _authority_refused(rec.get("readALastStaleUnbound"))
          and _authority_direct_refused(rec.get("directStaleUnbound")),
          {"first": rec.get("readAFirstStaleUnbound"), "last": rec.get("readALastStaleUnbound"),
           "direct": rec.get("directStaleUnbound")})
    if sys.platform == "darwin" and rec.get("printAHealthy") is not None:
        healthy_print = rec.get("printAHealthy") or {}
        stale_print = rec.get("printStaleUnbound") or {}
        check("E deferred print object draws A, then refuses the stale late page via void callback",
              healthy_print.get("drawUnavailable") is False
              and healthy_print.get("pageRecorded") is True and healthy_print.get("errorAfter") is None
              and stale_print.get("pageRecorded") is False
              and isinstance(stale_print.get("errorAfter"), dict)
              and isinstance(rec.get("printRendererErrorAfterUnbind"), dict)
              and (rec.get("printBuildSequence") or []) == [0, max((rec.get("formatA") or {}).get("pageCount", 1) - 1, 0)],
              {"healthy": healthy_print, "stale": stale_print,
               "rendererError": rec.get("printRendererErrorAfterUnbind"),
               "sequence": rec.get("printBuildSequence")})
    else:
        skip("E deferred print object stale-page refusal", "MADPrintPageRenderer is Apple-only")

    pub = rec.get("publishB") or {}
    writer_result = pub.get("writerResult") if isinstance(pub.get("writerResult"), dict) else {}
    check("E distinguishable publication B commits in-process",
          (rec.get("sourceSwap") or {}).get("ok") is True and pub.get("ok") is True
          and writer_result.get("outcome") == "committed"
          and (rec.get("bindingB") or {}).get("isActive") is True
          and (rec.get("bindingB") or {}).get("consumedEntries") == ["0"]
          and (rec.get("bindingB") or {}).get("generation") != (rec.get("bindingA") or {}).get("generation"),
          {"swap": rec.get("sourceSwap"), "publishB": pub, "bindingB": rec.get("bindingB")})
    check("E stale A pages are refused after B is bound to the same role without reformatting",
          rec.get("currentBindingWithB", {}).get("present") is True
          and _authority_refused(rec.get("readAFirstStaleBindingB"))
          and _authority_refused(rec.get("readALastStaleBindingB"))
          and _authority_direct_refused(rec.get("directStaleBindingB")),
          {"current": rec.get("currentBindingWithB"),
           "first": rec.get("readAFirstStaleBindingB"),
           "last": rec.get("readALastStaleBindingB"), "direct": rec.get("directStaleBindingB")})

    digest_a = (rec.get("formatA") or {}).get("digest")
    format_b = rec.get("formatB") or {}
    digest_b = format_b.get("digest")
    b_first = _authority_texts(rec.get("readBFirst"))
    b_last = _authority_texts(rec.get("readBLast"))
    check("E a newly formatted B pass succeeds with a distinct identity and coherent B values",
          format_b.get("ok") is True and bool(digest_b) and digest_b != digest_a
          and rec.get("readBFirst", {}).get("ok") is True and rec.get("readBLast", {}).get("ok") is True
          and "42.42" in b_first and "252.67" in b_first
          and "11.11" in b_last and "1104.39" in b_last
          and "30.37" not in b_first and "90.37" not in b_first
          and "74.13" not in b_last and "1155.36" not in b_last,
          {"formatB": format_b, "first": b_first[:24], "last": b_last[:24], "digestA": digest_a})
    warm_b = rec.get("formatBWarm") or {}
    check("E warm reuse after the authorized B format hits B's layout and reads B values",
          warm_b.get("ok") is True and (warm_b.get("trace") or []) == [f"hit {digest_b}"]
          and rec.get("readBFirstWarm", {}).get("ok") is True
          and "42.42" in _authority_texts(rec.get("readBFirstWarm")),
          {"formatBWarm": warm_b, "texts": _authority_texts(rec.get("readBFirstWarm"))[:20]})

    ordinary_format = rec.get("formatOrdinary") or {}
    ordinary_first = _authority_texts(rec.get("readOrdinaryFirst"))
    ordinary_last = _authority_texts(rec.get("readOrdinaryLast"))
    check("E unbinding B restores the ordinary result and ordinary unbound rendering works",
          rec.get("currentBindingAfterUnbindB", {}).get("present") is False
          and rec.get("ordinaryRestoredAfterUnbindB") is True
          and ordinary_format.get("ok") is True and rec.get("ordinaryPageCount", 0) >= 1
          and rec.get("readOrdinaryFirst", {}).get("ok") is True
          and "999.99" in ordinary_first and any("Z9" in (t or "") for t in ordinary_first)
          and "30.37" not in ordinary_first and "42.42" not in ordinary_first
          and "42.42" not in ordinary_last and "30.37" not in ordinary_last,
          {"formatOrdinary": ordinary_format, "first": ordinary_first[:20], "last": ordinary_last[:20]})

    format_b2 = rec.get("formatB2") or {}
    check("E ordinary pages are refused when B is rebound without reformatting, then a new B format works",
          (rec.get("bindingB2") or {}).get("isActive") is True
          and _authority_refused(rec.get("readOrdinaryFirstStaleBindingB2"))
          and _authority_refused(rec.get("readOrdinaryLastStaleBindingB2"))
          and _authority_direct_refused(rec.get("directStaleBindingB2"))
          and format_b2.get("ok") is True and (format_b2.get("trace") or []) == [f"hit {digest_b}"]
          and rec.get("readB2First", {}).get("ok") is True
          and "42.42" in _authority_texts(rec.get("readB2First"))
          and "1104.39" in _authority_texts(rec.get("readB2Last")),
          {"staleFirst": rec.get("readOrdinaryFirstStaleBindingB2"),
           "staleLast": rec.get("readOrdinaryLastStaleBindingB2"),
           "direct": rec.get("directStaleBindingB2"), "formatB2": format_b2,
           "texts": _authority_texts(rec.get("readB2First"))[:20]})

    format_a2 = rec.get("formatA2") or {}
    check("E a new authorized A format reuses A's warm layout, and handle close refuses later pages",
          (rec.get("bindingA2") or {}).get("isActive") is True
          and format_a2.get("ok") is True and (format_a2.get("trace") or []) == [f"hit {digest_a}"]
          and rec.get("readA2First", {}).get("ok") is True
          and "30.37" in _authority_texts(rec.get("readA2First"))
          and _authority_refused(rec.get("readA2AfterHandleClose"))
          and _authority_direct_refused(rec.get("directAfterHandleClose")),
          {"formatA2": format_a2, "stale": rec.get("readA2AfterHandleClose"),
           "direct": rec.get("directAfterHandleClose"),
           "texts": _authority_texts(rec.get("readA2First"))[:20]})
    check("E authority sequence closes handles and leaves no active binding",
          rec.get("bindingAfterCleanup", {}).get("present") is False
          and _handles_clean(report),
          {"binding": rec.get("bindingAfterCleanup"), "handles": report.get("handles"),
           "metrics": rec.get("metricsAfter")})


def _export_files_in(directory: Path) -> list:
    return sorted(p.name for p in directory.iterdir()
                  if p.name.startswith(".mad-export-") or p.name.startswith(".mad-serve-")
                  or p.name.startswith("mad-report-") or p.name.startswith("mad-serve-"))


def _serve_exception_scenario(mad, harness, fixture, spec, scenario: str, capture: bool):
    sentinel = b"F SERVE EXPORT SENTINEL\n"
    tag = f"d5-serve-throw-{scenario}-{'capture' if capture else 'dest'}"
    dest = fixture.case / f"throw-{scenario}-{'capture' if capture else 'dest'}.html"
    if not capture:
        dest.write_bytes(sentinel)
    result = {"scenario": scenario, "capture": capture}
    with d4.ServeHarness(harness, fixture.case, fixture.home, spec, tag,
                         extra_env={"MAD_TEST_SERVE_EXPORT_THROW_ONCE": scenario}) as serve:
        report_path = serve.report_path
        opened = serve_open(serve, fixture.doc)
        handle = (opened.get("result") or {}).get("handle")
        base_tmp = sorted(p.name for p in (fixture.home / "tmp").iterdir())
        base_cache = sorted(p.name for p in fixture.cache.iterdir())
        params = {"handle": handle, "format": "html"}
        if not capture:
            params["path"] = str(dest)
        first = serve.request("export", params)
        result["first"] = first
        after_tmp = sorted(p.name for p in (fixture.home / "tmp").iterdir())
        result["tmp_new_after_exception"] = [n for n in after_tmp if n not in base_tmp]
        result["staged_after_exception"] = _export_files_in(fixture.case)
        result["sentinel_same"] = (not capture and dest.read_bytes() == sentinel) if dest.exists() else capture
        result["cache_after_exception"] = sorted(p.name for p in fixture.cache.iterdir())
        retry = serve.request("export", params)
        result["retry"] = retry
        retry_result = retry.get("result") or {}
        result["retry_generation_ok"] = retry.get("ok") is True and retry_result.get("generation") == fixture.root_generation
        if capture:
            data = retry_result.get("data") or ""
            result["retry_values_ok"] = "1155.36" in data and "30.37" in data
        else:
            text = dest.read_text(encoding="utf-8", errors="replace") if dest.is_file() else ""
            result["retry_values_ok"] = dest.is_file() and dest.stat().st_size > 0 and "1155.36" in text and "30.37" in text
        after_retry_tmp = sorted(p.name for p in (fixture.home / "tmp").iterdir())
        result["tmp_new_after_retry"] = [n for n in after_retry_tmp if n not in base_tmp]
        result["staged_after_retry"] = _export_files_in(fixture.case)
        result["cache_after_retry"] = sorted(p.name for p in fixture.cache.iterdir())
        result["cache_unchanged"] = (result["cache_after_exception"] == base_cache
                                     and result["cache_after_retry"] == base_cache)
        serve.request("close", {"handle": handle})
    report = {}
    if report_path.exists():
        try:
            report = json.loads(report_path.read_text(encoding="utf-8"))
        except Exception:
            report = {}
    result["handles_clean"] = _handles_clean(report)
    result["handles"] = report.get("handles")
    result["metrics"] = {"tempRenderDirs": report.get("stagingDiagnostics"),
                         "maxRSSKiB": report.get("maxRSSKiB")}
    return result


def section_serve_export_exception_safety(mad, harness, work):
    """F: MADCLIServeExport cleans up on injected exceptions and retries in-process."""
    fixture = D5Fixture(mad, harness, work, "F-serve-cleanup")
    spec = fixture.reader_spec()
    try:
        after_install = _serve_exception_scenario(mad, harness, fixture, spec, "after_install", False)
        first = after_install.get("first") or {}
        error = first.get("error") if isinstance(first.get("error"), dict) else {}
        check("F serve export exception after binding install returns an error and cleans up",
              first.get("ok") is False and "Injected serve export exception at after_install" in str(error.get("message") or "")
              and after_install.get("sentinel_same") is True
              and not after_install.get("staged_after_exception")
              and not after_install.get("tmp_new_after_exception"),
              {k: after_install.get(k) for k in ("first", "sentinel_same", "staged_after_exception",
                                                  "tmp_new_after_exception", "cache_after_exception")})
        check("F same-process retry after binding-install exception succeeds with correct values",
              after_install.get("retry_generation_ok") is True and after_install.get("retry_values_ok") is True
              and not after_install.get("staged_after_retry")
              and not after_install.get("tmp_new_after_retry")
              and after_install.get("cache_unchanged") is True,
              {k: after_install.get(k) for k in ("retry_generation_ok", "retry_values_ok",
                                                  "staged_after_retry", "tmp_new_after_retry", "cache_unchanged")})
        check("F handles return to baseline after binding-install exception retry",
              after_install.get("handles_clean") is True,
              {"handles": after_install.get("handles")})
    except Exception as exc:
        check("F serve export after_install exception scenario", False, repr(exc))
    try:
        during = _serve_exception_scenario(mad, harness, fixture, spec, "during_output", False)
        first = during.get("first") or {}
        error = first.get("error") if isinstance(first.get("error"), dict) else {}
        check("F serve export exception during staged output preserves destination and removes staging",
              first.get("ok") is False and "Injected serve export exception at during_output" in str(error.get("message") or "")
              and during.get("sentinel_same") is True
              and not during.get("staged_after_exception")
              and not during.get("tmp_new_after_exception"),
              {k: during.get(k) for k in ("first", "sentinel_same", "staged_after_exception",
                                           "tmp_new_after_exception", "cache_after_exception")})
        check("F same-process retry after staged-output exception succeeds with correct values",
              during.get("retry_generation_ok") is True and during.get("retry_values_ok") is True
              and not during.get("staged_after_retry")
              and not during.get("tmp_new_after_retry")
              and during.get("cache_unchanged") is True,
              {k: during.get(k) for k in ("retry_generation_ok", "retry_values_ok",
                                           "staged_after_retry", "tmp_new_after_retry", "cache_unchanged")})
        check("F handles return to baseline after staged-output exception retry",
              during.get("handles_clean") is True, {"handles": during.get("handles")})
    except Exception as exc:
        check("F serve export during_output exception scenario", False, repr(exc))
    try:
        capture = _serve_exception_scenario(mad, harness, fixture, spec, "during_output", True)
        first = capture.get("first") or {}
        error = first.get("error") if isinstance(first.get("error"), dict) else {}
        check("F serve capture exception cleans temporary output and preserves retry",
              first.get("ok") is False and "Injected serve export exception at during_output" in str(error.get("message") or "")
              and not capture.get("tmp_new_after_exception")
              and capture.get("retry_generation_ok") is True and capture.get("retry_values_ok") is True
              and not capture.get("tmp_new_after_retry")
              and capture.get("cache_unchanged") is True
              and capture.get("handles_clean") is True,
              {k: capture.get(k) for k in ("first", "tmp_new_after_exception", "retry_generation_ok",
                                            "retry_values_ok", "tmp_new_after_retry", "cache_unchanged", "handles")})
    except Exception as exc:
        check("F serve capture exception scenario", False, repr(exc))


def _response_observations(path: Path) -> list:
    if not path.is_file():
        return []
    rows = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        row = {}
        for part in line.split():
            if "=" in part:
                key, value = part.split("=", 1)
                row[key] = value
        if row:
            rows.append(row)
    return rows


def _observations_clean(rows) -> bool:
    keys = ("cleanupPending", "binding", "source", "temp", "staged")
    return bool(rows) and all(all(row.get(key) == "0" for key in keys) for row in rows)


def _tmp_names(home: Path) -> list:
    tmp = home / "tmp"
    return sorted(p.name for p in tmp.iterdir()) if tmp.is_dir() else []


def _export_tmp_remnants(home: Path, base: list) -> list:
    # Export-owned temporary/scratch names only: capture temporary files
    # (mad-serve-*) and formatter scratch directories (mad-report-*).  Session
    # documents and verified handles legitimately create mad-headless-* and
    # mad-verified-* directories under the same temporary directory and remove
    # them when closed; they are not owned by MADCLIServeExportCleanup.
    return [n for n in _tmp_names(home)
            if n not in base and (n.startswith("mad-serve-") or n.startswith("mad-report-"))]


def section_export_response_ordering(mad, harness, work):
    """G: ordinary serve export failures release owned resources before the error response."""
    sentinel = b"G SERVE EXPORT SENTINEL\n"

    # A. Natural ordinary failure after verified render binding acquisition:
    # node-scoped json-report has no node render path; the exporter refuses with an NSError.
    composed = D5Fixture(mad, harness, work, "G-response-node", composed=True)
    child_qid = int(composed.query_layouts["inventory"])
    node_spec = composed.reader_spec()
    obs_node = composed.case / "g-obs-node.txt"
    node_dir = composed.case / "g-node"
    node_dir.mkdir()
    node_dest = node_dir / "sentinel.json"
    node_dest.write_bytes(sentinel)
    node_retry = node_dir / "retry.html"
    node_result = {}
    try:
        with d4.ServeHarness(harness, composed.case, composed.home, node_spec, "g-order-node",
                             extra_env={"MAD_TEST_SERVE_EXPORT_OBSERVE": str(obs_node)}) as serve:
            base_tmp = _tmp_names(composed.home)
            opened = serve_open(serve, composed.doc)
            handle = (opened.get("result") or {}).get("handle")
            first = serve.request("export", {"handle": handle, "format": "json-report",
                                             "path": str(node_dest), "query": child_qid})
            tmp_new_after = _export_tmp_remnants(composed.home, base_tmp)
            staged_after = _export_files_in(node_dir)
            sentinel_same = node_dest.read_bytes() == sentinel if node_dest.is_file() else False
            obs_after_error = _response_observations(obs_node)
            retry = serve_export(serve, handle, "html", path=node_retry)
            retry_result = retry.get("result") or {}
            retry_text = node_retry.read_text(encoding="utf-8", errors="replace") if node_retry.is_file() else ""
            close_resp = serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
        report_path = composed.case / "serve-report-g-order-node.json"
        report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {}
        obs_final = _response_observations(obs_node)
        node_ok = (opened.get("ok") is True and first.get("ok") is False
                   and (first.get("error") or {}).get("code") == 5
                   and (first.get("error") or {}).get("message") == "The verified result could not be used."
                   and sentinel_same and not staged_after and not tmp_new_after
                   and _observations_clean(obs_after_error)
                   and retry.get("ok") is True and retry_result.get("generation") == composed.root_generation
                   and len(retry_text) > 0 and not _export_files_in(node_dir)
                   and _observations_clean(obs_final) and _handles_clean(report))
        node_result = {"opened": opened.get("ok"), "first": first, "sentinelSame": sentinel_same,
                       "stagedAfter": staged_after, "tmpNewAfter": tmp_new_after,
                       "obsAfterError": obs_after_error, "retryOk": retry.get("ok"),
                       "retryGeneration": retry_result.get("generation"),
                       "obsFinal": obs_final, "close": close_resp, "handles": report.get("handles")}
        check("G node-scoped refusal cleans up before the error response is observable", node_ok, node_result)
    except Exception as exc:
        check("G node-scoped refusal scenario", False, repr(exc))

    # B. Late ordinary finalization failure after staged output/scratch are written.
    grouped = D5Fixture(mad, harness, work, "G-response-publish", layout_kind="grouped")
    grouped_spec = grouped.reader_spec()
    obs_pub = grouped.case / "g-obs-publish.txt"
    pub_dir = grouped.case / "g-publish"
    pub_dir.mkdir()
    pub_sentinel = pub_dir / "sentinel.html"
    pub_sentinel.write_bytes(sentinel)
    pub_retry = pub_dir / "retry.html"
    try:
        with d4.ServeHarness(harness, grouped.case, grouped.home, grouped_spec, "g-order-publish",
                             extra_env={"MAD_TEST_SERVE_EXPORT_OBSERVE": str(obs_pub),
                                        "MAD_TEST_SERVE_EXPORT_FAIL_ONCE": "publish"}) as serve:
            opened = serve_open(serve, grouped.doc)
            handle = (opened.get("result") or {}).get("handle")
            base_tmp = _tmp_names(grouped.home)
            first = serve_export(serve, handle, "html", path=pub_sentinel)
            tmp_new_after = _export_tmp_remnants(grouped.home, base_tmp)
            staged_after = _export_files_in(pub_dir)
            sentinel_same = pub_sentinel.read_bytes() == sentinel if pub_sentinel.is_file() else False
            obs_after_error = _response_observations(obs_pub)
            retry = serve_export(serve, handle, "html", path=pub_retry)
            retry_result = retry.get("result") or {}
            retry_text = pub_retry.read_text(encoding="utf-8", errors="replace") if pub_retry.is_file() else ""
            tmp_new_retry = _export_tmp_remnants(grouped.home, base_tmp)
            staged_retry = _export_files_in(pub_dir)
            serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
        report_path = grouped.case / "serve-report-g-order-publish.json"
        report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {}
        obs_final = _response_observations(obs_pub)
        pub_ok = (opened.get("ok") is True and first.get("ok") is False
                  and (first.get("error") or {}).get("code") == 5
                  and "injected finalization failure" in str((first.get("error") or {}).get("message") or "")
                  and sentinel_same and not staged_after and not tmp_new_after
                  and _observations_clean(obs_after_error)
                  and retry.get("ok") is True and retry_result.get("generation") == grouped.root_generation
                  and "1155.36" in retry_text and "30.37" in retry_text
                  and not staged_retry and not tmp_new_retry
                  and _observations_clean(obs_final) and _handles_clean(report))
        check("G finalization failure cleans staged output and scratch before the error response", pub_ok,
              {"opened": opened.get("ok"), "first": first, "sentinelSame": sentinel_same,
               "stagedAfter": staged_after, "tmpNewAfter": tmp_new_after,
               "obsAfterError": obs_after_error, "retryOk": retry.get("ok"),
               "retryGeneration": retry_result.get("generation"), "has1155": "1155.36" in retry_text,
               "has3037": "30.37" in retry_text, "stagedRetry": staged_retry,
               "tmpNewRetry": tmp_new_retry, "obsFinal": obs_final, "handles": report.get("handles")})
    except Exception as exc:
        check("G finalization failure scenario", False, repr(exc))

    # C. Late ordinary capture failure after the exporter wrote its temporary output/scratch.
    obs_cap = grouped.case / "g-obs-capture.txt"
    try:
        cap_opened = None
        with d4.ServeHarness(harness, grouped.case, grouped.home, grouped_spec, "g-order-capture",
                             extra_env={"MAD_TEST_SERVE_EXPORT_OBSERVE": str(obs_cap),
                                        "MAD_TEST_SERVE_EXPORT_FAIL_ONCE": "capture"}) as serve:
            cap_opened = serve_open(serve, grouped.doc)
            handle = (cap_opened.get("result") or {}).get("handle")
            base_tmp = _tmp_names(grouped.home)
            first = serve.request("export", {"handle": handle, "format": "html"})
            tmp_new_after = _export_tmp_remnants(grouped.home, base_tmp)
            obs_after_error = _response_observations(obs_cap)
            retry = serve.request("export", {"handle": handle, "format": "html"})
            retry_result = retry.get("result") or {}
            retry_data = retry_result.get("data") or ""
            tmp_new_retry = _export_tmp_remnants(grouped.home, base_tmp)
            serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
        report_path = grouped.case / "serve-report-g-order-capture.json"
        report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {}
        obs_final = _response_observations(obs_cap)
        cap_ok = (cap_opened.get("ok") is True and first.get("ok") is False
                  and (first.get("error") or {}).get("code") == 5
                  and "did not produce readable text output" in str((first.get("error") or {}).get("message") or "")
                  and not tmp_new_after and _observations_clean(obs_after_error)
                  and retry.get("ok") is True and retry_result.get("generation") == grouped.root_generation
                  and "1155.36" in retry_data and "30.37" in retry_data
                  and not tmp_new_retry and _observations_clean(obs_final) and _handles_clean(report))
        check("G capture failure cleans temporary output and scratch before the error response", cap_ok,
              {"opened": cap_opened.get("ok"), "first": first, "tmpNewAfter": tmp_new_after,
               "obsAfterError": obs_after_error, "retryOk": retry.get("ok"),
               "retryGeneration": retry_result.get("generation"),
               "has1155": "1155.36" in retry_data, "has3037": "30.37" in retry_data,
               "tmpNewRetry": tmp_new_retry, "obsFinal": obs_final, "handles": report.get("handles")})
    except Exception as exc:
        check("G capture failure scenario", False, repr(exc))

    # D. Early error before the guard exists: no cleanup pending, no artifacts, valid retry.
    obs_early = grouped.case / "g-obs-early.txt"
    early_dir = grouped.case / "g-early"
    early_dir.mkdir()
    early_dest = early_dir / "sentinel.html"
    early_dest.write_bytes(sentinel)
    try:
        with d4.ServeHarness(harness, grouped.case, grouped.home, grouped_spec, "g-order-early",
                             extra_env={"MAD_TEST_SERVE_EXPORT_OBSERVE": str(obs_early)}) as serve:
            opened = serve_open(serve, grouped.doc)
            handle = (opened.get("result") or {}).get("handle")
            base_tmp = _tmp_names(grouped.home)
            first = serve_export(serve, handle, "not-a-format", path=early_dest)
            tmp_new_after = _export_tmp_remnants(grouped.home, base_tmp)
            sentinel_same = early_dest.read_bytes() == sentinel if early_dest.is_file() else False
            obs_after_error = _response_observations(obs_early)
            retry = serve_export(serve, handle, "html", path=early_dir / "retry.html")
            serve.request("close", {"handle": handle})
            serve.request("shutdown", {})
        report_path = grouped.case / "serve-report-g-order-early.json"
        report = json.loads(report_path.read_text(encoding="utf-8")) if report_path.is_file() else {}
        obs_final = _response_observations(obs_early)
        early_ok = (opened.get("ok") is True and first.get("ok") is False
                    and (first.get("error") or {}).get("code") == 1
                    and sentinel_same and not tmp_new_after
                    and _observations_clean(obs_after_error)
                    and retry.get("ok") is True and not _export_files_in(early_dir)
                    and _observations_clean(obs_final) and _handles_clean(report))
        check("G early error before guard creation emits clean response and permits retry", early_ok,
              {"first": first, "sentinelSame": sentinel_same, "tmpNewAfter": tmp_new_after,
               "obsAfterError": obs_after_error, "retryOk": retry.get("ok"),
               "obsFinal": obs_final, "handles": report.get("handles")})
    except Exception as exc:
        check("G early error scenario", False, repr(exc))


def configure_platform_fonts(mad_bin: Path):
    if os.name == "nt" and not os.environ.get("MAD_FONTS_DIR"):
        candidate = mad_bin.resolve().parent / "fonts"
        if (candidate / "LiberationSans-Regular.ttf").is_file():
            os.environ["MAD_FONTS_DIR"] = str(candidate)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    parser.add_argument("--harness", default=os.environ.get("MAD_HARNESS_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli-test-hooks/mad-verified-delivery-harness"))
    parser.add_argument("--work", default=None)
    parser.add_argument("--sections", default="A")
    parser.add_argument("--shipping", default=os.environ.get("MAD_SHIPPING_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    args = parser.parse_args()
    mad_bin = Path(args.mad)
    harness_bin = Path(args.harness)
    if not mad_bin.is_file() or not harness_bin.is_file():
        print(f"missing binary: mad={mad_bin} harness={harness_bin}", file=sys.stderr)
        return 2
    configure_platform_fonts(mad_bin)
    mad = d3b.Mad(mad_bin)
    harness = d4.Harness(harness_bin)
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-r10d5-"))
    work.mkdir(parents=True, exist_ok=True)
    sections = args.sections.upper().replace(" ", "").split(",")
    wanted = set(sections)
    if "ALL" in wanted:
        wanted = {"A", "A4", "B", "C", "D", "E", "F", "G"}
    if "A" in wanted:
        section_positive_and_mutation(mad, harness, work)
    if "A4" in wanted:
        section_damage_states(mad, harness, work)
    if "B" in wanted:
        section_identity_and_ownership(mad, harness, work)
    if "C" in wanted:
        section_delivery(mad, harness, work, shipping_bin=Path(args.shipping) if args.shipping else None)
    if "D" in wanted:
        section_counters(mad, harness, work)
    if "E" in wanted:
        section_authority(mad, harness, work)
    if "F" in wanted:
        section_serve_export_exception_safety(mad, harness, work)
    if "G" in wanted:
        section_export_response_ordering(mad, harness, work)
    print(f"\n{PASS} passed, {FAIL} failed, {SKIP} skipped")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
