#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Generate the deterministic benchmark fixtures for the native CLI.

Usage:
	python3 -I scripts/bench/generate_fixtures.py \
		--mad /tmp/mad-rel-head/mad --out /tmp/mad-bench/fixtures

The generator uses the supplied CLI only for fixture creation and for a
one-time correctness check of each fixture; the measured builds are verified
again by run_bench.py.  Every source database is SQLite and every expected
value is computed independently in Python from the generated SQLite source.
"""

import argparse
import base64
import bz2
import hashlib
import io
import json
import os
import random
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib
from decimal import Decimal
from pathlib import Path


def _load_bench_pdf():
	import importlib.util
	path = Path(__file__).resolve().with_name("bench_pdf.py")
	spec = importlib.util.spec_from_file_location("mad_bench_pdf", path)
	module = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(module)
	return module


bench_pdf = _load_bench_pdf()

REPO_ROOT = Path(__file__).resolve().parents[2]
SALES_SCRIPT = REPO_ROOT / "CLI" / "Tests" / "run-sales-first-report-tests.sh"

REGIONS = ["Central", "East", "North", "Northeast", "South", "Southwest", "West"]
GROUPED_ROWS = 10000
DETAIL_ROWS = 50000
INVOICE_COUNT = 3000
ACCOUNT_COUNT = 500
ARCHIVE_IMAGE_COUNT = 40
ARCHIVE_IMAGE_WIDTH = 256
ARCHIVE_IMAGE_HEIGHT = 256
ARCHIVE_IMAGE_SEED = 20261214

PRODUCT_WORDS = [
	"Adapter", "Bearing", "Cable", "Drill", "Filter", "Gasket", "Hinge",
	"Lamp", "Module", "Nozzle", "Pump", "Relay", "Sensor", "Valve", "Washer",
]
DESCRIPTOR_WORDS = [
	"Compact", "Heavy-Duty", "Industrial", "Precision", "Standard", "Thermal",
	"Vibration-Isolated", "Waterproof", "Reinforced", "Modular",
]
CITY_WORDS = [
	"Zürich", "München", "Tokyo", "Montréal", "São Paulo", "New York",
	"London", "Sydney", "Seattle", "Lyon",
]
CUSTOMER_WORDS = [
	"Alpine Works", "Bright Supply", "Cedar Group", "Delta Manufacturing",
	"Evergreen Retail", "Fjord Systems", "Granite Logistics", "Harbor Trade",
	"Indigo Services", "Juniper Holdings", "Kestrel Labs", "Lumen Partners",
]


def cents_text(cents):
	return f"{cents // 100}.{cents % 100:02d}"


def sha256_bytes(data):
	return hashlib.sha256(data).hexdigest()


def sha256_file(path):
	digest = hashlib.sha256()
	with open(path, "rb") as handle:
		for block in iter(lambda: handle.read(1024 * 1024), b""):
			digest.update(block)
	return digest.hexdigest()


def canonical_sha256(rows):
	text = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
	return sha256_bytes(text.encode("utf-8"))


def pdf_page_count(path):
	data = Path(path).read_bytes()
	if not data.startswith(b"%PDF-"):
		raise RuntimeError(f"validation export {path} is not a PDF")
	pages = len(re.findall(rb"/Type\s*/Page\b", data))
	if pages > 0:
		return pages
	counts = [int(value) for value in re.findall(rb"/Count\s+(\d+)", data)]
	if counts:
		return max(counts)
	raise RuntimeError(f"could not read a page count from {path}")


def fixture_pdf_page_count(runner, validation, doc_name):
	output = validation / "validation.pdf"
	runner.json(
		["export", doc_name, "--cached", "--format", "pdf", "--deterministic",
		 "--out", output.name, "--json"],
		validation,
	)
	count = pdf_page_count(output)
	output.unlink()
	return count


def sorted_canonical_rows(rows):
	return sorted(
		rows,
		key=lambda row: json.dumps(row, ensure_ascii=False, separators=(",", ":")),
	)


def logical_name(column):
	key = column.get("key") or ""
	if "." in key:
		return key.split(".")[-1].strip('"')
	if key:
		return key.strip('"')
	return (column.get("name") or "").strip('"')


def columns_summary(columns):
	return [
		{
			"key": column.get("key"),
			"name": column.get("name"),
			"type": column.get("type"),
			"encoding": column.get("encoding"),
		}
		for column in columns
	]


def logical_row(row, columns, logical_order):
	by_name = {}
	for index, column in enumerate(columns):
		by_name[logical_name(column)] = row[index]
	missing = [name for name in logical_order if name not in by_name]
	if missing:
		raise AssertionError(f"result columns missing logical fields: {missing}; columns={columns}")
	return [by_name[name] for name in logical_order]


def canonical_rows_from_result(result, logical_order):
	columns = result["columns"]
	rows = [logical_row(row, columns, logical_order) for row in result["rows"]]
	return columns_summary(columns), rows


def expected_block(logical_order, logical_types, rows, extra=None):
	block = {
		"logical_columns": list(logical_order),
		"logical_types": logical_types,
		"row_count": len(rows),
		"rows_sha256": canonical_sha256(rows),
	}
	if extra:
		block.update(extra)
	return block


class MadRunner:
	def __init__(self, mad_path, home):
		self.mad = str(mad_path)
		self.home = str(home)
		Path(home).mkdir(parents=True, exist_ok=True)

	def env(self, extra=None):
		env = dict(os.environ)
		for key in ("MAD_CLI_TEST_TRACE", "MAD_SALES_FIXTURE_DIR", "MAD_BIN"):
			env.pop(key, None)
		env["LLVM_PROFILE_FILE"] = "/dev/null"
		env["CFFIXED_USER_HOME"] = self.home
		env["MAD_LOCALE"] = "en"
		env["NO_COLOR"] = "1"
		if extra:
			env.update(extra)
		return env

	def run(self, args, cwd, check=True, timeout=600, extra_env=None):
		process = subprocess.run(
			[self.mad] + [str(arg) for arg in args],
			cwd=str(cwd),
			env=self.env(extra_env),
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

	def json(self, args, cwd, timeout=600, extra_env=None):
		process = self.run(args, cwd, timeout=timeout, extra_env=extra_env)
		try:
			return json.loads(process.stdout.decode("utf-8"))
		except Exception as error:
			raise RuntimeError(
				"invalid JSON from %s: %s\nstdout: %s\nstderr: %s"
				% (args, error, process.stdout[:1000], process.stderr[:1000])
			)


def create_sqlite(path, script, rows=None):
	if path.exists():
		path.unlink()
	connection = sqlite3.connect(path)
	connection.executescript(script)
	if rows:
		for statement, values in rows:
			connection.executemany(statement, values)
	connection.commit()
	connection.close()


def generate_sales(runner, out, temp_root):
	sales_dir = out / "sales"
	if sales_dir.exists():
		raise RuntimeError(f"fixture destination is not fresh: {sales_dir}")
	env = dict(os.environ)
	for key in ("MAD_CLI_TEST_TRACE", "MAD_BIN"):
		env.pop(key, None)
	env["LLVM_PROFILE_FILE"] = "/dev/null"
	env["CFFIXED_USER_HOME"] = str(temp_root / "sales-home")
	env["MAD_LOCALE"] = "en"
	env["NO_COLOR"] = "1"
	env["MAD_SALES_FIXTURE_DIR"] = str(sales_dir)
	process = subprocess.run(
		["/bin/bash", str(SALES_SCRIPT), runner.mad],
		cwd=str(REPO_ROOT),
		env=env,
		stdin=subprocess.DEVNULL,
		stdout=subprocess.PIPE,
		stderr=subprocess.PIPE,
		timeout=900,
	)
	if process.returncode != 0 or b"FAIL " in process.stdout:
		raise RuntimeError(
			"Sales fixture script failed: rc=%d\n%s\n%s"
			% (
				process.returncode,
				process.stdout.decode("utf-8", "replace")[-3000:],
				process.stderr.decode("utf-8", "replace")[-2000:],
			)
		)
	connection = sqlite3.connect(sales_dir / "sales.sqlite3")
	source_rows = connection.execute(
		"SELECT id, label, CAST(ROUND(amount * 100) AS INTEGER) FROM sales ORDER BY id ASC"
	).fetchall()
	connection.close()
	expected_rows = [[row[0], row[1], cents_text(row[2])] for row in source_rows]
	if expected_rows != [
		[1, "Café", "40.00"],
		[2, None, "60.00"],
		[3, "日本", "1234.50"],
		[4, "Zürich", "0.00"],
	]:
		raise RuntimeError(f"Sales fixture source differs: {expected_rows}")
	total = sum(Decimal(row[2]) for row in expected_rows)
	if total != Decimal("1334.50"):
		raise RuntimeError(f"Sales total differs: {total}")
	logical_order = ["id", "label", "amount"]
	validation = temp_root / "validate-sales"
	validation.mkdir(parents=True)
	shutil.copy2(sales_dir / "Sales.mad", validation / "Sales.mad")
	shutil.copy2(sales_dir / "sales.sqlite3", validation / "sales.sqlite3")
	refresh = runner.json(["refresh", "Sales.mad", "--json"], validation)
	if not refresh.get("published") or refresh.get("available", {}).get("rowCount") != 4:
		raise RuntimeError(f"Sales refresh failed validation: {refresh}")
	result = runner.json(["result", "Sales.mad", "--json"], validation)
	columns, rows = canonical_rows_from_result(result, logical_order)
	if rows != expected_rows:
		raise RuntimeError(f"Sales result differs: {rows} != {expected_rows}")
	expected = expected_block(
		logical_order,
		{"id": "Integer", "label": "String", "amount": "Number"},
		expected_rows,
		{
			"columns": columns,
			"rows": expected_rows,
			"total": str(total),
			"samples": [{"index": index, "row": expected_rows[index]} for index in (0, 1, 2, 3)],
			"sum_rules": [{"field": "amount", "expected": str(total)}],
			"null_counts": {"label": 1},
			"html_contains": ["Café", "日本", "Zürich", "40.00", "60.00", "1234.50", "0.00"],
		},
	)
	expected["pdf"] = bench_pdf.build_pdf_spec(
		"sales", expected, fixture_pdf_page_count(runner, validation, "Sales.mad"))
	return {
		"category": "small",
		"default_runs": 5,
		"template": "sales/Sales.mad",
		"doc_name": "Sales.mad",
		"sources": [
			{
				"name": "sales",
				"sqlite": "sales/sales.sqlite3",
				"bindings": "sales/sales-bindings.json",
				"madql": "sales/sales.madql",
			}
		],
		"expected": expected,
	}


def generate_grouped(runner, out, temp_root):
	grouped_dir = out / "grouped"
	grouped_dir.mkdir(parents=True)
	database = grouped_dir / "grouped.sqlite3"
	rows_to_insert = []
	expected_rows = []
	for identifier in range(1, GROUPED_ROWS + 1):
		region = REGIONS[(identifier - 1) % len(REGIONS)]
		cents = (((identifier * 7919 + 104729) % 20000) + 1) * 25
		amount = cents_text(cents)
		rows_to_insert.append((identifier, region, amount))
		expected_rows.append([identifier, region, amount])
	create_sqlite(
		database,
		"CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));",
		[("INSERT INTO sales(id, region, amount) VALUES (?, ?, ?)", rows_to_insert)],
	)
	connection = sqlite3.connect(database)
	source_rows = connection.execute(
		"SELECT id, region, CAST(ROUND(amount * 100) AS INTEGER) "
		"FROM sales ORDER BY region ASC"
	).fetchall()
	connection.close()
	expected_rows = [[row[0], row[1], cents_text(row[2])] for row in source_rows]
	group_cents = {}
	for _, region, amount in expected_rows:
		group_cents[region] = group_cents.get(region, 0) + int(Decimal(amount) * 100)
	group_totals = {region: cents_text(group_cents[region]) for region in sorted(group_cents)}
	group_counts = {}
	for _, region, _ in expected_rows:
		group_counts[region] = group_counts.get(region, 0) + 1
	total = sum(Decimal(row[2]) for row in expected_rows)
	(grouped_dir / "grouped-bindings.json").write_text(
		json.dumps({"sales": {"driver": "sqlite3", "file": "grouped.sqlite3"}}),
		encoding="utf-8",
	)
	(grouped_dir / "grouped.madql").write_text(
		"MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
		"  SELECT s.id, s.region, s.amount FROM sales AS s "
		"ORDER BY s.region ASC;\nROOT sales;\n",
		encoding="utf-8",
	)
	runner.json(
		["sources", "capture", "--bindings", "grouped-bindings.json", "--source", "sales",
		 "--out", "grouped.schema.json", "--json"],
		grouped_dir,
	)
	runner.json(
		["madql", "save", "grouped.madql", "--bindings", "grouped-bindings.json",
		 "--snapshot", "grouped.schema.json", "--out", "Grouped-base.mad", "--json"],
		grouped_dir,
	)
	runner.json(
		["layout", "init", "Grouped-base.mad", "--style", "table",
		 "--out", "Grouped.layout.json", "--json"],
		grouped_dir,
	)
	layout_path = grouped_dir / "Grouped.layout.json"
	layout = json.loads(layout_path.read_text(encoding="utf-8"))
	header_id = max(section["id"] for section in layout["sections"]) + 1
	footer_id = header_id + 1
	layout["groups"] = [{
		"index": 1,
		"field": "s.region",
		"sections": [header_id, footer_id],
		"sort": 0,
		"weight": 1,
	}]
	layout["sections"].extend([
		{
			"group": 1, "groupField": "s.region", "height": 44, "id": header_id,
			"pageBreak": False, "type": "group-header", "visible": True,
		},
		{
			"group": 1, "groupField": "s.region", "height": 44, "id": footer_id,
			"pageBreak": False, "type": "group-footer", "visible": True,
		},
	])
	next_element = max(element["id"] for element in layout["elements"]) + 1
	report_footer = next(section["id"] for section in layout["sections"] if section["type"] == "report-footer")

	def element(kind, section, frame, **extra):
		nonlocal next_element
		item = {"id": next_element, "kind": kind, "section": section, "frame": frame}
		item.update(extra)
		next_element += 1
		return item

	layout["elements"].extend([
		element("static-label", header_id, {"x": 8, "y": 2, "width": 90, "height": 20},
				style={"bold": True, "size": 11}, text="Region:"),
		element("data-field", header_id, {"x": 110, "y": 2, "width": 200, "height": 20},
				field="s.region", style={"bold": True, "size": 12}, text="[s.region]"),
		element("static-label", footer_id, {"x": 8, "y": 2, "width": 100, "height": 20},
				style={"size": 10}, text="Group total:"),
		element("aggregate", footer_id, {"x": 120, "y": 2, "width": 160, "height": 20},
				aggregate={"function": "sum", "field": "s.amount", "scope": "group", "group": 1},
				style={"size": 10}),
		element("static-label", report_footer, {"x": 8, "y": 2, "width": 100, "height": 20},
				style={"bold": True, "size": 10}, text="Report total:"),
		element("aggregate", report_footer, {"x": 120, "y": 2, "width": 160, "height": 20},
				aggregate={"function": "sum", "field": "s.amount", "scope": "report"},
				style={"bold": True, "size": 10}),
	])
	layout_path.write_text(json.dumps(layout, sort_keys=True), encoding="utf-8")
	check = runner.json(
		["layout", "check", "Grouped.layout.json", "--against", "Grouped-base.mad", "--json"],
		grouped_dir,
	)
	if not check.get("valid"):
		raise RuntimeError(f"grouped layout is not valid: {check}")
	runner.json(
		["layout", "apply", "Grouped.layout.json", "--against", "Grouped-base.mad",
		 "--out", "Grouped.mad", "--json"],
		grouped_dir,
	)
	(grouped_dir / "Grouped-base.mad").unlink()
	logical_order = ["id", "region", "amount"]
	logical_types = {"id": "Integer", "region": "String", "amount": "Number"}
	validation = temp_root / "validate-grouped"
	validation.mkdir(parents=True)
	shutil.copy2(grouped_dir / "Grouped.mad", validation / "Grouped.mad")
	refresh = runner.json(["refresh", "Grouped.mad", "--json"], validation)
	if not refresh.get("published") or refresh.get("available", {}).get("rowCount") != GROUPED_ROWS:
		raise RuntimeError(f"grouped refresh failed validation: {refresh}")
	result = runner.json(["result", "Grouped.mad", "--json"], validation)
	columns, actual_rows = canonical_rows_from_result(result, logical_order)
	if actual_rows != expected_rows:
		raise RuntimeError("grouped result rows differ from the SQLite source")
	if columns and {logical_name(c) for c in columns} != set(logical_order):
		raise RuntimeError(f"grouped columns differ: {columns}")
	html_contains = sorted(group_totals.values()) + [str(total)]
	for region in group_totals:
		html_contains.append(region)
	html_contains = sorted(set(html_contains))
	expected = expected_block(
		logical_order,
		logical_types,
		expected_rows,
		{
			"columns": columns,
			"total": str(total),
			"group_totals": group_totals,
			"group_counts": group_counts,
			"samples": [
				{"index": index, "row": expected_rows[index]}
				for index in (0, 1, len(expected_rows) // 2, len(expected_rows) - 1)
			],
			"sum_rules": [{"field": "amount", "expected": str(total)}],
			"null_counts": {"region": 0, "amount": 0},
			"html_contains": html_contains,
		},
	)
	expected["pdf"] = bench_pdf.build_pdf_spec(
		"grouped", expected, fixture_pdf_page_count(runner, validation, "Grouped.mad"))
	return {
		"category": "large",
		"default_runs": 4,
		"template": "grouped/Grouped.mad",
		"doc_name": "Grouped.mad",
		"sources": [
			{
				"name": "sales",
				"sqlite": "grouped/grouped.sqlite3",
				"bindings": "grouped/grouped-bindings.json",
				"madql": "grouped/grouped.madql",
			}
		],
		"expected": expected,
	}


def detail_row(identifier):
	mixed = (identifier * 2654435761 + 1013904223) & 0xFFFFFFFF
	product = PRODUCT_WORDS[mixed % len(PRODUCT_WORDS)]
	descriptor = DESCRIPTOR_WORDS[(mixed >> 8) % len(DESCRIPTOR_WORDS)]
	city = CITY_WORDS[(mixed >> 16) % len(CITY_WORDS)]
	quantity = (identifier % 9) + 1
	description = (
		"Order %05d: %d x %s %s, %s"
		% (identifier, quantity, descriptor, product, city)
	)
	cents = (4 + (mixed % 40000)) * 25
	return (identifier, description, cents_text(cents))


def generate_detail(runner, out, temp_root):
	detail_dir = out / "detail"
	detail_dir.mkdir(parents=True)
	database = detail_dir / "detail.sqlite3"
	rows_to_insert = [detail_row(identifier) for identifier in range(1, DETAIL_ROWS + 1)]
	create_sqlite(
		database,
		"CREATE TABLE orders("
		"id INTEGER PRIMARY KEY, description TEXT, amount NUMERIC(12,2));",
		[(
			"INSERT INTO orders(id, description, amount) VALUES (?, ?, ?)",
			rows_to_insert,
		)],
	)
	connection = sqlite3.connect(database)
	source_rows = connection.execute(
		"SELECT id, description, CAST(ROUND(amount * 100) AS INTEGER) "
		"FROM orders ORDER BY id ASC"
	).fetchall()
	connection.close()
	expected_rows = [
		[row[0], row[1], cents_text(row[2])]
		for row in source_rows
	]
	total = sum(Decimal(row[2]) for row in expected_rows)
	(detail_dir / "detail-bindings.json").write_text(
		json.dumps({"detail": {"driver": "sqlite3", "file": "detail.sqlite3"}}),
		encoding="utf-8",
	)
	(detail_dir / "detail.madql").write_text(
		"MADQL 1;\nSOURCE detail;\nQUERY detail ON detail AS\n"
		"  SELECT s.id, s.description, s.amount FROM orders AS s "
		"ORDER BY s.id ASC;\nROOT detail;\n",
		encoding="utf-8",
	)
	runner.json(
		["sources", "capture", "--bindings", "detail-bindings.json", "--source", "detail",
		 "--out", "detail.schema.json", "--json"],
		detail_dir,
	)
	runner.json(
		["madql", "save", "detail.madql", "--bindings", "detail-bindings.json",
		 "--snapshot", "detail.schema.json", "--out", "Detail-base.mad", "--json"],
		detail_dir,
	)
	runner.json(
		["layout", "init", "Detail-base.mad", "--style", "table",
		 "--out", "Detail.layout.json", "--json"],
		detail_dir,
	)
	check = runner.json(
		["layout", "check", "Detail.layout.json", "--against", "Detail-base.mad", "--json"],
		detail_dir,
	)
	if not check.get("valid"):
		raise RuntimeError(f"detail layout is not valid: {check}")
	runner.json(
		["layout", "apply", "Detail.layout.json", "--against", "Detail-base.mad",
		 "--out", "Detail.mad", "--json"],
		detail_dir,
	)
	(detail_dir / "Detail-base.mad").unlink()
	logical_order = ["id", "description", "amount"]
	logical_types = {
		"id": "Integer", "description": "String", "amount": "Number",
	}
	validation = temp_root / "validate-detail"
	validation.mkdir(parents=True)
	shutil.copy2(detail_dir / "Detail.mad", validation / "Detail.mad")
	shutil.copy2(detail_dir / "detail.sqlite3", validation / "detail.sqlite3")
	refresh = runner.json(["refresh", "Detail.mad", "--json"], validation)
	if not refresh.get("published") or refresh.get("available", {}).get("rowCount") != DETAIL_ROWS:
		raise RuntimeError(f"detail refresh failed validation: {refresh}")
	result = runner.json(["result", "Detail.mad", "--json"], validation)
	columns, actual_rows = canonical_rows_from_result(result, logical_order)
	if actual_rows != expected_rows:
		raise RuntimeError("detail result rows differ from the SQLite source")
	samples = []
	for index in sorted({0, 1, 2, DETAIL_ROWS // 2, DETAIL_ROWS - 2, DETAIL_ROWS - 1}):
		samples.append({"index": index, "row": expected_rows[index]})
	html_contains = [
		expected_rows[0][1],
		expected_rows[-1][1],
	]
	expected = expected_block(
		logical_order,
		logical_types,
		expected_rows,
		{
			"columns": columns,
			"total": str(total),
			"samples": samples,
			"sum_rules": [{"field": "amount", "expected": str(total)}],
			"null_counts": {"id": 0, "description": 0, "amount": 0},
			"html_contains": html_contains,
			"unique_descriptions": len({row[1] for row in expected_rows}),
		},
	)
	expected["pdf"] = bench_pdf.build_pdf_spec(
		"detail", expected, fixture_pdf_page_count(runner, validation, "Detail.mad"))
	return {
		"category": "large",
		"default_runs": 3,
		"template": "detail/Detail.mad",
		"doc_name": "Detail.mad",
		"sources": [
			{
				"name": "detail",
				"sqlite": "detail/detail.sqlite3",
				"bindings": "detail/detail-bindings.json",
				"madql": "detail/detail.madql",
			}
		],
		"expected": expected,
	}


def generate_composition(runner, out, temp_root):
	composition_dir = out / "composition"
	composition_dir.mkdir(parents=True)
	invoice_rows = []
	account_rows = []
	payment_rows = []
	payment_id = 0
	invoice_cents = {}
	account_names = {}
	for identifier in range(1, ACCOUNT_COUNT + 1):
		company = CUSTOMER_WORDS[(identifier - 1) % len(CUSTOMER_WORDS)]
		name = "Account %03d — %s" % (identifier, company)
		account_rows.append((identifier, name))
		account_names[identifier] = name
	for identifier in range(1, INVOICE_COUNT + 1):
		customer_id = ((identifier - 1) % ACCOUNT_COUNT) + 1
		region = REGIONS[(identifier - 1) % len(REGIONS)]
		cents = (4 + (identifier * 104729 + 7919) % 20000) * 25
		invoice_rows.append((identifier, customer_id, region, cents_text(cents)))
		invoice_cents[identifier] = cents
		if identifier % 3 == 1:
			count = 2
		elif identifier % 3 == 2:
			count = 1
		else:
			count = 0
		for offset in range(count):
			payment_id += 1
			payment_cents = (1 + (payment_id * 65537 + identifier * 97) % 4000) * 25
			payment_rows.append((payment_id, identifier, cents_text(payment_cents)))
	create_sqlite(
		composition_dir / "invoices.sqlite3",
		"CREATE TABLE invoices(id INTEGER PRIMARY KEY, customer_id INTEGER, "
		"region TEXT, total NUMERIC(12,2));",
		[("INSERT INTO invoices(id, customer_id, region, total) VALUES (?, ?, ?, ?)", invoice_rows)],
	)
	create_sqlite(
		composition_dir / "payments.sqlite3",
		"CREATE TABLE payments(id INTEGER PRIMARY KEY, invoice_id INTEGER, amount NUMERIC(12,2));",
		[("INSERT INTO payments(id, invoice_id, amount) VALUES (?, ?, ?)", payment_rows)],
	)
	create_sqlite(
		composition_dir / "accounts.sqlite3",
		"CREATE TABLE accounts(id INTEGER PRIMARY KEY, name TEXT);",
		[("INSERT INTO accounts(id, name) VALUES (?, ?)", account_rows)],
	)
	source_specs = {
		"invoices": (
			"invoices.sqlite3",
			"MADQL 1;\nSOURCE invoices;\nQUERY invoices ON invoices AS\n"
			"  SELECT i.id, i.customer_id, i.region, i.total FROM invoices AS i "
			"ORDER BY i.id ASC;\nROOT invoices;\n",
		),
		"payments": (
			"payments.sqlite3",
			"MADQL 1;\nSOURCE payments;\nQUERY payments ON payments AS\n"
			"  SELECT p.id, p.invoice_id, p.amount FROM payments AS p "
			"ORDER BY p.id ASC;\nROOT payments;\n",
		),
		"accounts": (
			"accounts.sqlite3",
			"MADQL 1;\nSOURCE accounts;\nQUERY accounts ON accounts AS\n"
			"  SELECT a.id, a.name FROM accounts AS a ORDER BY a.id ASC;\nROOT accounts;\n",
		),
	}
	for name, (database_name, program) in source_specs.items():
		(composition_dir / f"{name}-bindings.json").write_text(
			json.dumps({name: {"driver": "sqlite3", "file": database_name}}),
			encoding="utf-8",
		)
		(composition_dir / f"{name}.madql").write_text(program, encoding="utf-8")
		runner.json(
			["sources", "capture", "--bindings", f"{name}-bindings.json", "--source", name,
			 "--out", f"{name}.schema.json", "--json"],
			composition_dir,
		)
		runner.json(
			["madql", "save", f"{name}.madql", "--bindings", f"{name}-bindings.json",
			 "--snapshot", f"{name}.schema.json", "--out", f"{name}.mad", "--json"],
			composition_dir,
		)
	runner.json(
		["compose", "init", "--input", "invoices=invoices.mad",
		 "--input", "payments=payments.mad", "--input", "accounts=accounts.mad",
		 "--out", "compose-init.json", "--json"],
		composition_dir,
	)
	manifest = json.loads((composition_dir / "compose-init.json").read_text(encoding="utf-8"))
	manifest["nodes"] = [
		{
			"name": "billing",
			"left": "invoices",
			"right": "payments",
			"kind": "left",
			"on": [{"leftKey": "id", "rightKey": "invoice_id"}],
			"outputs": [
				{"input": "invoices", "key": "id", "as": "invoice_id"},
				{"input": "invoices", "key": "customer_id", "as": "customer_id"},
				{"input": "invoices", "key": "region", "as": "region"},
				{"input": "invoices", "key": "total", "as": "total"},
				{"input": "payments", "key": "id", "as": "payment_id"},
				{"input": "payments", "key": "amount", "as": "payment_amount"},
			],
		},
		{
			"name": "root",
			"left": "billing",
			"right": "accounts",
			"kind": "left",
			"on": [{"leftKey": "customer_id", "rightKey": "id"}],
			"outputs": [
				{"input": "billing", "key": "invoice_id", "as": "invoice_id"},
				{"input": "billing", "key": "customer_id", "as": "customer_id"},
				{"input": "billing", "key": "region", "as": "region"},
				{"input": "billing", "key": "total", "as": "total"},
				{"input": "billing", "key": "payment_id", "as": "payment_id"},
				{"input": "billing", "key": "payment_amount", "as": "payment_amount"},
				{"input": "accounts", "key": "name", "as": "account_name"},
			],
		},
	]
	manifest["root"] = "root"
	(composition_dir / "compose.json").write_text(
		json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
	)
	(composition_dir / "compose-init.json").unlink()
	check = runner.json(["compose", "check", "compose.json", "--json"], composition_dir)
	if not check.get("valid"):
		raise RuntimeError(f"composition manifest invalid: {check}")
	runner.json(
		["compose", "build", "compose.json", "--out", "Combined.mad", "--json"],
		composition_dir,
	)
	# Independent expectations from the SQLite sources.
	connection = sqlite3.connect(composition_dir / "accounts.sqlite3")
	db_accounts = connection.execute("SELECT id, name FROM accounts ORDER BY id ASC").fetchall()
	connection.close()
	connection = sqlite3.connect(composition_dir / "payments.sqlite3")
	db_payments = connection.execute(
		"SELECT id, invoice_id, CAST(ROUND(amount * 100) AS INTEGER) "
		"FROM payments ORDER BY id ASC"
	).fetchall()
	connection.close()
	connection = sqlite3.connect(composition_dir / "invoices.sqlite3")
	db_invoices = connection.execute(
		"SELECT id, customer_id, region, CAST(ROUND(total * 100) AS INTEGER) "
		"FROM invoices ORDER BY id ASC"
	).fetchall()
	connection.close()
	accounts_expected = [[row[0], row[1]] for row in db_accounts]
	payments_expected = [[row[0], row[1], cents_text(row[2])] for row in db_payments]
	invoices_expected = [[row[0], row[1], row[2], cents_text(row[3])] for row in db_invoices]
	payments_by_invoice = {}
	for payment in payments_expected:
		payments_by_invoice.setdefault(payment[1], []).append(payment)
	account_by_id = {row[0]: row[1] for row in accounts_expected}
	billing_expected = []
	for invoice_id, customer_id, region, total in invoices_expected:
		invoice_payments = payments_by_invoice.get(invoice_id, [])
		if not invoice_payments:
			billing_expected.append([invoice_id, customer_id, region, total, None, None])
		else:
			for payment in invoice_payments:
				billing_expected.append(
					[invoice_id, customer_id, region, total, payment[0], payment[2]]
				)
	root_expected = [
		[row[0], row[1], row[2], row[3], row[4], row[5], account_by_id[row[1]]]
		for row in billing_expected
	]
	expected_root_rows = 4 * INVOICE_COUNT // 3
	if len(billing_expected) != expected_root_rows or len(root_expected) != expected_root_rows:
		raise RuntimeError(
			"composition row count differs: %d != %d"
			% (len(root_expected), expected_root_rows)
		)
	null_payment_rows = sum(1 for row in root_expected if row[4] is None and row[5] is None)
	if null_payment_rows != INVOICE_COUNT // 3:
		raise RuntimeError(f"composition NULL payment rows differ: {null_payment_rows}")
	invoice_total_sum = sum(Decimal(row[3]) for row in invoices_expected)
	billing_total_sum = sum(Decimal(row[3]) for row in billing_expected)
	root_total_sum = sum(Decimal(row[3]) for row in root_expected)
	payment_sum = sum(Decimal(row[2]) for row in payments_expected)
	root_payment_sum = sum(
		Decimal(row[5]) for row in root_expected if row[5] is not None
	)
	if billing_total_sum != root_total_sum or payment_sum != root_payment_sum:
		raise RuntimeError("composition sums disagree between nodes")
	logical_specs = {
		"accounts": {
			"logical_columns": ["id", "name"],
			"logical_types": {"id": "Integer", "name": "String"},
			"rows": accounts_expected,
			"sum_rules": [],
			"null_counts": {"id": 0, "name": 0},
			"samples": [0, 1, len(accounts_expected) - 1],
		},
		"payments": {
			"logical_columns": ["id", "invoice_id", "amount"],
			"logical_types": {"id": "Integer", "invoice_id": "Integer", "amount": "Number"},
			"rows": payments_expected,
			"sum_rules": [{"field": "amount", "expected": str(payment_sum)}],
			"null_counts": {"amount": 0},
			"samples": [0, 1, len(payments_expected) - 1],
		},
		"invoices": {
			"logical_columns": ["id", "customer_id", "region", "total"],
			"logical_types": {
				"id": "Integer", "customer_id": "Integer", "region": "String", "total": "Number",
			},
			"rows": invoices_expected,
			"sum_rules": [{"field": "total", "expected": str(invoice_total_sum)}],
			"null_counts": {"total": 0},
			"samples": [0, 1, len(invoices_expected) - 1],
		},
		"billing": {
			"logical_columns": [
				"invoice_id", "customer_id", "region", "total", "payment_id", "payment_amount",
			],
			"logical_types": {
				"invoice_id": "Integer", "customer_id": "Integer", "region": "String",
				"total": "Number", "payment_id": "Integer", "payment_amount": "Number",
			},
			"rows": billing_expected,
			"sum_rules": [
				{"field": "total", "expected": str(billing_total_sum)},
				{"field": "payment_amount", "expected": str(payment_sum)},
			],
			"null_counts": {"payment_id": null_payment_rows, "payment_amount": null_payment_rows},
			"samples": [0, 1, len(billing_expected) // 2, len(billing_expected) - 1],
		},
		"root": {
			"logical_columns": [
				"invoice_id", "customer_id", "region", "total", "payment_id",
				"payment_amount", "account_name",
			],
			"logical_types": {
				"invoice_id": "Integer", "customer_id": "Integer", "region": "String",
				"total": "Number", "payment_id": "Integer", "payment_amount": "Number",
				"account_name": "String",
			},
			"rows": root_expected,
			"sum_rules": [
				{"field": "total", "expected": str(root_total_sum)},
				{"field": "payment_amount", "expected": str(payment_sum)},
			],
			"null_counts": {
				"payment_id": null_payment_rows, "payment_amount": null_payment_rows,
				"account_name": 0,
			},
			"samples": [0, 1, len(root_expected) // 2, len(root_expected) - 1],
		},
	}
	validation = temp_root / "validate-composition"
	validation.mkdir(parents=True)
	shutil.copy2(composition_dir / "Combined.mad", validation / "Combined.mad")
	refresh = runner.json(["refresh", "Combined.mad", "--json"], validation)
	if not refresh.get("published") or refresh.get("available", {}).get("rowCount") != expected_root_rows:
		raise RuntimeError(f"composition refresh failed validation: {refresh}")
	inspected = runner.json(["inspect", "Combined.mad", "--json"], validation)
	query_ids = {}
	for query in inspected.get("document", {}).get("queries", []):
		query_ids[query.get("name")] = query.get("id")
	for name in ("invoices", "payments", "accounts", "billing", "root"):
		if query_ids.get(name) is None:
			raise RuntimeError(f"composition query missing from inspect: {name}: {inspected}")
	nodes = {}
	for name, spec in logical_specs.items():
		result = runner.json(
			["result", "Combined.mad", "--query", str(query_ids[name]), "--json"], validation
		)
		columns, actual_rows = canonical_rows_from_result(result, spec["logical_columns"])
		ordered_expected = sorted_canonical_rows(spec["rows"])
		if sorted_canonical_rows(actual_rows) != ordered_expected:
			raise RuntimeError(f"composition node {name} rows differ from the SQLite source")
		assertion_extra = {
			"columns": columns,
			"query_id": query_ids[name],
			"sort_mode": "sorted",
			"samples": [
				{"index": index, "row": ordered_expected[index]}
				for index in spec["samples"]
			],
			"sum_rules": spec["sum_rules"],
			"null_counts": spec["null_counts"],
		}
		node_expected = expected_block(
			spec["logical_columns"], spec["logical_types"], ordered_expected, assertion_extra
		)
		nodes[name] = node_expected
	root_expected_block = nodes["root"]
	root_expected_block["pdf"] = bench_pdf.build_pdf_spec(
		"composition", root_expected_block,
		fixture_pdf_page_count(runner, validation, "Combined.mad"))
	# Result column order of the root is the aliases in output order; verify the
	# root's row validation is recorded under the canonical logical order.
	expected = {
		"parameters": {
			"invoices": INVOICE_COUNT,
			"payments": len(payments_expected),
			"accounts": len(accounts_expected),
			"expected_root_row_count_formula": "4N/3",
			"expected_root_row_count": expected_root_rows,
			"expected_null_payment_rows": null_payment_rows,
		},
		"query_ids": query_ids,
		"root_query_name": "root",
		"root_query_id": query_ids["root"],
		"nodes": nodes,
		"root": root_expected_block,
		"sums": {
			"invoice_total_sum": str(invoice_total_sum),
			"billing_total_sum": str(billing_total_sum),
			"root_total_sum": str(root_total_sum),
			"payment_sum": str(payment_sum),
			"root_payment_sum": str(root_payment_sum),
		},
		"html_contains": [],
		"html_note": "The composed root imports no rendered layout elements; HTML/PDF are validated as format and determinism only.",
	}
	return {
		"category": "large",
		"default_runs": 4,
		"template": "composition/Combined.mad",
		"doc_name": "Combined.mad",
		"sources": [
			{
				"name": "invoices",
				"sqlite": "composition/invoices.sqlite3",
				"bindings": "composition/invoices-bindings.json",
				"madql": "composition/invoices.madql",
			},
			{
				"name": "payments",
				"sqlite": "composition/payments.sqlite3",
				"bindings": "composition/payments-bindings.json",
				"madql": "composition/payments.madql",
			},
			{
				"name": "accounts",
				"sqlite": "composition/accounts.sqlite3",
				"bindings": "composition/accounts-bindings.json",
				"madql": "composition/accounts.madql",
			},
		],
		"expected": expected,
	}


def png_chunk(kind, data):
	return (
		struct.pack(">I", len(data))
		+ kind
		+ data
		+ struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
	)


def make_png(width, height, seed):
	rng = random.Random(seed)
	pixels = rng.randbytes(width * height * 3)
	stride = width * 3
	raw = bytearray()
	for row in range(height):
		raw.append(0)
		raw.extend(pixels[row * stride:(row + 1) * stride])
	compressed = zlib.compress(bytes(raw), 6)
	ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
	png = (
		b"\x89PNG\r\n\x1a\n"
		+ png_chunk(b"IHDR", ihdr)
		+ png_chunk(b"IDAT", compressed)
		+ png_chunk(b"IEND", b"")
	)
	if png[:8] != b"\x89PNG\r\n\x1a\n":
		raise RuntimeError("PNG signature is invalid")
	# Verify the chunks and the decompressed scanlines.
	offset = 8
	while offset < len(png):
		length = struct.unpack(">I", png[offset:offset + 4])[0]
		kind = png[offset + 4:offset + 8]
		data = png[offset + 8:offset + 8 + length]
		crc = struct.unpack(">I", png[offset + 8 + length:offset + 12 + length])[0]
		if crc != (zlib.crc32(kind + data) & 0xFFFFFFFF):
			raise RuntimeError("PNG chunk CRC is invalid")
		if kind == b"IDAT" and zlib.decompress(data) != bytes(raw):
			raise RuntimeError("PNG IDAT does not round-trip")
		offset += 12 + length
	return png


def mad_container_stats(path, temp_dir):
	raw = path.read_bytes()
	if not raw.startswith(b"MADFILE"):
		raise RuntimeError(f"{path} is not a MAD container")
	payload = raw[16:]
	tar_bytes = bz2.decompress(payload)
	members = {}
	with tarfile.open(fileobj=io.BytesIO(tar_bytes)) as archive:
		for member in archive.getmembers():
			if member.isfile():
				handle = archive.extractfile(member)
				members[member.name] = handle.read() if handle else b""
	store_bytes = members.get("StoreContent/store.sqlite")
	if store_bytes is None:
		raise RuntimeError("container has no StoreContent/store.sqlite")
	store_path = temp_dir / "store.sqlite"
	store_path.write_bytes(store_bytes)
	connection = sqlite3.connect(store_path)
	image_rows = connection.execute(
		"SELECT image FROM RptqDocumentElement WHERE image IS NOT NULL ORDER BY identifier ASC"
	).fetchall()
	element_count = connection.execute(
		"SELECT COUNT(*) FROM RptqDocumentElement"
	).fetchone()[0]
	connection.close()
	image_blobs = [row[0] for row in image_rows]
	return {
		"compressed_mad_bytes": len(raw),
		"compressed_payload_bz2_bytes": len(payload),
		"expanded_tar_bytes": len(tar_bytes),
		"store_sqlite_bytes": len(store_bytes),
		"total_uncompressed_member_bytes": sum(len(value) for value in members.values()),
		"store_members": sorted(members.keys()),
		"store_element_count": element_count,
		"store_image_count": len(image_blobs),
		"store_image_total_bytes": sum(len(blob) for blob in image_blobs),
		"store_image_set_sha256": sha256_bytes(
			"".join(sorted(sha256_bytes(blob) for blob in image_blobs)).encode("ascii")
		),
	}


def generate_archive(runner, out, temp_root):
	archive_dir = out / "archive"
	archive_dir.mkdir(parents=True)
	database = archive_dir / "archive.sqlite3"
	rows_to_insert = []
	for identifier in range(1, 121):
		mixed = (identifier * 40503 + 7919) & 0xFFFFFFFF
		name = "%s %s %04d" % (
			DESCRIPTOR_WORDS[mixed % len(DESCRIPTOR_WORDS)],
			PRODUCT_WORDS[(mixed >> 8) % len(PRODUCT_WORDS)],
			identifier,
		)
		cents = (4 + (mixed % 20000)) * 25
		rows_to_insert.append((identifier, name, cents_text(cents)))
	create_sqlite(
		database,
		"CREATE TABLE assets(id INTEGER PRIMARY KEY, name TEXT, amount NUMERIC(12,2));",
		[("INSERT INTO assets(id, name, amount) VALUES (?, ?, ?)", rows_to_insert)],
	)
	connection = sqlite3.connect(database)
	source_rows = connection.execute(
		"SELECT id, name, CAST(ROUND(amount * 100) AS INTEGER) "
		"FROM assets ORDER BY id ASC"
	).fetchall()
	connection.close()
	expected_rows = [[row[0], row[1], cents_text(row[2])] for row in source_rows]
	total = sum(Decimal(row[2]) for row in expected_rows)
	(archive_dir / "archive-bindings.json").write_text(
		json.dumps({"archive": {"driver": "sqlite3", "file": "archive.sqlite3"}}),
		encoding="utf-8",
	)
	(archive_dir / "archive.madql").write_text(
		"MADQL 1;\nSOURCE archive;\nQUERY archive ON archive AS\n"
		"  SELECT s.id, s.name, s.amount FROM assets AS s ORDER BY s.id ASC;\nROOT archive;\n",
		encoding="utf-8",
	)
	runner.json(
		["sources", "capture", "--bindings", "archive-bindings.json", "--source", "archive",
		 "--out", "archive.schema.json", "--json"],
		archive_dir,
	)
	runner.json(
		["madql", "save", "archive.madql", "--bindings", "archive-bindings.json",
		 "--snapshot", "archive.schema.json", "--out", "Archive-base.mad", "--json"],
		archive_dir,
	)
	runner.json(
		["layout", "init", "Archive-base.mad", "--style", "table",
		 "--out", "Archive.layout.json", "--json"],
		archive_dir,
	)
	layout_path = archive_dir / "Archive.layout.json"
	layout = json.loads(layout_path.read_text(encoding="utf-8"))
	base_element_count = len(layout["elements"])
	header = next(section for section in layout["sections"] if section["type"] == "report-header")
	header["height"] = 400
	next_element = max(element["id"] for element in layout["elements"]) + 1
	png_blobs = []
	for index in range(ARCHIVE_IMAGE_COUNT):
		png = make_png(
			ARCHIVE_IMAGE_WIDTH, ARCHIVE_IMAGE_HEIGHT, ARCHIVE_IMAGE_SEED + index
		)
		png_blobs.append(png)
		layout["elements"].append({
			"id": next_element,
			"kind": "image",
			"section": header["id"],
			"frame": {
				"x": 8 + (index % 8) * 70,
				"y": 2 + (index // 8) * 70,
				"width": 64,
				"height": 64,
			},
			"image": base64.b64encode(png).decode("ascii"),
		})
		next_element += 1
	layout_path.write_text(json.dumps(layout, sort_keys=True), encoding="utf-8")
	check = runner.json(
		["layout", "check", "Archive.layout.json", "--against", "Archive-base.mad", "--json"],
		archive_dir,
	)
	if not check.get("valid"):
		raise RuntimeError(f"archive layout is not valid: {check}")
	runner.json(
		["layout", "apply", "Archive.layout.json", "--against", "Archive-base.mad",
		 "--out", "Archive.mad", "--json"],
		archive_dir,
	)
	(archive_dir / "Archive-base.mad").unlink()
	container = mad_container_stats(archive_dir / "Archive.mad", temp_root)
	if container["store_image_count"] != ARCHIVE_IMAGE_COUNT:
		raise RuntimeError(f"archive image count differs: {container}")
	if container["store_image_total_bytes"] != sum(len(blob) for blob in png_blobs):
		raise RuntimeError(f"archive image bytes differ: {container}")
	expected_image_set = sha256_bytes(
		"".join(sorted(sha256_bytes(blob) for blob in png_blobs)).encode("ascii")
	)
	if container["store_image_set_sha256"] != expected_image_set:
		raise RuntimeError("archive stored images differ from the generated PNGs")
	if not 5_000_000 <= container["compressed_mad_bytes"] <= 15_000_000:
		raise RuntimeError(
			f"archive compressed size {container['compressed_mad_bytes']} is outside 5-15 MB"
		)
	logical_order = ["id", "name", "amount"]
	logical_types = {"id": "Integer", "name": "String", "amount": "Number"}
	validation = temp_root / "validate-archive"
	validation.mkdir(parents=True)
	shutil.copy2(archive_dir / "Archive.mad", validation / "Archive.mad")
	refresh = runner.json(["refresh", "Archive.mad", "--json"], validation)
	if not refresh.get("published") or refresh.get("available", {}).get("rowCount") != len(expected_rows):
		raise RuntimeError(f"archive refresh failed validation: {refresh}")
	result = runner.json(["result", "Archive.mad", "--json"], validation)
	columns, actual_rows = canonical_rows_from_result(result, logical_order)
	if actual_rows != expected_rows:
		raise RuntimeError("archive result rows differ from the SQLite source")
	inspected = runner.json(["inspect", "Archive.mad", "--json"], validation)
	document_info = inspected.get("document", {})
	if document_info.get("elements") != base_element_count + ARCHIVE_IMAGE_COUNT:
		raise RuntimeError(f"archive inspect element count differs: {inspected}")
	html_contains = [expected_rows[0][1], expected_rows[-1][1], expected_rows[0][2]]
	expected = expected_block(
		logical_order,
		logical_types,
		expected_rows,
		{
			"columns": columns,
			"total": str(total),
			"samples": [
				{"index": index, "row": expected_rows[index]}
				for index in (0, 1, len(expected_rows) // 2, len(expected_rows) - 1)
			],
			"sum_rules": [{"field": "amount", "expected": str(total)}],
			"null_counts": {"name": 0, "amount": 0},
			"html_contains": html_contains,
			"document": {
				"elements": base_element_count + ARCHIVE_IMAGE_COUNT,
				"sections": document_info.get("sections"),
				"type": document_info.get("type"),
			},
			"archive": {
				"method": "embedded-synthetic-png-images",
				"png_count": ARCHIVE_IMAGE_COUNT,
				"png_width": ARCHIVE_IMAGE_WIDTH,
				"png_height": ARCHIVE_IMAGE_HEIGHT,
				"png_total_bytes": sum(len(blob) for blob in png_blobs),
				"base_element_count": base_element_count,
				**container,
			},
		},
	)
	expected["pdf"] = bench_pdf.build_pdf_spec(
		"archive", expected, fixture_pdf_page_count(runner, validation, "Archive.mad"))
	return {
		"category": "large",
		"default_runs": 4,
		"template": "archive/Archive.mad",
		"doc_name": "Archive.mad",
		"sources": [
			{
				"name": "archive",
				"sqlite": "archive/archive.sqlite3",
				"bindings": "archive/archive-bindings.json",
				"madql": "archive/archive.madql",
			}
		],
		"expected": expected,
	}


def collect_files(root):
	files = {}
	for path in sorted(root.rglob("*")):
		if not path.is_file():
			continue
		relative = path.relative_to(root).as_posix()
		if relative == "fixture_manifest.json" or relative.endswith(".profraw"):
			continue
		files[relative] = {"bytes": path.stat().st_size, "sha256": sha256_file(path)}
	return files


def main():
	parser = argparse.ArgumentParser(description="Generate deterministic MAD CLI benchmark fixtures.")
	parser.add_argument("--mad", default="/tmp/mad-rel-head/mad", help="CLI binary used for fixture creation")
	parser.add_argument("--out", default="/tmp/mad-bench/fixtures", help="Fresh fixture directory")
	args = parser.parse_args()
	mad = Path(args.mad).resolve()
	if not os.access(mad, os.X_OK):
		raise SystemExit(f"CLI binary is not executable: {mad}")
	out = Path(args.out).resolve()
	if out.exists():
		if not out.is_dir() or any(out.iterdir()):
			raise SystemExit(f"fixture destination must be fresh or empty: {out}")
	else:
		out.mkdir(parents=True)
	parent = out.parent
	parent.mkdir(parents=True, exist_ok=True)
	temp_root = Path(tempfile.mkdtemp(prefix=".mad-bench-gen-", dir=parent))
	try:
		home = temp_root / "home"
		home.mkdir(parents=True)
		runner = MadRunner(mad, home)
		version = runner.json(["version", "--json"], out)
		workloads = {}
		workloads["sales"] = generate_sales(runner, out, temp_root)
		workloads["grouped"] = generate_grouped(runner, out, temp_root)
		workloads["detail"] = generate_detail(runner, out, temp_root)
		workloads["composition"] = generate_composition(runner, out, temp_root)
		workloads["archive"] = generate_archive(runner, out, temp_root)
		files = collect_files(out)
		manifest = {
			"manifest_version": 1,
			"generator": "scripts/bench/generate_fixtures.py",
			"mad": {
				"path": str(mad),
				"sha256": sha256_file(mad),
				"version": version,
			},
			"fixtures_root": str(out),
			"parameters": {
				"grouped_rows": GROUPED_ROWS,
				"regions": REGIONS,
				"detail_rows": DETAIL_ROWS,
				"invoice_count": INVOICE_COUNT,
				"account_count": ACCOUNT_COUNT,
				"archive_image_count": ARCHIVE_IMAGE_COUNT,
				"archive_image_width": ARCHIVE_IMAGE_WIDTH,
				"archive_image_height": ARCHIVE_IMAGE_HEIGHT,
				"archive_image_seed": ARCHIVE_IMAGE_SEED,
			},
			"files": files,
			"workloads": workloads,
		}
		manifest_path = out / "fixture_manifest.json"
		manifest_path.write_text(
			json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
		)
		print(
			json.dumps(
				{
					"manifest": str(manifest_path),
					"files": len(files),
					"workloads": {
						name: {
							"category": spec["category"],
							"template": spec["template"],
							"template_bytes": files[spec["template"]]["bytes"],
						}
						for name, spec in sorted(workloads.items())
					},
				},
				indent=2,
				sort_keys=True,
			)
		)
	finally:
		shutil.rmtree(temp_root, ignore_errors=True)


if __name__ == "__main__":
	main()
