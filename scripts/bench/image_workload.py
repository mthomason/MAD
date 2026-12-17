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
import base64
import csv
import hashlib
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
import threading
import time
import uuid
import zlib
from decimal import Decimal
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MODES = ("none", "repeated", "distinct")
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


def png_chunk(kind, data):
    return (
        struct.pack(">I", len(data))
        + kind
        + data
        + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    )


def make_png(width, height, seed):
    """A small deterministic patterned RGB PNG (no third-party dependencies)."""
    base = COLOURS[seed % len(COLOURS)]
    rows = bytearray()
    for y in range(height):
        rows.append(0)  # filter type None
        for x in range(width):
            if ((x // 8) + (y // 8) + seed) % 2 == 0:
                r, g, b = base
            else:
                r, g, b = 255 - base[0], 255 - base[1], 255 - base[2]
            if x == 0 or y == 0 or x == width - 1 or y == height - 1:
                r, g, b = 0, 0, 0
            rows.extend((r & 0xFF, g & 0xFF, b & 0xFF))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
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


def layout_model(runner, workdir, rows, mode):
    pngs = [make_png(IMAGE_WIDTH, IMAGE_HEIGHT, index) for index in range(5)]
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
    header = next(section for section in layout["sections"] if section["type"] == "page-header")
    detail = next(section for section in layout["sections"] if section["type"] == "detail")
    next_id = max(element["id"] for element in layout["elements"]) + 1
    if mode != "none":
        def add_image(section, x, y, width, height, png):
            nonlocal next_id
            layout["elements"].append({
                "id": next_id,
                "kind": "image",
                "section": section["id"],
                "frame": {"x": x, "y": y, "width": width, "height": height},
                "image": base64.b64encode(png).decode("ascii"),
            })
            next_id += 1

        add_image(header, 260, 2, 20, 20, pngs[0])
        for index in range(4):
            png_index = 0 if mode == "repeated" else index + 1
            add_image(detail, 260 + index * 24, 2, 20, 20, pngs[png_index])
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
    return pngs


def generate_fixtures(runner, root, row_counts):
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
        "modes": list(MODES),
        "cells": {},
    }
    try:
        for rows in row_counts:
            for mode in MODES:
                cell_key = "%s-%d" % (mode, rows)
                generated = generation_root / cell_key
                generated.mkdir()
                builder = MadRunner(runner.mad, root / "fixture-home" / cell_key)
                pngs = layout_model(builder, generated, rows, mode)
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
                manifest["cells"][cell_key] = {
                    "mode": mode,
                    "rows": rows,
                    "template": "%s-%d/Template.mad" % (mode, rows),
                    "sqlite": "%s-%d/source.sqlite3" % (mode, rows),
                    "template_sha256": sha256_file(cell_dir / "Template.mad"),
                    "sqlite_sha256": sha256_file(cell_dir / "source.sqlite3"),
                    "template_bytes": (cell_dir / "Template.mad").stat().st_size,
                    "png_count": 5,
                    "png_width": IMAGE_WIDTH,
                    "png_height": IMAGE_HEIGHT,
                    "png_sha256": png_hashes,
                    "png_total_bytes": sum(len(png) for png in pngs),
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


def measure_child(argv, cwd, env, stdout_path, stderr_path, timeout,
                  max_file_bytes=None, child_started=None):
    def limit_file_size():
        if resource is not None and max_file_bytes is not None:
            resource.setrlimit(resource.RLIMIT_FSIZE, (max_file_bytes, max_file_bytes))

    with open(stdout_path, "wb") as stdout_handle, open(stderr_path, "wb") as stderr_handle:
        start = time.perf_counter_ns()
        process = subprocess.Popen(
            [str(arg) for arg in argv],
            cwd=str(cwd),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=stdout_handle,
            stderr=stderr_handle,
            preexec_fn=limit_file_size if max_file_bytes is not None and resource is not None else None,
        )
        if child_started is not None:
            child_started()
        timed_out = threading.Event()

        def kill():
            timed_out.set()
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
    cpu_user_ns = int(round(rusage.ru_utime * 1_000_000_000))
    cpu_sys_ns = int(round(rusage.ru_stime * 1_000_000_000))
    maxrss = int(rusage.ru_maxrss)
    if sys.platform != "darwin":
        maxrss *= 1024
    return {
        "wall_ns": end - start,
        "cpu_user_ns": cpu_user_ns,
        "cpu_sys_ns": cpu_sys_ns,
        "cpu_total_ns": cpu_user_ns + cpu_sys_ns,
        "maxrss_bytes": maxrss,
        "exit_code": process.returncode,
        "timed_out": timed_out.is_set() or process.returncode == -signal.SIGKILL,
    }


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


def validate_json_report(path, expected, rows, mode, page_count):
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
                    if line.get("image") is True:
                        image_lines += 1
                    if line.get("kind") == "LabelDynamic" and isinstance(line.get("text"), str):
                        text_cells.append(line["text"])
    header_images = 0 if mode == "none" else 1
    detail_images = 0 if mode == "none" else 4
    expected_images = header_images * page_count + detail_images * rows
    if image_lines != expected_images:
        raise ValidationError(
            "json-report image lines %d != %d" % (image_lines, expected_images)
        )
    expected_names = [name for _, name, _, _ in expected if name]
    if [text for text in text_cells if text.startswith("Item ")] != expected_names:
        raise ValidationError("json-report detail names differ from the source")
    return {"page_count": page_count, "image_lines": image_lines}


def validate_html(path, expected, rows, mode, page_count, pngs):
    data = Path(path).read_bytes()
    html = data.decode("utf-8")
    count = page_count_html(html)
    if count != page_count:
        raise ValidationError("HTML page count %d != %d" % (count, page_count))
    payloads = parse_html_images(html)
    header_images = 0 if mode == "none" else 1
    detail_images = 0 if mode == "none" else 4
    expected_count = header_images * page_count + detail_images * rows
    if len(payloads) != expected_count:
        raise ValidationError("HTML images %d != %d" % (len(payloads), expected_count))
    decoded = [base64.b64decode(payload) for payload in payloads]
    allowed = {
        "none": set(),
        "repeated": {pngs[0]},
        "distinct": set(pngs),
    }[mode]
    for blob in decoded:
        if blob not in allowed:
            raise ValidationError("HTML image payload is not an expected fixture PNG")
    if mode == "none" and payloads:
        raise ValidationError("no-image HTML carries an image")
    if mode == "repeated" and len(set(decoded)) > 1:
        raise ValidationError("repeated-logo HTML carries distinct images")
    if mode == "distinct" and len(set(decoded)) != 5:
        raise ValidationError("distinct HTML carries %d unique images" % len(set(decoded)))
    for _, name, _, _ in (expected[0], expected[len(expected) // 2], expected[-1]):
        if name and name not in html:
            raise ValidationError("HTML is missing detail text %r" % name)
    return {"page_count": count, "html_image_count": len(payloads), "html_bytes": len(data)}


def validate_pdf(path, expected, rows, mode, page_count):
    data = Path(path).read_bytes()
    count = page_count_pdf(data)
    if count != page_count:
        raise ValidationError("PDF pages %d != %d" % (count, page_count))
    header_images = 0 if mode == "none" else 1
    detail_images = 0 if mode == "none" else 4
    expected_images = header_images * page_count + detail_images * rows
    objects = re.findall(rb"\d+\s+0\s+obj\b(.*?)endobj", data, re.S)
    image_objects = [body for body in objects if re.search(rb"/Subtype\s*/Image\b", body)]
    if len(image_objects) != expected_images:
        raise ValidationError(
            "PDF image objects %d != %d" % (len(image_objects), expected_images)
        )
    decoded_hashes = set()
    for body in image_objects:
        match = re.search(rb"stream\r?\n(.*?)\r?\nendstream", body, re.S)
        if match is None:
            raise ValidationError("PDF image object has no stream")
        try:
            raw = zlib.decompress(match.group(1))
        except zlib.error as error:
            raise ValidationError("PDF image stream does not decompress: %s" % error)
        if len(raw) != IMAGE_WIDTH * IMAGE_HEIGHT * 3:
            raise ValidationError(
                "PDF image stream bytes %d != %d" % (len(raw), IMAGE_WIDTH * IMAGE_HEIGHT * 3)
            )
        decoded_hashes.add(sha256_bytes(raw))
    expected_unique = {"none": 0, "repeated": 1, "distinct": 5}[mode]
    if len(decoded_hashes) != expected_unique:
        raise ValidationError(
            "PDF unique images %d != %d" % (len(decoded_hashes), expected_unique)
        )
    return {
        "page_count": count,
        "pdf_bytes": len(data),
        "pdf_images": len(image_objects),
        "pdf_unique_images": len(decoded_hashes),
    }


def validate_output(operation, artifact, stdout_path, expected, rows, mode, pngs, page_count):
    if operation == "refresh":
        return verify_refresh(stdout_path, rows)
    if operation == "export_csv":
        return validate_csv(artifact, expected, rows)
    if operation == "export_json_report":
        return validate_json_report(artifact, expected, rows, mode, page_count)
    if operation == "export_html":
        return validate_html(artifact, expected, rows, mode, page_count, pngs)
    if operation == "export_pdf":
        return validate_pdf(artifact, expected, rows, mode, page_count)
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
               workdir_root, timeout, max_output_bytes, expected, pngs, page_count):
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
        timing = measure_child(argv, run_dir, env, stdout_path, stderr_path, timeout,
                               max_file_bytes=max_output_bytes,
                               child_started=start_samplers)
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
        manifest_cell["mode"], pngs, page_count
    )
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
    }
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
    parser.add_argument("--out", required=True, help="output directory outside the repository")
    parser.add_argument("--rows", default="100,1000", help="comma-separated row counts (small,large)")
    parser.add_argument("--runs", type=int, default=3, help="measured repeats per cell")
    parser.add_argument("--warmup", type=int, default=1, help="warm-up samples per cell")
    parser.add_argument("--timeout", type=float, default=180.0, help="per-operation timeout seconds")
    parser.add_argument("--max-output-bytes", type=int, default=128 * 1024 * 1024,
                        help="stop if one artifact exceeds this many bytes")
    parser.add_argument("--operations", default=",".join(OPERATIONS))
    args = parser.parse_args(argv)
    mad = Path(args.mad).resolve()
    if not mad.is_file() or not os.access(mad, os.X_OK):
        raise SystemExit("mad binary is not executable: %s" % mad)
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
    fixtures, manifest = generate_fixtures(generator, out, row_counts)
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
        "rows": row_counts,
        "timing_method": "perf_counter_ns around Popen + os.wait4 rusage",
        "maxrss_units": "bytes (Linux ru_maxrss KiB normalized; macOS ru_maxrss bytes)",
        "storage_sampling": "5 ms polling of the working tree and TMPDIR; short transient spikes may be missed; CLI staging files are checked for leftovers",
        "limitation": (
            "Headless Linux CLI process metrics (includes startup/teardown); "
            "no Core Graphics drawing and no physical iOS measurement. "
            "The document store duplicates each element's PNG bytes; there is no shared resource table."
        ),
    }
    samples = []
    summary = {}
    raw_path = out / "samples.jsonl"
    with open(raw_path, "w", encoding="utf-8") as raw:
        page_counts = {}
        for rows in row_counts:
            for mode in MODES:
                cell_key = "%s-%d" % (mode, rows)
                cell_manifest = manifest["cells"][cell_key]
                cell_dir = fixtures / cell_key
                # Recompute the PNG payloads deterministically for validation.
                if mode == "none":
                    pngs = [make_png(IMAGE_WIDTH, IMAGE_HEIGHT, index) for index in range(5)]
                else:
                    pngs = [make_png(IMAGE_WIDTH, IMAGE_HEIGHT, index) for index in range(5)]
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
                validate_json_report(probe_artifact, expected, rows, mode, page_count)
                shutil.rmtree(probe_dir, ignore_errors=True)
                for operation in operations:
                    for warm_index in range(args.warmup):
                        sample, _ = run_sample(
                            mad, cell_dir, cell_manifest, cell_key, operation,
                            warm_index, True, work_root, args.timeout,
                            args.max_output_bytes, expected, pngs, page_count
                        )
                        raw.write(json.dumps(sample, sort_keys=True) + "\n")
                        raw.flush()
                    measured = []
                    for run_index in range(args.runs):
                        sample, validation = run_sample(
                            mad, cell_dir, cell_manifest, cell_key, operation,
                            run_index, False, work_root, args.timeout,
                            args.max_output_bytes, expected, pngs, page_count
                        )
                        measured.append(sample)
                        raw.write(json.dumps(sample, sort_keys=True) + "\n")
                        raw.flush()
                    key = "%s|%s" % (cell_key, operation)
                    sample_list = measured
                    entry = {
                        "mode": mode,
                        "rows": rows,
                        "operation": operation,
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
                    }
                    summary[key] = entry
                    print(
                        "%-16s %-18s wall=%7.1fms rss=%6.1fMB pages=%d out=%d"
                        % (
                            cell_key, operation,
                            entry["wall_ms"]["median"],
                            entry["maxrss_mb"]["median"],
                            page_count,
                            int(entry["output_bytes"]["median"]),
                        )
                    )
                    samples.append(entry)
    result = {"metadata": metadata, "page_counts": page_counts, "summary": summary}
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
