#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Focused content validation of the existing benchmark fixtures.

This is not a timing run.  It refreshes each selected fixture once, exports
CSV, JSON, HTML and PDF, and runs the same validators run_bench.py uses,
including the PDFKit content oracle.  For Sales it also validates the B variant
(row 2 amount 60.00 -> 600.00, total 1334.50 -> 1874.50) and proves the A and B
PDFs are rejected against each other's expectations.

Usage:
	python3 -I scripts/bench/verify_fixture_outputs.py \
		--mad /tmp/mad-rel-corrected/mad \
		--fixtures /tmp/mad-bench/fixtures
"""

import argparse
import copy
import csv
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from decimal import Decimal
from pathlib import Path


BENCH_DIR = Path(__file__).resolve().parent


def _load_module(name, filename):
	spec = importlib.util.spec_from_file_location(name, BENCH_DIR / filename)
	module = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(module)
	return module


bench_pdf = _load_module("mad_bench_pdf_verify", "bench_pdf.py")
run_bench = _load_module("mad_run_bench_verify", "run_bench.py")


def make_env(home):
	env = dict(os.environ)
	for key in ("MAD_CLI_TEST_TRACE", "MAD_SALES_FIXTURE_DIR", "MAD_BIN", "MAD_CLI_MESSAGES"):
		env.pop(key, None)
	env["LLVM_PROFILE_FILE"] = "/dev/null"
	env["CFFIXED_USER_HOME"] = str(home)
	env["MAD_LOCALE"] = "en"
	env["NO_COLOR"] = "1"
	return env


def run_mad(mad, args, cwd, home):
	process = subprocess.run(
		[str(mad)] + [str(arg) for arg in args],
		cwd=str(cwd),
		env=make_env(home),
		stdin=subprocess.DEVNULL,
		stdout=subprocess.PIPE,
		stderr=subprocess.PIPE,
		timeout=600,
	)
	if process.returncode != 0:
		raise RuntimeError(
			f"{' '.join(str(a) for a in [mad] + args)} exited {process.returncode}: "
			f"{process.stderr.decode('utf-8', 'replace')[:800]}"
		)
	return process


def export_and_validate(mad, doc_name, workdir, home, expected, workload_name):
	results = {}
	for fmt in ("csv", "json", "html", "pdf"):
		artifact = workdir / f"artifact.{fmt}"
		process = run_mad(
			mad,
			["export", doc_name, "--cached", "--format", fmt, "--deterministic",
			 "--out", artifact.name, "--json"],
			workdir,
			home,
		)
		envelope = json.loads(process.stdout.decode("utf-8"))
		run_bench.validate_export_envelope(envelope, fmt, artifact)
		if fmt == "csv":
			results[fmt] = run_bench.validate_result_csv(artifact, expected)
		elif fmt == "json":
			results[fmt] = run_bench.validate_export_json(artifact, expected)
		elif fmt == "html":
			results[fmt] = run_bench.validate_export_html(artifact, expected)
		else:
			results[fmt] = run_bench.validate_export_pdf(artifact, expected, workload_name)
	return results


def sales_b_expected(base):
	expected = copy.deepcopy(base)
	rows = [list(row) for row in expected["rows"]]
	assert rows[1][0] == 2 and rows[1][2] == "60.00", rows
	rows[1][2] = "600.00"
	expected["rows"] = rows
	expected["samples"] = [{"index": index, "row": rows[index]} for index in range(len(rows))]
	expected["rows_sha256"] = bench_pdf.canonical_sha256(rows)
	expected["sum_rules"] = [{"field": "amount", "expected": "1874.50"}]
	expected["total"] = "1874.50"
	expected["html_contains"] = [
		marker for marker in expected.get("html_contains", []) if marker != "60.00"
	] + ["600.00"]
	expected.pop("pdf", None)
	expected["pdf"] = bench_pdf.build_pdf_spec("sales", expected, 1)
	return expected


def verify_sales(mad, fixtures_root, manifest, work_root):
	base_expected = copy.deepcopy(manifest["workloads"]["sales"]["expected"])
	base_expected.pop("pdf", None)
	expected_a = copy.deepcopy(base_expected)
	expected_a["pdf"] = bench_pdf.build_pdf_spec("sales", expected_a, 1)
	expected_b = sales_b_expected(base_expected)
	results = {}
	artifacts = {}
	for label, expected, amount in (
		("sales-a", expected_a, None),
		("sales-b", expected_b, "600.00"),
	):
		workdir = work_root / label
		shutil.copytree(fixtures_root / "sales", workdir)
		home = work_root / f"{label}-home"
		home.mkdir()
		if amount is not None:
			connection = sqlite3.connect(workdir / "sales.sqlite3")
			connection.execute("UPDATE sales SET amount = ? WHERE id = 2", (amount,))
			connection.commit()
			connection.close()
		run_mad(mad, ["refresh", "Sales.mad", "--json"], workdir, home)
		results[label] = export_and_validate(
			mad, "Sales.mad", workdir, home, expected, "sales"
		)
		artifacts[label] = workdir / "artifact.pdf"
	# CSV shape: compiled order and NULL / Unicode preservation.
	csv_path = work_root / "sales-a" / "artifact.csv"
	with open(csv_path, newline="", encoding="utf-8") as handle:
		reader = csv.reader(handle)
		header = next(reader)
		rows = list(reader)
	names = [run_bench.header_logical_name(cell) for cell in header]
	if names != ["amount", "id", "label"]:
		raise RuntimeError(f"sales CSV header order changed: {names}")
	if rows[1][2] != "" or rows[2][2] != "日本" or rows[0][2] != "Café":
		raise RuntimeError(f"sales CSV NULL/Unicode shape changed: {rows}")
	if sum(Decimal(row[0]) for row in rows) != Decimal("1334.50"):
		raise RuntimeError("sales A CSV total differs")
	with open(work_root / "sales-b" / "artifact.csv", newline="", encoding="utf-8") as handle:
		reader = csv.reader(handle)
		next(reader)
		b_rows = list(reader)
	if b_rows[1][0] != "600.00" or sum(Decimal(row[0]) for row in b_rows) != Decimal("1874.50"):
		raise RuntimeError(f"sales B CSV rows/total differ: {b_rows}")
	# Layout order in the PDF is proven by the required page header and row patterns.
	for label, expected in (("sales-a", expected_a), ("sales-b", expected_b)):
		header_line = expected["pdf"]["page_header_line"]
		if header_line != "id label amount":
			raise RuntimeError(f"unexpected sales layout header {header_line!r}")
	# A and B are structurally valid PDFs; each must fail the other's expectations.
	rejections = []
	for label, other_expected, other_name in (
		("sales-a", expected_b, "B"),
		("sales-b", expected_a, "A"),
	):
		extracted = bench_pdf.extract_pdf(artifacts[label])
		try:
			bench_pdf.validate_pdf_content(
				extracted, other_expected, other_expected["pdf"]
			)
		except bench_pdf.PdfContentError as error:
			rejections.append(f"{label} rejected as {other_name}: {error}")
		else:
			raise RuntimeError(f"{label} unexpectedly passed as {other_name}")
	results["wrong_report_rejections"] = rejections
	# HTML heading and Unicode shape.
	html = (work_root / "sales-a" / "artifact.html").read_text(encoding="utf-8")
	for marker in ("Sales", "id", "label", "amount", "Café", "日本", "Zürich"):
		if marker not in html:
			raise RuntimeError(f"sales HTML lacks {marker!r}")
	return results


def verify_workload(mad, fixtures_root, manifest, workload_name, work_root):
	workload = manifest["workloads"][workload_name]
	workdir = work_root / workload_name
	shutil.copytree(fixtures_root / workload_name, workdir)
	home = work_root / f"{workload_name}-home"
	home.mkdir()
	doc_name = workload["doc_name"]
	run_mad(mad, ["refresh", doc_name, "--json"], workdir, home)
	expected = run_bench.expected_for_operation(workload_name, workload, "export_pdf")
	return export_and_validate(mad, doc_name, workdir, home, expected, workload_name)


def main():
	parser = argparse.ArgumentParser(description="Focused content validation of benchmark fixtures.")
	parser.add_argument("--mad", default="Mac/build/mad-cli/mad", help="CLI binary to use")
	parser.add_argument("--fixtures", default="/tmp/mad-bench/fixtures", help="Fixture directory")
	parser.add_argument(
		"--workloads", default="sales,grouped,detail,archive,composition",
		help="Comma-separated workloads to verify (sales also runs its A/B variant)",
	)
	parser.add_argument("--keep-work", action="store_true", help="Keep the temporary work directory")
	args = parser.parse_args()
	mad = Path(args.mad).resolve()
	if not os.access(mad, os.X_OK):
		parser.error(f"CLI binary is not executable: {mad}")
	fixtures_root = Path(args.fixtures).resolve()
	manifest_path = fixtures_root / "fixture_manifest.json"
	manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
	if manifest.get("manifest_version") != 1:
		raise SystemExit("unsupported fixture manifest version")
	run_bench.verify_fixture_manifest(fixtures_root, manifest)
	selected = [name.strip() for name in args.workloads.split(",") if name.strip()]
	for name in selected:
		if name not in manifest["workloads"]:
			raise SystemExit(f"unknown workload: {name}")
	work_root = Path(tempfile.mkdtemp(prefix="mad-bench-verify-"))
	summary = {}
	try:
		if "sales" in selected:
			summary["sales"] = verify_sales(mad, fixtures_root, manifest, work_root)
		for name in selected:
			if name == "sales":
				continue
			summary[name] = verify_workload(mad, fixtures_root, manifest, name, work_root)
		# Cross-workload wrong report: a valid PDF from another workload must not pass as Sales.
		if "sales" in selected and "grouped" in selected:
			grouped_pdf = work_root / "grouped" / "artifact.pdf"
			if grouped_pdf.is_file():
				expected_sales = copy.deepcopy(manifest["workloads"]["sales"]["expected"])
				expected_sales.pop("pdf", None)
				expected_sales["pdf"] = bench_pdf.build_pdf_spec("sales", expected_sales, 1)
				try:
					bench_pdf.validate_pdf_content(
						bench_pdf.extract_pdf(grouped_pdf),
						expected_sales,
						expected_sales["pdf"],
					)
				except bench_pdf.PdfContentError as error:
					summary["wrong_report_cross_workload"] = str(error)
				else:
					raise RuntimeError("grouped PDF unexpectedly passed as sales")
		summary["ok"] = True
		print(json.dumps(summary, indent=2, sort_keys=True))
	finally:
		if not args.keep_work:
			shutil.rmtree(work_root, ignore_errors=True)


if __name__ == "__main__":
	sys.exit(main())
