#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Focused tests for the benchmark PDF content oracle and CSV shape checks.

Run with:
	python3 -I scripts/bench/test_bench_pdf.py
"""

import copy
import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path


BENCH_DIR = Path(__file__).resolve().parent


def _load_module(name, filename):
	spec = importlib.util.spec_from_file_location(name, BENCH_DIR / filename)
	module = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(module)
	return module


bench_pdf = _load_module("mad_bench_pdf_test", "bench_pdf.py")
run_bench = _load_module("mad_run_bench_test", "run_bench.py")


def _sales_expected():
	rows = [
		[1, "Café", "40.00"],
		[2, None, "60.00"],
		[3, "日本", "1234.50"],
		[4, "Zürich", "0.00"],
	]
	return {
		"logical_columns": ["id", "label", "amount"],
		"logical_types": {"id": "Integer", "label": "String", "amount": "Number"},
		"row_count": 4,
		"rows_sha256": bench_pdf.canonical_sha256(rows),
		"rows": rows,
		"samples": [{"index": index, "row": rows[index]} for index in range(4)],
		"sum_rules": [{"field": "amount", "expected": "1334.50"}],
		"null_counts": {"label": 1},
		"total": "1334.50",
	}


def _sales_extracted(lines):
	return {"page_count": 1, "pages": ["\n".join(lines)]}


def _sales_lines(row2_amount="60.00"):
	return [
		"Sales",
		"id label amount",
		"1 Café 40.00",
		f"2 {row2_amount}",
		"3日本 1234.50",
		"4 Zürich 0.00",
	]


def _minimal_pdf(lines):
	def escape(text):
		return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
	content_lines = ["BT", "/F1 12 Tf", "14 TL", "72 720 Td"]
	for index, line in enumerate(lines):
		if index:
			content_lines.append("T*")
		content_lines.append("(" + escape(line) + ") Tj")
	content_lines.append("ET")
	stream = "\n".join(content_lines).encode("latin-1")
	objects = [
		b"<< /Type /Catalog /Pages 2 0 R >>",
		b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
		b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
		b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
		b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n"
		+ stream + b"\nendstream",
	]
	out = bytearray(b"%PDF-1.4\n")
	offsets = [0]
	for number, obj in enumerate(objects, 1):
		offsets.append(len(out))
		out += str(number).encode() + b" 0 obj\n" + obj + b"\nendobj\n"
	xref = len(out)
	out += b"xref\n0 " + str(len(objects) + 1).encode() + b"\n"
	out += b"0000000000 65535 f \n"
	for offset in offsets[1:]:
		out += ("%010d 00000 n \n" % offset).encode()
	out += b"trailer\n<< /Size " + str(len(objects) + 1).encode()
	out += b" /Root 1 0 R >>\nstartxref\n" + str(xref).encode() + b"\n%%EOF\n"
	return bytes(out)


class PdfContentValidationTests(unittest.TestCase):
	def test_sales_expected_passes_and_changed_value_fails(self):
		expected = _sales_expected()
		spec = bench_pdf.build_pdf_spec("sales", expected, 1)
		result = bench_pdf.validate_pdf_content(
			_sales_extracted(_sales_lines("60.00")), expected, spec
		)
		self.assertEqual(result["rows_checked"], 4)
		self.assertEqual(result["null_counts"], {"label": 1})
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(
				_sales_extracted(_sales_lines("600.00")), expected, spec
			)

	def test_wrong_report_wrong_page_count_and_forbidden_null_fail(self):
		expected = _sales_expected()
		spec = bench_pdf.build_pdf_spec("sales", expected, 1)
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(
				_sales_extracted(["Sales", "id label amount", "1 Café 40.00"]),
				expected,
				spec,
			)
		wrong_report = _sales_extracted([
			"Sales", "id label amount", "1 Café 40.00", "2 60.00",
			"3日本 1234.50", "4 Zürich 0.00",
		])
		wrong_report["pages"].append("extra page")
		wrong_report["page_count"] = 2
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(wrong_report, expected, spec)
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(
				_sales_extracted(["Sales", "id label amount", "1 Café 40.00", "2 null 60.00"]),
				expected,
				spec,
			)

	def test_structurally_valid_pdf_with_wrong_report_fails(self):
		expected = _sales_expected()
		spec = bench_pdf.build_pdf_spec("sales", expected, 1)
		wrong = _sales_extracted(["Other Report", "a b c", "1 x 0.00"])
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(wrong, expected, spec)

	def test_grouped_pattern_captions_totals_and_group_checks(self):
		rows = [
			[1, "Central", "3162.25"],
			[8, "Central", "2020.50"],
			[2, "East", "484.50"],
		]
		expected = {
			"logical_columns": ["id", "region", "amount"],
			"logical_types": {"id": "Integer", "region": "String", "amount": "Number"},
			"row_count": 3,
			"rows_sha256": bench_pdf.canonical_sha256(rows),
			"samples": [{"index": index, "row": rows[index]} for index in range(3)],
			"sum_rules": [{"field": "amount", "expected": "5667.25"}],
			"null_counts": {"region": 0, "amount": 0},
			"total": "5667.25",
			"group_counts": {"Central": 2, "East": 1},
			"group_totals": {"Central": "5182.75", "East": "484.50"},
		}
		spec = bench_pdf.build_pdf_spec("grouped", expected, 2)
		extracted = {
			"page_count": 2,
			"pages": [
				"s.amount s.id s.region\nRegion: Central\n3162.25 1 Central\n"
				"2020.50 8 Central\nGroup total: 5182.75",
				"s.amount s.id s.region\nRegion: East\n484.50 2 East\n"
				"Group total: 484.50\nReport total: 5667.25",
			],
		}
		result = bench_pdf.validate_pdf_content(extracted, expected, spec)
		self.assertEqual(result["rows_checked"], 3)
		self.assertEqual(result["group_totals_checked"], 2)
		wrong = copy.deepcopy(extracted)
		wrong["pages"][1] = wrong["pages"][1].replace("Report total: 5667.25", "Report total: 9999.99")
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(wrong, expected, spec)

	def test_amount_token_and_ordered_id_detail_check(self):
		rows = [[1, "Order 00001: 2 x Precision Washer, São Paulo", "10.00"],
				[2, "Order 00002: 3 x Precision Washer, Tokyo", "20.50"]]
		expected = {
			"logical_columns": ["id", "description", "amount"],
			"logical_types": {"id": "Integer", "description": "String", "amount": "Number"},
			"row_count": 2,
			"rows_sha256": bench_pdf.canonical_sha256(rows),
			"samples": [{"index": index, "row": rows[index]} for index in range(2)],
			"sum_rules": [{"field": "amount", "expected": "30.50"}],
			"null_counts": {"id": 0, "description": 0, "amount": 0},
		}
		spec = bench_pdf.build_pdf_spec("detail", expected, 1)
		extracted = _sales_extracted([
			"s.amount s.description s.id",
			"10.00 20.50 Order 00001: 2 x Precision Washer 1",
			"Order 00002: 3 x Precision Washer 2",
		])
		result = bench_pdf.validate_pdf_content(extracted, expected, spec)
		self.assertEqual(result["amounts_checked"], 2)
		self.assertEqual(result["ids_checked"], 2)
		wrong = _sales_extracted([
			"s.amount s.description s.id",
			"10.00 20.00 Order 00001: 2 x Precision Washer 1",
			"Order 00002: 3 x Precision Washer 2",
		])
		with self.assertRaises(bench_pdf.PdfContentError):
			bench_pdf.validate_pdf_content(wrong, expected, spec)


class CsvShapeTests(unittest.TestCase):
	def _expected(self):
		return {
			"logical_columns": ["id", "label", "amount"],
			"logical_types": {"id": "Integer", "label": "String", "amount": "Number"},
			"columns": [
				{"key": '"sales0"."amount"', "name": "amount"},
				{"key": '"sales0"."id"', "name": "id"},
				{"key": '"sales0"."label"', "name": "label"},
			],
			"row_count": 2,
			"rows_sha256": bench_pdf.canonical_sha256([[1, "Café", "40.00"], [2, None, "60.00"]]),
			"samples": [],
			"sum_rules": [{"field": "amount", "expected": "100.00"}],
			"null_counts": {"label": 1},
		}

	def test_csv_compiled_order_is_required(self):
		expected = self._expected()
		with tempfile.TemporaryDirectory() as directory:
			good = Path(directory) / "good.csv"
			good.write_text(
				'"""sales0"".""amount""","""sales0"".""id""","""sales0"".""label"""\r\n'
				'40.00,1,Café\r\n60.00,2,\r\n',
				encoding="utf-8",
			)
			observed = run_bench.validate_result_csv(good, expected)
			self.assertEqual(observed["columns"][0], '"sales0"."amount"')
			bad = Path(directory) / "bad.csv"
			bad.write_text(
				'"""sales0"".""id""","""sales0"".""label""","""sales0"".""amount"""\r\n'
				'1,Café,40.00\r\n2,,60.00\r\n',
				encoding="utf-8",
			)
			with self.assertRaises(run_bench.ValidationError):
				run_bench.validate_result_csv(bad, expected)


@unittest.skipUnless(
	sys.platform == "darwin" and shutil.which("swiftc"), "PDFKit helper needs macOS swiftc"
)
class PdfKitOracleTests(unittest.TestCase):
	def test_real_pdfkit_oracle_accepts_expected_report_and_rejects_wrong_report(self):
		with tempfile.TemporaryDirectory() as directory:
			good_path = Path(directory) / "good.pdf"
			bad_path = Path(directory) / "bad.pdf"
			good_path.write_bytes(_minimal_pdf(["Sales", "id label amount"]))
			bad_path.write_bytes(_minimal_pdf(["Other Report", "id label amount"]))
			expected = {
				"logical_columns": ["id", "label", "amount"],
				"logical_types": {"id": "Integer", "label": "String", "amount": "Number"},
				"rows": [],
				"row_count": 0,
				"rows_sha256": bench_pdf.canonical_sha256([]),
			}
			spec = {
				"page_count": 1,
				"required_line_counts": {"Sales": 1, "id label amount": 1},
			}
			good = bench_pdf.extract_pdf(good_path)
			bench_pdf.validate_pdf_content(good, expected, spec)
			bad = bench_pdf.extract_pdf(bad_path)
			with self.assertRaises(bench_pdf.PdfContentError):
				bench_pdf.validate_pdf_content(bad, expected, spec)
			expected_with_spec = {"pdf": spec}
			run_bench.validate_export_pdf(str(good_path), expected_with_spec, "sales")
			with self.assertRaises(run_bench.ValidationError):
				run_bench.validate_export_pdf(str(bad_path), expected_with_spec, "sales")


if __name__ == "__main__":
	unittest.main(verbosity=2)
