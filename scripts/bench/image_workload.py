#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Repeatable opt-in report-element image workload for a built Release `mad` CLI.

Creates a small synthetic SQLite source and three documents with identical
layout, paper and page settings: no images, a repeated logo (one PNG in the
page header and four detail placements of the same PNG), and five distinct
PNG resources in the same placements.  It measures, with one warm-up and
repeats per cell:

  refresh             mad refresh (acquisition + materialization + publication)
  export_json_report  cached render (page walk to json-report)
  export_html         cached render + HTML facsimile with inline PNG data URIs
  export_pdf          cached render + Cairo PDF with embedded PNG images
  export_csv          cached data-only export (no page render) as a control

Each timed sample uses a fresh work directory and CFFIXED_USER_HOME.  Wall
time, child user/system CPU and peak RSS come from os.wait4; output bytes,
page count and output digests come from the artifact after the timed interval.
A sampler records the observed peak of TMPDIR/working files every 5 ms and
flags leftover staging files (sampling can miss shorter transient spikes; the
report records that limitation).  Output correctness is validated outside the
timed interval; any mismatch or oversized output stops the run.

Usage:
  python3 -I scripts/bench/image_workload.py \
      --mad /path/to/release/mad --out /tmp/mad-image-workload \
      [--rows 100,1000] [--runs 3] [--warmup 1]

The Release `mad` binary and all generated artifacts stay outside the
repository.  The Linux headless CLI has no Core Graphics text/image drawing;
the Apple PDF path is not exercised by this harness.
"""

import argparse
import atexit
import base64
import csv
import hashlib
import importlib.util
import json
import os
import platform
import re
import shutil
try:
    import resource
except ImportError:  # POSIX-only file-size limiter; non-POSIX still checks after exit
    resource = None
import signal
import sqlite3
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zlib
from decimal import Decimal
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MODES = ("none", "repeated", "distinct")
ALL_MODES = MODES + ("photo", "transparent", "sizes", "rotating", "oversized")
OPERATIONS = (
    "refresh",
    "export_json_report",
    "export_html",
    "export_pdf",
    "export_csv",
)
EXPORT_FORMATS = {
    "export_json_report": "json-report",
    "export_html": "html",
    "export_pdf": "pdf",
    "export_csv": "csv",
}
IMAGE_WIDTH = 64
IMAGE_HEIGHT = 64
RASTER_SCALE = 2.0
ROTATING_COUNT = 40
ROTATING_IMAGE_SIZE = 16


def _load_pdf_structure():
	spec = importlib.util.spec_from_file_location(
		"mad_pdf_structure", Path(__file__).resolve().with_name("pdf_structure.py"))
	module = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(module)
	return module


pdf_structure = _load_pdf_structure()
COLOURS = (
    (220, 40, 40),
    (40, 160, 60),
    (30, 80, 210),
    (230, 160, 20),
    (140, 40, 180),
)


class ValidationError(RuntimeError):
    pass


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


class RasterOracleUnavailable(RuntimeError):
    pass


_RASTER_DIRECTORY = None
_RASTER_BINARY = None


def _cleanup_raster_helper():
    global _RASTER_DIRECTORY
    if _RASTER_DIRECTORY is not None:
        shutil.rmtree(_RASTER_DIRECTORY, ignore_errors=True)
        _RASTER_DIRECTORY = None


def raster_oracle_available():
    return sys.platform == "darwin" and shutil.which("swiftc") is not None


def _compile_raster_helper():
    global _RASTER_DIRECTORY, _RASTER_BINARY
    if _RASTER_BINARY is not None:
        return _RASTER_BINARY
    if not raster_oracle_available():
        raise RasterOracleUnavailable("PDFKit raster verification needs macOS swiftc")
    source = Path(__file__).resolve().with_name("pdf_raster.swift")
    if not source.is_file():
        raise RasterOracleUnavailable("pdf_raster.swift is missing")
    _RASTER_DIRECTORY = tempfile.mkdtemp(prefix="mad-image-raster-")
    atexit.register(_cleanup_raster_helper)
    binary = Path(_RASTER_DIRECTORY) / "pdf_raster"
    process = subprocess.run(
        ["swiftc", "-O", str(source), "-o", str(binary)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=240)
    if process.returncode != 0 or not binary.is_file():
        detail = process.stderr.decode("utf-8", "replace").strip()
        _cleanup_raster_helper()
        raise RasterOracleUnavailable("could not compile pdf_raster: %s" % detail[:500])
    _RASTER_BINARY = binary
    return binary


def render_pdf_pages(path, outdir, scale=RASTER_SCALE, pages=None):
    binary = _compile_raster_helper()
    outdir = Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    command = [str(binary), str(path), str(outdir), "--scale", str(scale)]
    if pages is not None:
        command += ["--pages", ",".join(str(index) for index in pages)]
    process = subprocess.run(
        command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300)
    if process.returncode != 0:
        detail = process.stderr.decode("utf-8", "replace").strip()
        raise RasterOracleUnavailable("pdf_raster failed: %s" % detail[:500])
    try:
        return json.loads(process.stdout.decode("utf-8"))
    except json.JSONDecodeError as error:
        raise RasterOracleUnavailable("pdf_raster returned invalid JSON: %s" % error)


def raster_page_selection(page_count):
    if page_count <= 4:
        return list(range(page_count))
    return sorted({0, page_count // 2, page_count - 1})


def compare_raster_pages(baseline_render, candidate_render, page_indices):
    baseline_pages = {item["index"]: item for item in baseline_render["pages"]}
    candidate_pages = {item["index"]: item for item in candidate_render["pages"]}
    mismatches = []
    for index in page_indices:
        base = baseline_pages.get(index)
        cand = candidate_pages.get(index)
        if base is None or cand is None:
            mismatches.append({"index": index, "reason": "page was not rendered"})
        elif base["sha256"] != cand["sha256"]:
            mismatches.append({"index": index, "baseline": base["sha256"], "candidate": cand["sha256"]})
    if mismatches:
        raise ValidationError("raster pages differ from baseline: %s" % mismatches)
    return [index for index in page_indices]


def _png_sample_points(width, height):
    """Block-centre sample points for the generated 8-pixel mosaic patterns."""
    if width < 16 or height < 16:
        return [(width // 2, height // 2)]
    xs = sorted({min(max(4, 0), width - 1), width // 2 + 4, width - 4})
    ys = sorted({min(max(4, 0), height - 1), height // 2 + 4, height - 4})
    # Ensure every point is inside an 8-pixel block centre for multiples of 8.
    points = []
    for x in xs:
        for y in ys:
            if 0 <= x < width and 0 <= y < height:
                points.append((x, y))
    return sorted(set(points))


def _expected_composited_color(rows, channels, x, y):
    pixel = rows[y][x * channels:(x + 1) * channels]
    if channels == 3:
        return tuple(pixel[:3])
    if channels == 4:
        r, g, b, a = pixel
        return tuple((channel * a + 255 * (255 - a) + 127) // 255 for channel in (r, g, b))
    value = pixel[0]
    return (value, value, value)


def validate_raster_geometry(render, assignments, pngs, mode, allowed_frames=None, tolerance=32):
    """Independent visible-output check against the fixture definitions.

    Samples each expected placement inside its contain-fit rectangle at
    block-centre source pixels and checks the rasterized color (including
    orientation and alpha over the white page).  When the report's line frames
    are supplied, every non-white pixel must lie inside one of those expected
    frames (plus a 2-pixel antialias margin), which catches oversize or
    misplaced image draws that a plausible resource count would not expose.
    """
    if mode == "none":
        for page in render["pages"]:
            raw = Path(page["rgba"]).read_bytes()
            width, height = page["width"], page["height"]
            if len(raw) != width * height * 4:
                raise ValidationError("raw raster size does not match page dimensions")
            if allowed_frames is None:
                for y in range(0, height, 7):
                    for x in range(0, width, 7):
                        offset = (y * width + x) * 4
                        if raw[offset:offset + 3] != b"\xff\xff\xff":
                            raise ValidationError("no-image page %d has non-white pixels" % page["index"])
        return {"sampled_points": 0}
    decoded_pngs = []
    for png in pngs:
        decoded_pngs.append(decode_png_pixels(png))
    scale = float(render["scale"])
    sampled = 0
    for page_index, entries in enumerate(assignments):
        page = next((item for item in render["pages"] if item["index"] == page_index), None)
        if page is None:
            raise ValidationError("raster page %d was not rendered" % page_index)
        raw = Path(page["rgba"]).read_bytes()
        width_px, height_px = page["width"], page["height"]
        if len(raw) != width_px * height_px * 4:
            raise ValidationError("raw raster size does not match page dimensions")
        for entry in entries:
            frame = entry["frame"]
            png_index = entry["png_index"]
            img_w, img_h, channels, _color_type, rows = decoded_pngs[png_index]
            fit = min(frame[2] / img_w, frame[3] / img_h)
            drawn_w, drawn_h = img_w * fit, img_h * fit
            left = frame[0] + (frame[2] - drawn_w) / 2.0
            top = frame[1] + (frame[3] - drawn_h) / 2.0
            for sx, sy in _png_sample_points(img_w, img_h):
                px = int(round((left + (sx + 0.5) / img_w * drawn_w) * scale))
                py = int(round((top + (sy + 0.5) / img_h * drawn_h) * scale))
                if not (0 <= px < width_px and 0 <= py < height_px):
                    raise ValidationError("expected sample point lies outside page %d" % page_index)
                offset = (py * width_px + px) * 4
                actual = tuple(raw[offset:offset + 3])
                expected = _expected_composited_color(rows, channels, sx, sy)
                if max(abs(a - b) for a, b in zip(actual, expected)) > tolerance:
                    raise ValidationError(
                        "raster page %d frame %s sample (%d,%d): got %s expected %s"
                        % (page_index, frame, sx, sy, actual, expected))
                sampled += 1
        if allowed_frames is not None:
            boxes = []
            for frame in allowed_frames[page_index]:
                boxes.append((
                    frame[0] * scale - 2.0, frame[1] * scale - 2.0,
                    (frame[0] + frame[2]) * scale + 2.0, (frame[1] + frame[3]) * scale + 2.0))
            for y in range(height_px):
                row_offset = y * width_px * 4
                for x in range(width_px):
                    offset = row_offset + x * 4
                    if raw[offset] >= 250 and raw[offset + 1] >= 250 and raw[offset + 2] >= 250:
                        continue
                    if any(x0 <= x <= x1 and y0 <= y <= y1 for x0, y0, x1, y1 in boxes):
                        continue
                    raise ValidationError(
                        "raster page %d has painted pixel (%d,%d) outside every expected report frame"
                        % (page_index, x, y))
    return {"sampled_points": sampled}


def png_chunk(kind, data):
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


def make_png(width, height, seed, alpha=False, mode="checker"):
    """A deterministic patterned PNG (no third-party dependencies).

    mode="checker" is the historical 8-pixel block pattern; mode="photo" draws
    a colour-gradient and diagonal/noise-like patterned image with an opaque
    (or alpha) channel so raster checks cannot pass with a flat stand-in.
    """
    base = COLOURS[seed % len(COLOURS)]
    rows = bytearray()
    channels = 4 if alpha else 3
    color_type = 6 if alpha else 2
    for y in range(height):
        rows.append(0)  # filter type None
        for x in range(width):
            if mode == "photo":
                # A block-mosaic of varied colours (photo-like palette; not a
                # flat single-colour stand-in) with uniform 8-pixel cells so
                # raster sampling has exact expected block-centre colours.
                bx, by = x // 8, y // 8
                r = (base[0] * (bx + 1) + 17 * seed + 13 * by) % 256
                g = (base[1] * (by + 1) + 29 * seed + 7 * bx) % 256
                b = (base[2] * (bx + by + 1) + 43 * seed) % 256
                if (bx + by + seed) % 7 == 0:
                    r, g, b = 255 - r, 255 - g, 255 - b
                a = (255 if ((bx * 3 + by + seed) % 5 != 0) else 112) if alpha else 255
            else:
                if ((x // 8) + (y // 8) + seed) % 2 == 0:
                    r, g, b = base
                else:
                    r, g, b = 255 - base[0], 255 - base[1], 255 - base[2]
                if x == 0 or y == 0 or x == width - 1 or y == height - 1:
                    r, g, b = 0, 0, 0
                a = 255 if not alpha else (160 if ((x // 4 + y // 4 + seed) % 3 == 0) else 255)
            rows.extend((r & 0xFF, g & 0xFF, b & 0xFF))
            if channels == 4:
                rows.append(a & 0xFF)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", zlib.compress(bytes(rows), 9))
        + png_chunk(b"IEND", b"")
    )
    if png[:8] != b"\x89PNG\r\n\x1a\n":
        raise RuntimeError("generated PNG signature is invalid")
    return png


def expected_rows(count):
    rows = []
    for identifier in range(1, count + 1):
        name = None if identifier % 37 == 0 else "Item %05d" % identifier
        cents = (4 + (identifier * 104729 + 7919) % 20000) * 25
        amount = None if identifier % 41 == 0 else "%d.%02d" % (cents // 100, cents % 100)
        region = ("North", "South", "East", "West", "Central")[(identifier - 1) % 5]
        rows.append((identifier, name, amount, region))
    return rows


def create_source(path, rows):
    if path.exists():
        path.unlink()
    connection = sqlite3.connect(path)
    connection.execute(
        "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, "
        "amount NUMERIC(12,2), region TEXT)"
    )
    connection.executemany(
        "INSERT INTO items(id, name, amount, region) VALUES (?, ?, ?, ?)", rows
    )
    connection.commit()
    connection.close()


def make_base_env(home, tmpdir):
    env = dict(os.environ)
    for key in ("MAD_CLI_TEST_TRACE", "MAD_SALES_FIXTURE_DIR", "MAD_BIN"):
        env.pop(key, None)
    env["LLVM_PROFILE_FILE"] = "/dev/null"
    env["CFFIXED_USER_HOME"] = str(home)
    env["MAD_LOCALE"] = "en"
    env["NO_COLOR"] = "1"
    env["TMPDIR"] = str(tmpdir)
    env["TMP"] = str(tmpdir)
    env["TEMP"] = str(tmpdir)
    messages = REPO_ROOT / "CLI" / "Resources" / "Messages.json"
    if messages.exists():
        env["MAD_CLI_MESSAGES"] = str(messages)
    return env


class MadRunner:
    def __init__(self, mad_path, home):
        self.mad = str(mad_path)
        self.home = Path(home)
        self.home.mkdir(parents=True, exist_ok=True)
        self.tmp = self.home / "tmp"
        self.tmp.mkdir(exist_ok=True)

    def env(self):
        return make_base_env(self.home, self.tmp)

    def run(self, args, cwd, check=True, timeout=300):
        process = subprocess.run(
            [self.mad] + [str(arg) for arg in args],
            cwd=str(cwd),
            env=self.env(),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        if check and process.returncode != 0:
            raise RuntimeError(
                "command failed (%d): %s\nstdout: %s\nstderr: %s"
                % (
                    process.returncode,
                    " ".join([self.mad] + [str(arg) for arg in args]),
                    process.stdout.decode("utf-8", "replace")[:2000],
                    process.stderr.decode("utf-8", "replace")[:2000],
                )
            )
        return process

    def json(self, args, cwd, timeout=300):
        process = self.run(args, cwd, timeout=timeout)
        try:
            return json.loads(process.stdout.decode("utf-8"))
        except Exception as error:
            raise RuntimeError(
                "invalid JSON from %s: %s\nstdout: %s\nstderr: %s"
                % (args, error, process.stdout[:1000], process.stderr[:1000])
            )


SECTION_REPORT_TYPE = {
    "page-header": "PageHeader",
    "detail": "Body",
    "report-footer": "ReportFooter",
    "page-footer": "PageFooter",
    "report-header": "ReportHeader",
    "group-header": "GroupHeader",
    "group-footer": "GroupFooter",
}


def mode_plan(mode):
    """Returns (png_specs, placements) for a fixture mode.

    placements are dictionaries with a layout section type, frame and the
    fixture PNG index that element carries.  Core modes keep the historical
    layout and 64x64 inputs exactly.
    """
    if mode in ("none", "repeated", "distinct"):
        pngs = [{"width": IMAGE_WIDTH, "height": IMAGE_HEIGHT, "seed": index,
                 "alpha": False, "pattern": "checker"} for index in range(5)]
        placements = []
        if mode != "none":
            placements.append({"section": "page-header", "x": 260, "y": 2,
                               "width": 20, "height": 20, "png_index": 0})
            for index in range(4):
                png_index = 0 if mode == "repeated" else index + 1
                placements.append({"section": "detail", "x": 260 + index * 24, "y": 2,
                                   "width": 20, "height": 20, "png_index": png_index})
        return pngs, placements
    if mode == "photo":
        pngs = [{"width": 64, "height": 64, "seed": index, "alpha": False,
                 "pattern": "photo"} for index in range(5)]
        placements = [{"section": "page-header", "x": 260, "y": 2, "width": 20,
                       "height": 20, "png_index": 0}]
        for index in range(4):
            placements.append({"section": "detail", "x": 260 + index * 24, "y": 2,
                               "width": 20, "height": 20, "png_index": index + 1})
        return pngs, placements
    if mode == "transparent":
        pngs = [{"width": 64, "height": 64, "seed": 0, "alpha": True,
                 "pattern": "checker"}]
        placements = [{"section": "page-header", "x": 260, "y": 2, "width": 20,
                       "height": 20, "png_index": 0}]
        for index in range(4):
            placements.append({"section": "detail", "x": 260 + index * 24, "y": 2,
                               "width": 20, "height": 20, "png_index": 0})
        return pngs, placements
    if mode == "sizes":
        # A larger (128x128) patterned logo repeated at two different rendered
        # sizes (32x32 and 48x48) in one report.
        pngs = [{"width": 128, "height": 128, "seed": 0, "alpha": False,
                 "pattern": "photo"}]
        placements = [
            {"section": "page-header", "x": 260, "y": 2, "width": 32, "height": 32, "png_index": 0},
            {"section": "detail", "x": 260, "y": 2, "width": 32, "height": 32, "png_index": 0},
            {"section": "detail", "x": 300, "y": 2, "width": 48, "height": 48, "png_index": 0},
            {"section": "detail", "x": 356, "y": 2, "width": 32, "height": 32, "png_index": 0},
            {"section": "detail", "x": 396, "y": 2, "width": 48, "height": 48, "png_index": 0},
        ]
        return pngs, placements
    if mode == "rotating":
        count = ROTATING_COUNT
        size = ROTATING_IMAGE_SIZE
        pngs = [{"width": size, "height": size, "seed": index, "alpha": False,
                 "pattern": "photo"} for index in range(count)]
        placements = [{"section": "page-header", "x": 580, "y": 3, "width": 8,
                       "height": 8, "png_index": 0}]
        if count <= 40 and size == 16:
            # Historical 40-entry geometry: the header mark sits in the right
            # margin; the detail elements sit below the text columns (y=20) so
            # text does not overpaint image pixels during raster verification.
            for index in range(count):
                placements.append({"section": "detail", "x": 9 + index * 10, "y": 20,
                                   "width": 8, "height": 8, "png_index": index})
        else:
            # Boundary workloads (up to 150 entries) use 4-point detail frames
            # that still fit the 612-point page within the 5-point grid.
            spacing = 4.0 if count <= 150 else 3.0
            for index in range(count):
                placements.append({"section": "detail", "x": 8 + index * spacing, "y": 20,
                                   "width": 4, "height": 4, "png_index": index})
        return pngs, placements
    if mode == "oversized":
        # 1600x1400 ARGB32 decodes to 8,960,000 bytes, above the default 8 MiB
        # retained-decoded budget; the one report-footer placement keeps the
        # workload safely bounded while exercising the bypass path.
        pngs = [{"width": 1600, "height": 1400, "seed": 0, "alpha": False,
                 "pattern": "checker"}]
        placements = [{"section": "report-footer", "x": 8, "y": 2, "width": 400,
                       "height": 300, "png_index": 0}]
        return pngs, placements
    raise ValidationError("unknown fixture mode %r" % mode)


def make_pngs_for_mode(mode):
    specs, _placements = mode_plan(mode)
    return [make_png(spec["width"], spec["height"], spec["seed"],
                     alpha=spec["alpha"], mode=spec["pattern"]) for spec in specs]


def layout_model(runner, workdir, rows, mode):
    png_specs, placements = mode_plan(mode)
    pngs = make_pngs_for_mode(mode)
    source = workdir / "items.sqlite3"
    create_source(source, expected_rows(rows))
    (workdir / "bindings.json").write_text(
        json.dumps({"items": {"driver": "sqlite3", "file": "items.sqlite3"}}),
        encoding="utf-8",
    )
    (workdir / "items.madql").write_text(
        "MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
        "  SELECT i.id, i.name, i.amount, i.region FROM items AS i ORDER BY i.id ASC;\n"
        "ROOT items;\n",
        encoding="utf-8",
    )
    runner.json(
        ["sources", "capture", "--bindings", "bindings.json", "--source", "items",
         "--out", "items.schema.json", "--json"],
        workdir,
    )
    runner.json(
        ["madql", "save", "items.madql", "--bindings", "bindings.json",
         "--snapshot", "items.schema.json", "--out", "Base.mad", "--json"],
        workdir,
    )
    runner.json(
        ["layout", "init", "Base.mad", "--style", "table", "--out", "layout.json", "--json"],
        workdir,
    )
    layout = json.loads((workdir / "layout.json").read_text(encoding="utf-8"))
    sections_by_type = {}
    for section in layout["sections"]:
        sections_by_type.setdefault(section["type"], section)
    next_id = max(element["id"] for element in layout["elements"]) + 1
    layout_images = {}
    for placement in placements:
        section = sections_by_type.get(placement["section"])
        if section is None:
            raise ValidationError("layout has no %s section" % placement["section"])
        png = pngs[placement["png_index"]]
        layout["elements"].append({
            "id": next_id,
            "kind": "image",
            "section": section["id"],
            "frame": {"x": placement["x"], "y": placement["y"],
                      "width": placement["width"], "height": placement["height"]},
            "image": base64.b64encode(png).decode("ascii"),
        })
        next_id += 1
        report_type = SECTION_REPORT_TYPE[placement["section"]]
        spec = png_specs[placement["png_index"]]
        layout_images.setdefault(report_type, []).append({
            "x": placement["x"], "y": placement["y"],
            "width": placement["width"], "height": placement["height"],
            "png_index": placement["png_index"],
            "image_width": spec["width"], "image_height": spec["height"],
        })
    (workdir / "layout.json").write_text(json.dumps(layout, sort_keys=True), encoding="utf-8")
    check = runner.json(
        ["layout", "check", "layout.json", "--against", "Base.mad", "--json"], workdir
    )
    if not check.get("valid"):
        raise ValidationError("layout check failed: %s" % (check,))
    runner.json(
        ["layout", "apply", "layout.json", "--against", "Base.mad",
         "--out", "Template.mad", "--json"],
        workdir,
    )
    (workdir / "Base.mad").unlink()
    return pngs, png_specs, placements, layout_images


def generate_fixtures(runner, root, row_counts, modes=None):
    modes = list(modes or MODES)
    fixtures = root / "fixtures"
    if fixtures.exists():
        shutil.rmtree(fixtures)
    fixtures.mkdir(parents=True)
    generation_root = root / ("generation-%d-%s" % (os.getpid(), uuid.uuid4().hex))
    generation_root.mkdir()
    manifest = {
        "image_width": IMAGE_WIDTH,
        "image_height": IMAGE_HEIGHT,
        "rows": list(row_counts),
        "modes": modes,
        "cells": {},
    }
    try:
        for rows in row_counts:
            for mode in modes:
                cell_key = "%s-%d" % (mode, rows)
                generated = generation_root / cell_key
                generated.mkdir()
                builder = MadRunner(runner.mad, root / "fixture-home" / cell_key)
                pngs, png_specs, placements, layout_images = layout_model(builder, generated, rows, mode)
                png_hashes = [sha256_bytes(png) for png in pngs]
                (generated / "items.schema.json").unlink()
                (generated / "layout.json").unlink()
                # The template records an absolute source path inside the
                # transient generation directory.  Remove that directory after
                # copying, so resolution falls back to the per-sample sibling
                # items.sqlite3 rather than sharing the fixture source.
                cell_dir = fixtures / cell_key
                cell_dir.mkdir()
                shutil.copy2(generated / "Template.mad", cell_dir / "Template.mad")
                shutil.copy2(generated / "items.sqlite3", cell_dir / "source.sqlite3")
                unique_indices = sorted({item["png_index"] for item in placements})
                manifest["cells"][cell_key] = {
                    "mode": mode,
                    "rows": rows,
                    "template": "%s-%d/Template.mad" % (mode, rows),
                    "sqlite": "%s-%d/source.sqlite3" % (mode, rows),
                    "template_sha256": sha256_file(cell_dir / "Template.mad"),
                    "sqlite_sha256": sha256_file(cell_dir / "source.sqlite3"),
                    "template_bytes": (cell_dir / "Template.mad").stat().st_size,
                    "png_count": len(pngs),
                    "png_width": png_specs[0]["width"],
                    "png_height": png_specs[0]["height"],
                    "png_specs": png_specs,
                    "png_sha256": png_hashes,
                    "png_total_bytes": sum(len(png) for png in pngs),
                    "layout_images": layout_images,
                    "unique_png_indices": unique_indices,
                    "unique_image_count": len(unique_indices),
                    "header_images": sum(1 for p in placements if p["section"] == "page-header"),
                    "detail_images": sum(1 for p in placements if p["section"] == "detail"),
                    "footer_images": sum(1 for p in placements if p["section"] == "report-footer"),
                }
    finally:
        shutil.rmtree(generation_root, ignore_errors=True)
    (fixtures / "manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    return fixtures, manifest


def file_bytes(root):
    total = 0
    try:
        for directory, _, files in os.walk(root):
            for name in files:
                try:
                    total += os.path.getsize(os.path.join(directory, name))
                except OSError:
                    pass
    except OSError:
        pass
    return total


class StorageSampler(threading.Thread):
    def __init__(self, roots, interval=0.005):
        super().__init__(daemon=True)
        self.roots = [Path(root) for root in roots]
        self.interval = interval
        self.stop_event = threading.Event()
        self.peak = 0

    def run(self):
        while not self.stop_event.wait(self.interval):
            self.sample()

    def sample(self):
        total = sum(file_bytes(root) for root in self.roots)
        if total > self.peak:
            self.peak = total


_RSS_HELPER_DIRECTORY = None
_RSS_HELPER_BINARY = None


def _cleanup_rss_helper():
    global _RSS_HELPER_DIRECTORY
    if _RSS_HELPER_DIRECTORY is not None:
        shutil.rmtree(_RSS_HELPER_DIRECTORY, ignore_errors=True)
        _RSS_HELPER_DIRECTORY = None


def _compile_rss_helper():
    """Compile the tiny fork/wait4 helper so RSS excludes the benchmark parent.

    A forked child of this Python process inherits the parent's ru_maxrss high
    water mark across exec; the helper forks its own measured child instead.
    Falls back to direct measurement only when no C compiler is available.
    """
    global _RSS_HELPER_DIRECTORY, _RSS_HELPER_BINARY
    if _RSS_HELPER_BINARY is not None:
        return _RSS_HELPER_BINARY
    source = Path(__file__).resolve().with_name("rss_exec.c")
    compiler = shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
    if compiler is None or not source.is_file():
        return None
    _RSS_HELPER_DIRECTORY = tempfile.mkdtemp(prefix="mad-rss-helper-")
    atexit.register(_cleanup_rss_helper)
    binary = Path(_RSS_HELPER_DIRECTORY) / "rss_exec"
    process = subprocess.run(
        [compiler, "-O2", str(source), "-o", str(binary)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
    if process.returncode != 0 or not binary.is_file():
        _cleanup_rss_helper()
        return None
    _RSS_HELPER_BINARY = binary
    return binary


def measure_child(argv, cwd, env, stdout_path, stderr_path, timeout,
                  max_file_bytes=None, child_started=None, report_path=None):
    helper = _compile_rss_helper()
    report_file = Path(report_path) if report_path is not None else None
    if report_file is None:
        fd, temporary = tempfile.mkstemp(prefix="mad-measure-")
        os.close(fd)
        report_file = Path(temporary)
        cleanup_report = True
    else:
        cleanup_report = False
        if report_file.exists():
            report_file.unlink()
    try:
        with open(stdout_path, "wb") as stdout_handle, open(stderr_path, "wb") as stderr_handle:
            argv_strings = [str(arg) for arg in argv]
            if helper is not None:
                command = [str(helper), str(report_file),
                           str(int(max_file_bytes) if max_file_bytes is not None else 0),
                           "--"] + argv_strings
                preexec = None
            else:
                command = argv_strings
                def limit_file_size():
                    if resource is not None and max_file_bytes is not None:
                        resource.setrlimit(resource.RLIMIT_FSIZE, (max_file_bytes, max_file_bytes))
                preexec = limit_file_size if max_file_bytes is not None and resource is not None else None
            start = time.perf_counter_ns()
            process = subprocess.Popen(
                command,
                cwd=str(cwd),
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=stdout_handle,
                stderr=stderr_handle,
                preexec_fn=preexec,
                start_new_session=True,
            )
            if child_started is not None:
                child_started()
            timed_out = threading.Event()

            def kill():
                timed_out.set()
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except OSError:
                    try:
                        os.kill(process.pid, signal.SIGKILL)
                    except OSError:
                        pass

            timer = threading.Timer(timeout, kill)
            timer.start()
            try:
                pid, status, rusage = os.wait4(process.pid, 0)
            finally:
                timer.cancel()
            end = time.perf_counter_ns()
            process.returncode = os.waitstatus_to_exitcode(status)
        report = {}
        if report_file.exists():
            try:
                report = json.loads(report_file.read_text(encoding="utf-8"))
            except (ValueError, OSError):
                report = {}
        cpu_user_ns = int(round(rusage.ru_utime * 1_000_000_000))
        cpu_sys_ns = int(round(rusage.ru_stime * 1_000_000_000))
        maxrss = int(rusage.ru_maxrss)
        if sys.platform != "darwin":
            maxrss *= 1024
        if report:
            wall_ns = int(report["wall_ns"])
            cpu_user_ns = int(report["cpu_user_ns"])
            cpu_sys_ns = int(report["cpu_sys_ns"])
            maxrss = int(report["maxrss_bytes"])
            rss_method = "fork_wait4_helper"
        else:
            wall_ns = end - start
            rss_method = "direct_fallback_inherits_parent_rss" if helper is None else "helper_no_report"
        return {
            "wall_ns": wall_ns,
            "cpu_user_ns": cpu_user_ns,
            "cpu_sys_ns": cpu_sys_ns,
            "cpu_total_ns": cpu_user_ns + cpu_sys_ns,
            "maxrss_bytes": maxrss,
            "rss_method": rss_method,
            "exit_code": process.returncode,
            "timed_out": timed_out.is_set() or process.returncode == -signal.SIGKILL,
        }
    finally:
        if cleanup_report:
            try:
                report_file.unlink()
            except OSError:
                pass

def verify_refresh(stdout_path, rows):
    obj = json.loads(Path(stdout_path).read_text(encoding="utf-8"))
    if not obj.get("published"):
        raise ValidationError("refresh did not publish: %s" % obj)
    available = obj.get("available") or {}
    if available.get("rowCount") != rows:
        raise ValidationError("refresh rowCount %r != %d" % (available.get("rowCount"), rows))
    return {"row_count": rows, "published": True}


def parse_html_images(html):
    pattern = re.compile(r'<img src="data:image/png;base64,([A-Za-z0-9+/=]+)"')
    return pattern.findall(html)


def page_count_html(html):
    return len(re.findall(r'<div class="page"', html))


def page_count_pdf(data):
    if not data.startswith(b"%PDF-"):
        raise ValidationError("artifact is not a PDF")
    return len(re.findall(rb"/Type\s*/Page\b", data))


def validate_csv(path, expected, rows):
    with open(path, newline="", encoding="utf-8") as handle:
        reader = list(csv.reader(handle))
    if len(reader) != rows + 1:
        raise ValidationError("CSV rows %d != %d" % (len(reader) - 1, rows))
    header = [cell.strip('"') for cell in reader[0]]
    def leaf(name):
        for index, column in enumerate(header):
            cleaned = column.split(".")[-1].strip('"')
            if cleaned == name:
                return index
        raise ValidationError("CSV has no %s column: %r" % (name, header))
    id_index = leaf("id")
    amount_index = leaf("amount")
    name_index = leaf("name")
    region_index = leaf("region")
    total = Decimal("0")
    for expected_row, row in zip(expected, reader[1:]):
        identifier, name, amount, region = expected_row
        if len(row) != len(header):
            raise ValidationError("CSV row width %d != %d" % (len(row), len(header)))
        if int(row[id_index]) != identifier:
            raise ValidationError(
                "CSV row id %r != expected %r (ordering differs)" % (row[id_index], identifier)
            )
        got_name = row[name_index]
        if (name or "") != got_name:
            raise ValidationError("CSV name %r != %r" % (got_name, name or ""))
        got_region = row[region_index]
        if got_region != region:
            raise ValidationError("CSV region %r != %r" % (got_region, region))
        got_amount = row[amount_index]
        if amount is None:
            if got_amount != "":
                raise ValidationError("CSV NULL amount %r" % got_amount)
        else:
            if got_amount != amount:
                raise ValidationError("CSV amount token %r != %r" % (got_amount, amount))
            total += Decimal(got_amount)
    return {"row_count": rows, "amount_sum": str(total)}


def layout_images_for(mode, cell=None, layout_images=None):
    if layout_images is not None:
        return layout_images
    if cell is not None and "layout_images" in cell:
        return cell["layout_images"]
    specs, placements = mode_plan(mode)
    result = {}
    for placement in placements:
        report_type = SECTION_REPORT_TYPE[placement["section"]]
        spec = specs[placement["png_index"]]
        result.setdefault(report_type, []).append({
            "x": placement["x"], "y": placement["y"],
            "width": placement["width"], "height": placement["height"],
            "png_index": placement["png_index"],
            "image_width": spec["width"], "image_height": spec["height"],
        })
    return result


def sorted_placements(layout_images, report_type):
    return sorted(
        layout_images.get(report_type, []),
        key=lambda item: (item["x"], item["y"], item["width"], item["height"], item["png_index"]),
    )


def expected_total_image_lines(layout_images, rows, page_count):
    for unsupported in ("GroupHeader", "GroupFooter"):
        if layout_images.get(unsupported):
            raise ValidationError("unsupported image section type %s" % unsupported)
    header = len(layout_images.get("PageHeader", []))
    body = len(layout_images.get("Body", [])) + len(layout_images.get("Detail", []))
    footer = len(layout_images.get("ReportFooter", [])) + len(layout_images.get("ReportHeader", []))
    page_footer = len(layout_images.get("PageFooter", []))
    return header * page_count + body * rows + footer + page_footer * page_count


def expected_unique_from_layout(layout_images):
    return len({
        item["png_index"]
        for items in layout_images.values()
        for item in items
    })


def _match_image_lines(lines, expected, context, tolerance=0.05):
    if len(lines) != len(expected):
        raise ValidationError(
            "%s image lines %d != expected %d" % (context, len(lines), len(expected)))
    ordered_lines = sorted(lines, key=lambda line: (
        float(line["frame"][0]), float(line["frame"][1]),
        float(line["frame"][2]), float(line["frame"][3])))
    ordered_expected = sorted_placements_for_expected(expected)
    entries = []
    frames = [[float(value) for value in line["frame"]] for line in ordered_lines]
    for index, (frame, placement) in enumerate(zip(frames, ordered_expected)):
        if abs(frame[2] - placement["width"]) > tolerance or abs(frame[3] - placement["height"]) > tolerance:
            raise ValidationError(
                "%s image frame size %s != expected %dx%d"
                % (context, frame[2:], placement["width"], placement["height"]))
        if index > 0:
            previous_frame = frames[index - 1]
            previous_placement = ordered_expected[index - 1]
            delta_x = frame[0] - previous_frame[0]
            delta_y = frame[1] - previous_frame[1]
            want_x = placement["x"] - previous_placement["x"]
            want_y = placement["y"] - previous_placement["y"]
            if abs(delta_x - want_x) > tolerance or abs(delta_y - want_y) > tolerance:
                raise ValidationError(
                    "%s image frame offset (%g,%g) != expected layout offset (%g,%g)"
                    % (context, delta_x, delta_y, want_x, want_y))
        frame_w, frame_h = frame[2], frame[3]
        image_w = placement.get("image_width") or frame_w
        image_h = placement.get("image_height") or frame_h
        fit = min(frame_w / image_w, frame_h / image_h)
        drawn_w, drawn_h = image_w * fit, image_h * fit
        visible_bbox = [
            frame[0] + (frame_w - drawn_w) / 2.0,
            frame[1] + (frame_h - drawn_h) / 2.0,
            drawn_w, drawn_h,
        ]
        entries.append({
            "frame": frame,
            "visible_bbox": visible_bbox,
            "png_index": placement["png_index"],
        })
    return entries


def sorted_placements_for_expected(expected):
    return sorted(
        expected,
        key=lambda item: (item["x"], item["y"], item["width"], item["height"], item["png_index"]),
    )


def image_assignments_from_report(report_obj, mode=None, layout_images=None, cell=None):
    """Expected image placements and fixture-image index from the validated report."""
    layout_images = layout_images_for(mode, cell, layout_images)
    pages = report_obj["report"]["pages"]
    assignments = []
    global_lines = {}
    for page_index, page in enumerate(pages):
        page_lines = {}
        body_entries = []
        for section in page["sections"]:
            section_type = section["type"]
            if section_type in ("Body", "Detail"):
                expected = sorted_placements(layout_images, section_type)
                for row_index, row in enumerate(section["rows"]):
                    lines = [line for line in row["lines"] if line.get("kind") == "Image"]
                    if section_type == "Body":
                        expected_here = expected
                    else:
                        expected_here = sorted_placements(layout_images, "Detail")
                    entries = _match_image_lines(
                        lines, expected_here,
                        "page %d %s row %d" % (page_index, section_type, row_index))
                    body_entries.extend(entries)
            elif section_type in ("PageHeader", "PageFooter"):
                for row in section["rows"]:
                    page_lines.setdefault(section_type, []).extend(
                        line for line in row["lines"] if line.get("kind") == "Image")
            elif section_type in ("ReportFooter", "ReportHeader"):
                for row in section["rows"]:
                    global_lines.setdefault(section_type, []).extend(
                        line for line in row["lines"] if line.get("kind") == "Image")
            else:
                for row in section["rows"]:
                    if any(line.get("kind") == "Image" for line in row["lines"]):
                        raise ValidationError(
                            "image elements in unsupported section %r" % section_type)
        entries = []
        for section_type in ("PageHeader", "PageFooter"):
            expected = sorted_placements(layout_images, section_type)
            lines = page_lines.get(section_type, [])
            entries.extend(_match_image_lines(
                lines, expected, "page %d %s" % (page_index, section_type)))
        entries.extend(body_entries)
        assignments.append(entries)
    for section_type in ("ReportFooter", "ReportHeader"):
        expected = sorted_placements(layout_images, section_type)
        lines = global_lines.get(section_type, [])
        entries = _match_image_lines(lines, expected, "report " + section_type.lower())
        if entries:
            if section_type == "ReportFooter":
                if assignments:
                    assignments[-1].extend(entries)
                else:
                    assignments.append(entries)
            else:
                if assignments:
                    assignments[0].extend(entries)
                else:
                    assignments.append(entries)
    for section_type in layout_images:
        if section_type not in ("PageHeader", "PageFooter", "Body", "Detail",
                                "ReportFooter", "ReportHeader"):
            if layout_images[section_type]:
                raise ValidationError("unsupported layout image section %r" % section_type)
    return assignments


def expected_unique_image_count(mode=None, cell=None, layout_images=None):
    if layout_images is not None:
        return expected_unique_from_layout(layout_images)
    if cell is not None and "unique_image_count" in cell:
        return cell["unique_image_count"]
    return expected_unique_from_layout(layout_images_for(mode))


def validate_json_report(path, expected, rows, mode, page_count, cell=None, layout_images=None):
    layout_images = layout_images_for(mode, cell, layout_images)
    obj = json.loads(Path(path).read_text(encoding="utf-8"))
    if obj.get("query", {}).get("rowCount") != rows:
        raise ValidationError("json-report rowCount differs")
    if len(obj.get("rows", [])) != rows:
        raise ValidationError("json-report rows differ")
    pages = obj.get("report", {}).get("pages", [])
    if len(pages) != page_count:
        raise ValidationError("json-report page count %d != %d" % (len(pages), page_count))
    image_lines = 0
    text_cells = []
    for page in pages:
        for section in page["sections"]:
            for row in section["rows"]:
                for line in row["lines"]:
                    if line.get("image") is True or line.get("kind") == "Image":
                        image_lines += 1
                    if line.get("kind") == "LabelDynamic" and isinstance(line.get("text"), str):
                        text_cells.append(line["text"])
    assignments = image_assignments_from_report(
        obj, mode, layout_images=layout_images)
    expected_images = expected_total_image_lines(layout_images, rows, page_count)
    if image_lines != expected_images:
        raise ValidationError(
            "json-report image lines %d != %d" % (image_lines, expected_images)
        )
    if sum(len(entries) for entries in assignments) != expected_images:
        raise ValidationError(
            "json-report image placements %d != %d"
            % (sum(len(entries) for entries in assignments), expected_images))
    expected_names = [name for _, name, _, _ in expected if name]
    if [text for text in text_cells if text.startswith("Item ")] != expected_names:
        raise ValidationError("json-report detail names differ from the source")
    return {
        "page_count": page_count,
        "image_lines": image_lines,
        "unique_html_or_report_targets": expected_unique_from_layout(layout_images),
    }


def validate_html(path, expected, rows, mode, page_count, pngs, cell=None, layout_images=None):
    layout_images = layout_images_for(mode, cell, layout_images)
    data = Path(path).read_bytes()
    html = data.decode("utf-8")
    count = page_count_html(html)
    if count != page_count:
        raise ValidationError("HTML page count %d != %d" % (count, page_count))
    payloads = parse_html_images(html)
    expected_count = expected_total_image_lines(layout_images, rows, page_count)
    if len(payloads) != expected_count:
        raise ValidationError("HTML images %d != %d" % (len(payloads), expected_count))
    decoded = [base64.b64decode(payload) for payload in payloads]
    unique_indices = sorted({
        item["png_index"] for items in layout_images.values() for item in items})
    allowed = {pngs[index] for index in unique_indices}
    for blob in decoded:
        if blob not in allowed:
            raise ValidationError("HTML image payload is not an expected fixture PNG")
    if expected_count == 0:
        if payloads:
            raise ValidationError("no-image HTML carries an image")
    else:
        if set(decoded) != allowed:
            raise ValidationError(
                "HTML image payload set has %d unique images, expected %d"
                % (len(set(decoded)), len(allowed)))
    for _, name, _, _ in (expected[0], expected[len(expected) // 2], expected[-1]):
        if name and name not in html:
            raise ValidationError("HTML is missing detail text %r" % name)
    return {
        "page_count": count,
        "html_image_count": len(payloads),
        "html_unique_image_count": len(set(decoded)),
        "html_bytes": len(data),
    }


def decode_png_pixels(png):
    """Decode an 8-bit non-interlaced RGBA/RGB/gray PNG produced by make_png.

    Only the small formats this harness generates are supported; anything else
    raises ValidationError so the harness never guesses.
    """
    if png[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValidationError("PNG signature is invalid")
    offset = 8
    width = height = bit_depth = color_type = interlace = None
    idat = bytearray()
    while offset < len(png):
        if offset + 8 > len(png):
            raise ValidationError("PNG chunk header is truncated")
        length = struct.unpack(">I", png[offset:offset + 4])[0]
        kind = png[offset + 4:offset + 8]
        data = png[offset + 8:offset + 8 + length]
        if len(data) != length:
            raise ValidationError("PNG chunk data is truncated")
        offset += 12 + length
        if kind == b"IHDR":
            width, height, bit_depth, color_type, _comp, _filter, interlace = struct.unpack(">IIBBBBB", data)
        elif kind == b"IDAT":
            idat += data
        elif kind == b"IEND":
            break
    if width is None or bit_depth != 8 or interlace != 0 or color_type not in (0, 2, 6):
        raise ValidationError("unsupported generated PNG format")
    channels = {0: 1, 2: 3, 6: 4}[color_type]
    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    rows = []
    previous = bytearray(stride)
    position = 0
    for _ in range(height):
        if position >= len(raw):
            raise ValidationError("PNG pixel data is truncated")
        filter_type = raw[position]
        position += 1
        current = bytearray(raw[position:position + stride])
        if len(current) != stride:
            raise ValidationError("PNG scanline is truncated")
        position += stride
        if filter_type == 1:
            for i in range(stride):
                left = current[i - channels] if i >= channels else 0
                current[i] = (current[i] + left) & 0xFF
        elif filter_type == 2:
            for i in range(stride):
                current[i] = (current[i] + previous[i]) & 0xFF
        elif filter_type == 3:
            for i in range(stride):
                left = current[i - channels] if i >= channels else 0
                current[i] = (current[i] + ((left + previous[i]) >> 1)) & 0xFF
        elif filter_type == 4:
            for i in range(stride):
                a = current[i - channels] if i >= channels else 0
                b = previous[i]
                c = previous[i - channels] if i >= channels else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                predictor = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                current[i] = (current[i] + predictor) & 0xFF
        elif filter_type != 0:
            raise ValidationError("unsupported PNG filter %d" % filter_type)
        rows.append(current)
        previous = current
    return width, height, channels, color_type, rows


def expected_pdf_image_content_sha256(png):
    """The Cairo PDF content digest for an opaque RGB PNG, or None if not yet modelled."""
    width, height, channels, color_type, rows = decode_png_pixels(png)
    if color_type != 2:
        return None
    raw = b"".join(bytes(row) for row in rows)
    digest_input = f"{width}x{height}:/DeviceRGB:8:".encode("ascii") + raw
    return sha256_bytes(digest_input)


def _match_placements_to_assignments(structure, assignments, check_size):
    tolerance = 0.05
    matched_pages = []
    for page_index, expected_entries in enumerate(assignments):
        if page_index >= len(structure["pages"]):
            raise ValidationError("PDF lacks page %d" % page_index)
        placements = list(structure["pages"][page_index]["placements"])
        if len(placements) != len(expected_entries):
            raise ValidationError(
                "PDF page %d placements %d != expected %d"
                % (page_index, len(placements), len(expected_entries)))
        claimed = [False] * len(placements)
        matched = []
        for entry in expected_entries:
            frame = entry.get("visible_bbox", entry["frame"])
            found = None
            for index, placement in enumerate(placements):
                if claimed[index]:
                    continue
                bbox = placement["bbox"]
                if abs(bbox[0] - frame[0]) <= tolerance and abs(bbox[1] - frame[1]) <= tolerance:
                    if not check_size:
                        found = index
                        break
                    if abs(bbox[2] - frame[2]) <= tolerance and abs(bbox[3] - frame[3]) <= tolerance:
                        found = index
                        break
            if found is None:
                detail = "missing placement" if check_size is False else "placement geometry differs"
                raise ValidationError(
                    "PDF page %d: %s near frame %s (placements: %s)"
                    % (page_index, detail, frame, [item["bbox"] for item in placements[:8]]))
            claimed[found] = True
            matched.append((entry, placements[found]))
        if not all(claimed):
            raise ValidationError("PDF page %d has unmatched placements" % page_index)
        matched_pages.append(matched)
    return matched_pages


def validate_pdf_correctness(structure, assignments, pngs, mode, page_count,
                             layout_images=None, cell=None):
    layout_images = layout_images_for(mode, cell, layout_images)
    if structure["page_count"] != page_count:
        raise ValidationError("PDF pages %d != %d" % (structure["page_count"], page_count))
    if len(assignments) != page_count:
        raise ValidationError("expected assignment pages do not match page count")
    expected_total = sum(len(entries) for entries in assignments)
    if structure["total_placements"] != expected_total:
        raise ValidationError(
            "PDF visible image placements %d != %d"
            % (structure["total_placements"], expected_total))
    matched_pages = _match_placements_to_assignments(structure, assignments, check_size=False)
    expected_unique = expected_unique_from_layout(layout_images)
    if structure["unique_decoded_images"] != expected_unique:
        raise ValidationError(
            "PDF unique decoded image contents %d != %d"
            % (structure["unique_decoded_images"], expected_unique))
    if expected_unique == 0:
        if structure["embedded_primary_image_objects"] != 0 or structure["embedded_mask_image_objects"] != 0:
            raise ValidationError("no-image PDF embeds image objects: %s" % structure["embedded_image_objects_total"])
    expected_hashes = [expected_pdf_image_content_sha256(png) for png in pngs]
    group_hashes = {}
    for matched_page in matched_pages:
        for entry, placement in matched_page:
            index = entry["png_index"]
            digest = placement["content_sha256"]
            if digest is None:
                raise ValidationError("PDF placement has no decoded image content")
            group_hashes.setdefault(index, set()).add(digest)
    for index, hashes in group_hashes.items():
        if len(hashes) != 1:
            raise ValidationError(
                "PDF fixture image %d appears with %d distinct contents at its placements" % (index, len(hashes)))
        digest = next(iter(hashes))
        expected = expected_hashes[index] if index < len(expected_hashes) else None
        if expected is not None and digest != expected:
            raise ValidationError(
                "PDF fixture image %d content %s != expected %s" % (index, digest, expected))
    if len(group_hashes) != expected_unique:
        raise ValidationError(
            "PDF fixture image identities %d != %d" % (len(group_hashes), expected_unique))
    if len({next(iter(hashes)) for hashes in group_hashes.values()}) != expected_unique:
        raise ValidationError("PDF fixture image identities collide")
    return {
        "pdf_page_count": structure["page_count"],
        "pdf_placements": structure["total_placements"],
        "pdf_placements_per_page": [page["placement_count"] for page in structure["pages"]],
        "pdf_embedded_image_objects_total": structure["embedded_image_objects_total"],
        "pdf_embedded_primary_image_objects": structure["embedded_primary_image_objects"],
        "pdf_embedded_mask_image_objects": structure["embedded_mask_image_objects"],
        "pdf_drawn_primary_image_objects": structure["drawn_primary_image_objects"],
        "pdf_unique_decoded_images": structure["unique_decoded_images"],
        "pdf_mask_draws": structure["total_mask_draws"],
    }


def validate_pdf_geometry(structure, assignments, tolerance=0.05):
    _match_placements_to_assignments(structure, assignments, check_size=True)
    return True


def validate_pdf_resource_efficiency(structure, expected_unique, bounded_only=False):
    """Separate resource-efficiency assertion: never conflated with correctness.

    When a rotating working set exceeds the retention budget, eviction can make
    Cairo embed a fresh surface per placement.  That bounded outcome is checked
    separately (never treated as one resource per unique image) and reported
    with the actual counts.
    """
    primary = structure["embedded_primary_image_objects"]
    if bounded_only:
        if primary < expected_unique or primary > structure["total_placements"]:
            raise ValidationError(
                "PDF embeds %d primary image resources; expected between %d unique contents and %d placements"
                % (primary, expected_unique, structure["total_placements"]))
        return {"embedded_primary_image_objects": primary, "bounded_only": True}
    if primary != expected_unique:
        raise ValidationError(
            "PDF embeds %d primary image resources for %d unique visible contents (expected %d)"
            % (primary, structure["unique_decoded_images"], expected_unique))
    return {"embedded_primary_image_objects": primary, "bounded_only": False}


def validate_pdf(path, expected, rows, mode, page_count, pngs, assignments=None,
                 check_geometry=True, check_efficiency=False, cell=None, layout_images=None):
    layout_images = layout_images_for(mode, cell, layout_images)
    data = Path(path).read_bytes()
    try:
        structure = pdf_structure.analyze_pdf_file(path)
    except pdf_structure.PdfStructureError as error:
        raise ValidationError("PDF structure is unsupported or malformed: %s" % error)
    if assignments is None:
        assignments = [{} for _ in range(page_count)]
        # Callers without a report only get structure/content checks based on
        # counts; the harness always passes the validated report assignments.
        expected_images = expected_total_image_lines(layout_images, rows, page_count)
        if structure["total_placements"] != expected_images:
            raise ValidationError(
                "PDF visible image placements %d != %d"
                % (structure["total_placements"], expected_images))
        expected_unique = expected_unique_from_layout(layout_images)
        if structure["unique_decoded_images"] != expected_unique:
            raise ValidationError(
                "PDF unique decoded image contents %d != %d"
                % (structure["unique_decoded_images"], expected_unique))
        return {
            "page_count": structure["page_count"],
            "pdf_bytes": len(data),
            "pdf_placements": structure["total_placements"],
            "pdf_embedded_primary_image_objects": structure["embedded_primary_image_objects"],
            "pdf_embedded_mask_image_objects": structure["embedded_mask_image_objects"],
            "pdf_unique_decoded_images": structure["unique_decoded_images"],
            "pdf_geometry_checked": False,
        }
    summary = validate_pdf_correctness(
        structure, assignments, pngs, mode, page_count, layout_images=layout_images)
    if check_geometry:
        validate_pdf_geometry(structure, assignments)
    summary["pdf_geometry_checked"] = bool(check_geometry)
    if check_efficiency:
        expected_unique = expected_unique_from_layout(layout_images)
        bounded_only = mode == "rotating" or expected_unique > 32
        summary["pdf_efficiency_check"] = validate_pdf_resource_efficiency(
            structure, expected_unique, bounded_only=bounded_only)
    summary["pdf_bytes"] = len(data)
    return summary


def validate_output(operation, artifact, stdout_path, expected, rows, mode, pngs, page_count,
                    assignments=None, check_efficiency=False, cell=None, check_geometry=True):
    if operation == "refresh":
        return verify_refresh(stdout_path, rows)
    if operation == "export_csv":
        return validate_csv(artifact, expected, rows)
    if operation == "export_json_report":
        return validate_json_report(artifact, expected, rows, mode, page_count, cell=cell)
    if operation == "export_html":
        return validate_html(artifact, expected, rows, mode, page_count, pngs, cell=cell)
    if operation == "export_pdf":
        return validate_pdf(artifact, expected, rows, mode, page_count, pngs, assignments,
                            check_efficiency=check_efficiency, cell=cell,
                            check_geometry=check_geometry)
    raise ValidationError("unknown operation %s" % operation)


def prepare_workdir(cell_dir, manifest_cell, workdir, op, mad, home, tmpdir):
    run_dir = workdir / "run"
    run_dir.mkdir(parents=True, exist_ok=True)
    doc = run_dir / "Template.mad"
    sqlite_file = run_dir / "items.sqlite3"
    shutil.copy2(cell_dir / "Template.mad", doc)
    shutil.copy2(cell_dir / "source.sqlite3", sqlite_file)
    if (cell_dir / "items.sqlite3").exists():
        raise ValidationError("fixture directory exposes a shared items.sqlite3 source")
    if sha256_file(doc) != manifest_cell["template_sha256"]:
        raise ValidationError("copied template digest differs")
    if sha256_file(sqlite_file) != manifest_cell["sqlite_sha256"]:
        raise ValidationError("copied sqlite digest differs")
    env = make_base_env(home, tmpdir)
    prepare_ms = None
    if op != "refresh":
        start = time.perf_counter_ns()
        process = subprocess.run(
            [str(mad), "refresh", str(doc), "--json"],
            cwd=str(run_dir), env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300,
        )
        prepare_ms = (time.perf_counter_ns() - start) / 1_000_000
        if process.returncode != 0:
            raise RuntimeError(
                "untimed refresh failed: %s" % process.stderr.decode("utf-8", "replace")[:500]
            )
        verify_refresh_from_bytes(process.stdout, manifest_cell["rows"])
    return run_dir, doc, env, prepare_ms


def verify_refresh_from_bytes(data, rows):
    obj = json.loads(data.decode("utf-8"))
    if not obj.get("published") or (obj.get("available") or {}).get("rowCount") != rows:
        raise ValidationError("untimed refresh validation failed: %s" % obj)


def check_no_staging(run_dir):
    leftovers = []
    for name in os.listdir(run_dir):
        if name.startswith(".mad-export-") or name.startswith(".mad-pdf-"):
            leftovers.append(name)
    return leftovers


def run_sample(mad, cell_dir, manifest_cell, cell_key, operation, run_index, warmup,
               workdir_root, timeout, max_output_bytes, expected, pngs, page_count,
               assignments=None, pdf_keep_dir=None, binary_label="mad", check_efficiency=False,
               check_geometry=True, side=None, collect_resource_stats=False):
    workdir = workdir_root / ("%s-%s-%d-%s" % (cell_key, operation, os.getpid(), uuid.uuid4().hex))
    home = workdir / "home"
    tmpdir = workdir / "tmp"
    home.mkdir(parents=True)
    tmpdir.mkdir()
    run_dir, doc, env, prepare_ms = prepare_workdir(
        cell_dir, manifest_cell, workdir, operation, mad, home, tmpdir
    )
    argv = [str(mad)]
    artifact = None
    if operation == "refresh":
        argv += ["refresh", str(doc), "--json"]
    else:
        fmt = EXPORT_FORMATS[operation]
        artifact = run_dir / ("artifact." + fmt)
        argv += [
            "export", str(doc), "--cached", "--format", fmt,
            "--deterministic", "--out", artifact.name, "--json",
        ]
    stdout_path = workdir / "stdout.txt"
    stderr_path = workdir / "stderr.txt"
    stats_path = workdir / "resource-stats.json"
    env = dict(env)
    if collect_resource_stats:
        # Set only for an explicit benchmark-instrumented build. Normal
        # production builds have no environment-triggered file writer.
        env["MAD_IMAGE_RESOURCE_STATS"] = str(stats_path)
    initial_bytes = file_bytes(run_dir)
    sampler = StorageSampler([workdir])
    tmp_sampler = StorageSampler([tmpdir])
    samplers_started = False

    def start_samplers():
        nonlocal samplers_started
        samplers_started = True
        sampler.start()
        tmp_sampler.start()

    try:
        measure_report = workdir / "measure.json"
        timing = measure_child(argv, run_dir, env, stdout_path, stderr_path, timeout,
                               max_file_bytes=max_output_bytes,
                               child_started=start_samplers,
                               report_path=measure_report)
        try:
            measure_report.unlink()
        except OSError:
            pass
    finally:
        sampler.stop_event.set()
        tmp_sampler.stop_event.set()
        if samplers_started:
            sampler.join(timeout=1)
            tmp_sampler.join(timeout=1)
    final_workdir_bytes = file_bytes(workdir)
    tmp_peak = max(tmp_sampler.peak, file_bytes(tmpdir))
    # File totals were sampled over the whole work tree; report the maximum observed.
    workdir_peak = max(sampler.peak, initial_bytes, final_workdir_bytes)
    if timing["timed_out"]:
        raise ValidationError(
            "operation %s %s exceeded %ss timeout and was killed"
            % (cell_key, operation, timeout)
        )
    if timing["exit_code"] == -signal.SIGXFSZ:
        raise ValidationError(
            "operation %s %s exceeded --max-output-bytes safety limit %d during execution; stopped"
            % (cell_key, operation, max_output_bytes)
        )
    if timing["exit_code"] != 0:
        raise ValidationError(
            "operation %s %s exited %d: %s"
            % (cell_key, operation, timing["exit_code"], stderr_path.read_text(encoding="utf-8", errors="replace")[:1000])
        )
    output_bytes = 0
    output_sha = None
    if artifact is not None:
        if not artifact.exists():
            raise ValidationError("operation %s %s wrote no artifact" % (cell_key, operation))
        output_bytes = artifact.stat().st_size
        if output_bytes > max_output_bytes:
            raise ValidationError(
                "operation %s %s artifact %d bytes exceeds safety limit %d; stopping"
                % (cell_key, operation, output_bytes, max_output_bytes)
            )
        output_sha = sha256_file(artifact)
    leftovers = check_no_staging(run_dir)
    if leftovers:
        raise ValidationError("staging files left behind: %s" % leftovers)
    validation = validate_output(
        operation, artifact, stdout_path, expected, manifest_cell["rows"],
        manifest_cell["mode"], pngs, page_count, assignments=assignments,
        check_efficiency=check_efficiency, cell=manifest_cell,
        check_geometry=check_geometry
    )
    resource_stats = None
    if collect_resource_stats and stats_path.exists():
        try:
            resource_stats = json.loads(stats_path.read_text(encoding="utf-8"))
        except (ValueError, OSError):
            resource_stats = {"parse_error": True}
    if artifact is not None and operation == "export_pdf" and pdf_keep_dir is not None and not warmup:
        pdf_keep_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(artifact, pdf_keep_dir / ("%s-%s.pdf" % (cell_key, binary_label)))
    sample = {
        "cell": cell_key,
        "mode": manifest_cell["mode"],
        "rows": manifest_cell["rows"],
        "operation": operation,
        "warmup": warmup,
        "index": run_index,
        "timing": timing,
        "output_bytes": output_bytes,
        "output_sha256": output_sha,
        "workdir_peak_bytes": workdir_peak,
        "tmp_peak_bytes": tmp_peak,
        "final_workdir_bytes": final_workdir_bytes,
        "prepare_ms": prepare_ms,
        "page_count": validation.get("page_count", page_count),
        "validation": validation,
        "resource_stats": resource_stats,
    }
    if side is not None:
        sample["side"] = side
        sample["binary_sha256"] = sha256_file(mad)
    shutil.rmtree(workdir, ignore_errors=True)
    return sample, validation


def numeric_stats(values):
    values = list(values)
    return {
        "count": len(values),
        "min": min(values),
        "max": max(values),
        "median": statistics.median(values),
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--mad", required=True, help="built mad CLI executable")
    parser.add_argument("--baseline-mad", default=None,
                        help="optional baseline mad CLI for interleaved paired runs")
    parser.add_argument("--out", required=True, help="output directory outside the repository")
    parser.add_argument("--modes", default=",".join(MODES),
                        help="comma-separated fixture modes: %s" % ",".join(ALL_MODES))
    parser.add_argument("--rows", default="100,1000", help="comma-separated row counts (small,large)")
    parser.add_argument("--runs", type=int, default=3, help="measured repeats per cell")
    parser.add_argument("--warmup", type=int, default=1, help="warm-up samples per cell")
    parser.add_argument("--timeout", type=float, default=180.0, help="per-operation timeout seconds")
    parser.add_argument("--max-output-bytes", type=int, default=128 * 1024 * 1024,
                        help="stop if one artifact exceeds this many bytes")
    parser.add_argument("--operations", default=",".join(OPERATIONS))
    parser.add_argument("--label", default="mad", help="label for kept PDF artifacts")
    parser.add_argument("--keep-pdf", action="store_true",
                        help="keep the measured PDF per cell under <out>/pdf-artifacts")
    parser.add_argument("--check-efficiency", action="store_true",
                        help="also assert embedded resource reuse (separate from correctness)")
    parser.add_argument("--resource-stats", action="store_true",
                        help="collect operation resource counters from an explicit benchmark-instrumented build "
                             "(normal production builds never write the counter file)")
    parser.add_argument("--rotating-count", type=int, default=40,
                        help="unique entries in the rotating fixture (default 40, max 150)")
    parser.add_argument("--rotating-image-size", type=int, default=16,
                        help="source PNG width/height for the rotating fixture (default 16, max 128)")
    args = parser.parse_args(argv)
    global ROTATING_COUNT, ROTATING_IMAGE_SIZE
    if args.rotating_count < 1 or args.rotating_count > 150:
        raise SystemExit("--rotating-count must be between 1 and 150")
    if args.rotating_image_size < 4 or args.rotating_image_size > 128:
        raise SystemExit("--rotating-image-size must be between 4 and 128")
    ROTATING_COUNT = args.rotating_count
    ROTATING_IMAGE_SIZE = args.rotating_image_size
    mad = Path(args.mad).resolve()
    if not mad.is_file() or not os.access(mad, os.X_OK):
        raise SystemExit("mad binary is not executable: %s" % mad)
    baseline_mad = Path(args.baseline_mad).resolve() if args.baseline_mad else None
    if baseline_mad is not None and (not baseline_mad.is_file() or not os.access(baseline_mad, os.X_OK)):
        raise SystemExit("baseline mad binary is not executable: %s" % baseline_mad)
    selected_modes = [item.strip() for item in args.modes.split(",") if item.strip()]
    if not selected_modes:
        raise SystemExit("--modes needs at least one mode")
    for mode_name in selected_modes:
        if mode_name not in ALL_MODES:
            raise SystemExit("unknown mode %s" % mode_name)
    if len(set(selected_modes)) != len(selected_modes):
        raise SystemExit("duplicate entries in --modes")
    row_counts = [int(item) for item in args.rows.split(",") if item.strip()]
    if len(row_counts) < 2 or any(rows <= 0 for rows in row_counts):
        raise SystemExit("--rows needs at least two positive row counts")
    if args.runs < 1:
        raise SystemExit("--runs must be at least 1")
    if args.warmup < 0:
        raise SystemExit("--warmup must be non-negative")
    if args.timeout <= 0:
        raise SystemExit("--timeout must be positive")
    if args.max_output_bytes <= 0:
        raise SystemExit("--max-output-bytes must be positive")
    if row_counts != sorted(row_counts):
        row_counts = sorted(row_counts)
    operations = [item.strip() for item in args.operations.split(",") if item.strip()]
    if not operations:
        raise SystemExit("--operations needs at least one operation")
    for operation in operations:
        if operation not in OPERATIONS:
            raise SystemExit("unknown operation %s" % operation)
    out = Path(args.out).resolve()
    repo_root = REPO_ROOT.resolve()
    if out == repo_root or repo_root in out.parents:
        raise SystemExit("--out must be outside the repository: %s" % out)
    if out.exists() and any(out.iterdir()):
        raise SystemExit("--out must be a fresh or empty directory: %s" % out)
    out.mkdir(parents=True, exist_ok=True)
    work_root = out / "work"
    work_root.mkdir()
    generator = MadRunner(mad, out / "fixture-home")
    fixtures, manifest = generate_fixtures(generator, out, row_counts, selected_modes)
    version = generator.json(["version", "--json"], out)
    metadata = {
        "os": platform.platform(),
        "arch": platform.machine(),
        "python": sys.version.split()[0],
        "binary": str(mad),
        "binary_sha256": sha256_file(mad),
        "version": version,
        "fixture_manifest": manifest,
        "runs": args.runs,
        "warmup": args.warmup,
        "operations": operations,
        "modes": selected_modes,
        "rotating_count": ROTATING_COUNT,
        "rotating_image_size": ROTATING_IMAGE_SIZE,
        "rows": row_counts,
        "timing_method": "CLOCK_MONOTONIC inside the fork/wait4 helper around fork/exec/wait; child CPU and peak RSS from wait4 rusage",
        "maxrss_units": "bytes (Linux ru_maxrss KiB normalized; macOS ru_maxrss bytes)",
        "maxrss_method": "tiny fork/wait4 helper child (rss_exec.c) so measured ru_maxrss excludes the Python benchmark parent; direct fallback marked in each sample timing.rss_method",
        "storage_sampling": "5 ms polling of the working tree and TMPDIR; short transient spikes may be missed; CLI staging files are checked for leftovers",
        "resource_stats_channel": (
            "explicit MAD_IMAGE_RESOURCE_BENCHMARK_DIAGNOSTICS build writes per-sample JSON to "
            "MAD_IMAGE_RESOURCE_STATS; normal production builds have no writer and ignore the variable"
            if args.resource_stats else
            "not collected (production timing mode; no environment diagnostics file is set or read)"),
        "limitation": (
            "Headless CLI process metrics (includes startup/teardown); "
            "no Core Graphics drawing on Linux and no physical iOS measurement. "
            "The document store duplicates each element's PNG bytes; there is no shared document resource table."
        ),
    }
    if baseline_mad is not None:
        baseline_version = MadRunner(baseline_mad, out / "baseline-version-home").json(
            ["version", "--json"], out)
        metadata["paired"] = True
        metadata["baseline_binary"] = str(baseline_mad)
        metadata["baseline_binary_sha256"] = sha256_file(baseline_mad)
        metadata["baseline_version"] = baseline_version
        metadata["paired_validation"] = {
            "baseline": "data/pagination/placement-count/content-identity checks; geometry and efficiency assertions skipped because the baseline has a known image sizing defect and duplicate resource embedding",
            "candidate": "strict geometry, content identity and (when requested) resource-efficiency assertions",
        }
    samples = []
    summary = {}
    sides = [{
        "name": "candidate",
        "mad": mad,
        "label": args.label,
        "check_geometry": True,
        "check_efficiency": args.check_efficiency,
    }]
    if baseline_mad is not None:
        sides = [
            {
                "name": "baseline",
                "mad": baseline_mad,
                "label": args.label + "-baseline",
                "check_geometry": False,
                "check_efficiency": False,
            },
            {
                "name": "candidate",
                "mad": mad,
                "label": args.label + "-candidate",
                "check_geometry": True,
                "check_efficiency": args.check_efficiency,
            },
        ]
    raw_path = out / "samples.jsonl"
    with open(raw_path, "w", encoding="utf-8") as raw:
        page_counts = {}
        for rows in row_counts:
            for mode in selected_modes:
                cell_key = "%s-%d" % (mode, rows)
                cell_manifest = manifest["cells"][cell_key]
                cell_dir = fixtures / cell_key
                pngs = make_pngs_for_mode(mode)
                expected = expected_rows(rows)
                # Page count comes from the json-report file; validated once per cell.
                probe_dir = work_root / ("probe-%s-%d" % (cell_key, os.getpid()))
                probe_home = probe_dir / "home"
                probe_tmp = probe_dir / "tmp"
                probe_home.mkdir(parents=True)
                probe_tmp.mkdir()
                run_dir, doc, env, _ = prepare_workdir(
                    cell_dir, cell_manifest, probe_dir, "export_json_report",
                    mad, probe_home, probe_tmp
                )
                probe_artifact = run_dir / "probe.json"
                process = subprocess.run(
                    [str(mad), "export", str(doc), "--cached", "--format", "json-report",
                     "--deterministic", "--out", probe_artifact.name, "--json"],
                    cwd=str(run_dir), env=env, stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=args.timeout,
                )
                if process.returncode != 0:
                    raise ValidationError(
                        "probe json-report failed: %s"
                        % process.stderr.decode("utf-8", "replace")[:1000]
                    )
                probe_obj = json.loads(probe_artifact.read_text(encoding="utf-8"))
                page_count = len(probe_obj["report"]["pages"])
                page_counts[cell_key] = page_count
                validate_json_report(
                    probe_artifact, expected, rows, mode, page_count, cell=cell_manifest)
                assignments = image_assignments_from_report(
                    probe_obj, mode, cell=cell_manifest)
                expected_images = expected_total_image_lines(
                    cell_manifest["layout_images"], rows, page_count)
                actual_images = sum(len(entries) for entries in assignments)
                if actual_images != expected_images:
                    raise ValidationError(
                        "report image placements %d != expected %d for %s"
                        % (actual_images, expected_images, cell_key))
                report_frames = [
                    [[float(value) for value in line["frame"]] for section in page["sections"]
                     for row in section["rows"] for line in row["lines"]]
                    for page in probe_obj["report"]["pages"]
                ]
                expected_dir = out / "expected"
                expected_dir.mkdir(exist_ok=True)
                (expected_dir / (cell_key + ".json")).write_text(
                    json.dumps({
                        "cell": cell_key, "mode": mode, "rows": rows, "page_count": page_count,
                        "assignments": assignments, "report_line_frames": report_frames,
                        "png_sha256": [sha256_bytes(png) for png in pngs],
                        "layout_images": cell_manifest["layout_images"],
                        "unique_image_count": cell_manifest["unique_image_count"],
                    }, indent=2, sort_keys=True) + "\n", encoding="utf-8")
                shutil.rmtree(probe_dir, ignore_errors=True)
                pdf_keep_dir = (out / "pdf-artifacts") if args.keep_pdf else None
                for operation in operations:
                    measured_by_side = {}
                    for side in sides:
                        sample, _ = run_sample(
                            side["mad"], cell_dir, cell_manifest, cell_key, operation,
                            0, True, work_root, args.timeout,
                            args.max_output_bytes, expected, pngs, page_count,
                            assignments=assignments, pdf_keep_dir=None,
                            binary_label=side["label"], check_efficiency=side["check_efficiency"],
                            check_geometry=side["check_geometry"], side=side["name"],
                            collect_resource_stats=args.resource_stats,
                        )
                        raw.write(json.dumps(sample, sort_keys=True) + "\n")
                        raw.flush()
                    for run_index in range(args.runs):
                        order = sides
                        if len(sides) > 1 and run_index % 2 == 1:
                            order = list(reversed(sides))
                        for side in order:
                            sample, validation = run_sample(
                                side["mad"], cell_dir, cell_manifest, cell_key, operation,
                                run_index, False, work_root, args.timeout,
                                args.max_output_bytes, expected, pngs, page_count,
                                assignments=assignments, pdf_keep_dir=pdf_keep_dir,
                                binary_label=side["label"], check_efficiency=side["check_efficiency"],
                                check_geometry=side["check_geometry"], side=side["name"],
                                collect_resource_stats=args.resource_stats,
                            )
                            measured_by_side.setdefault(side["name"], []).append(sample)
                            raw.write(json.dumps(sample, sort_keys=True) + "\n")
                            raw.flush()
                    for side in sides:
                        sample_list = measured_by_side[side["name"]]
                        if len(sides) > 1:
                            key = "%s|%s|%s" % (cell_key, operation, side["name"])
                        else:
                            key = "%s|%s" % (cell_key, operation)
                        entry = {
                            "mode": mode,
                            "rows": rows,
                            "operation": operation,
                            "side": side["name"],
                            "binary_sha256": sha256_file(side["mad"]),
                            "page_count": page_count,
                            "runs": len(sample_list),
                            "wall_ms": numeric_stats([s["timing"]["wall_ns"] / 1e6 for s in sample_list]),
                            "cpu_user_ms": numeric_stats([s["timing"]["cpu_user_ns"] / 1e6 for s in sample_list]),
                            "cpu_sys_ms": numeric_stats([s["timing"]["cpu_sys_ns"] / 1e6 for s in sample_list]),
                            "maxrss_mb": numeric_stats([s["timing"]["maxrss_bytes"] / (1024 * 1024) for s in sample_list]),
                            "output_bytes": numeric_stats([s["output_bytes"] for s in sample_list]),
                            "workdir_peak_mb": numeric_stats([s["workdir_peak_bytes"] / (1024 * 1024) for s in sample_list]),
                            "tmp_peak_mb": numeric_stats([s["tmp_peak_bytes"] / (1024 * 1024) for s in sample_list]),
                            "final_workdir_bytes": numeric_stats([s["final_workdir_bytes"] for s in sample_list]),
                            "prepare_ms": numeric_stats([s["prepare_ms"] or 0.0 for s in sample_list]),
                            "output_sha256": sorted({s["output_sha256"] for s in sample_list if s["output_sha256"]}),
                            "validation": [s["validation"] for s in sample_list],
                            "resource_stats": [s["resource_stats"] for s in sample_list],
                        }
                        summary[key] = entry
                        print(
                            "%-16s %-18s %-9s wall=%7.1fms rss=%6.1fMB pages=%d out=%d"
                            % (
                                cell_key, operation, side["name"],
                                entry["wall_ms"]["median"],
                                entry["maxrss_mb"]["median"],
                                page_count,
                                int(entry["output_bytes"]["median"]),
                            )
                        )
                        samples.append(entry)
    paired_comparison = {}
    if baseline_mad is not None:
        for rows in row_counts:
            for mode in selected_modes:
                cell_key = "%s-%d" % (mode, rows)
                for operation in operations:
                    baseline_entry = summary.get("%s|%s|baseline" % (cell_key, operation))
                    candidate_entry = summary.get("%s|%s|candidate" % (cell_key, operation))
                    if not baseline_entry or not candidate_entry:
                        continue
                    def ratio(field):
                        base = baseline_entry[field]["median"]
                        cand = candidate_entry[field]["median"]
                        return (cand / base) if base else None
                    paired_comparison["%s|%s" % (cell_key, operation)] = {
                        "wall_ms_ratio_candidate_over_baseline": ratio("wall_ms"),
                        "maxrss_mb_ratio_candidate_over_baseline": ratio("maxrss_mb"),
                        "output_bytes_ratio_candidate_over_baseline": ratio("output_bytes"),
                        "baseline_wall_ms_median": baseline_entry["wall_ms"]["median"],
                        "candidate_wall_ms_median": candidate_entry["wall_ms"]["median"],
                        "baseline_maxrss_mb_median": baseline_entry["maxrss_mb"]["median"],
                        "candidate_maxrss_mb_median": candidate_entry["maxrss_mb"]["median"],
                        "baseline_output_bytes_median": baseline_entry["output_bytes"]["median"],
                        "candidate_output_bytes_median": candidate_entry["output_bytes"]["median"],
                    }
    result = {"metadata": metadata, "page_counts": page_counts, "summary": summary}
    if paired_comparison:
        result["paired_comparison"] = paired_comparison
    (out / "summary.json").write_text(
        json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValidationError as error:
        print("image_workload validation error: %s" % error, file=sys.stderr)
        sys.exit(1)
