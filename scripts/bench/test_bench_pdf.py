#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Focused tests for the benchmark PDF content oracle and CSV shape checks.

Run with:
	python3 -I scripts/bench/test_bench_pdf.py
"""

import copy
import hashlib
import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
import zlib
from pathlib import Path


BENCH_DIR = Path(__file__).resolve().parent


def _load_module(name, filename):
	spec = importlib.util.spec_from_file_location(name, BENCH_DIR / filename)
	module = importlib.util.module_from_spec(spec)
	spec.loader.exec_module(module)
	return module


bench_pdf = _load_module("mad_bench_pdf_test", "bench_pdf.py")
run_bench = _load_module("mad_run_bench_test", "run_bench.py")
pdf_structure = _load_module("mad_pdf_structure_test", "pdf_structure.py")
workload = _load_module("mad_image_workload_test", "image_workload.py")


def _pdf_stream(dictionary, data, compress=False, global_length=None):
	if compress:
		data = zlib.compress(data)
		dictionary = dictionary + b" /Filter /FlateDecode"
	if global_length is None:
		length = str(len(data)).encode("ascii")
	else:
		length = str(global_length).encode("ascii")
	return b"<< /Length " + length + b" " + dictionary + b" >>\nstream\n" + data + b"\nendstream"


def _build_pdf(objects, trailer_extra=b""):
	out = bytearray(b"%PDF-1.4\n")
	offsets = {}
	for number in range(1, len(objects) + 1):
		body = objects[number - 1]
		if isinstance(body, str):
			body = body.encode("latin-1")
		offsets[number] = len(out)
		out += str(number).encode("ascii") + b" 0 obj\n" + body + b"\nendobj\n"
	xref = len(out)
	out += b"xref\n0 " + str(len(objects) + 1).encode("ascii") + b"\n"
	out += b"0000000000 65535 f \n"
	for number in range(1, len(objects) + 1):
		out += ("%010d 00000 n \n" % offsets[number]).encode("ascii")
	out += b"trailer\n<< /Size " + str(len(objects) + 1).encode("ascii")
	out += b" /Root 1 0 R" + trailer_extra + b" >>\nstartxref\n" + str(xref).encode("ascii") + b"\n%%EOF\n"
	return bytes(out)


def _rgb_image_data(width, height, seed=0):
	return bytes(((x * 17 + y * 31 + seed) & 0xFF) for y in range(height) for x in range(width) for _ in range(3))[:width * height * 3]


def _build_structure_fixture(duplicate_objects=1, page_count=1):
	"""A small PDF whose page draws images directly and through a Form XObject.

	Each page draws /Im1 twice and /Fm once; /Fm draws /Im2 and /Im1.  /Mask is a
	stencil mask drawn directly and is not a visible placement.  /Im1 has a soft
	mask (/SMask).  With duplicate_objects > 1, the repeated /Im1 resource name on
	each page resolves to the same content in separate embedded image objects (the
	pre-optimization shape), while the visible placements and content are identical.
	"""
	im1_pixels = _rgb_image_data(4, 4, seed=0)
	im2_pixels = _rgb_image_data(2, 2, seed=70)
	mask_pixels = bytes([0x40, 0x80] * 8)
	stencil_bits = bytes([0xAA, 0x55])
	# Fixed object numbers: 1 catalog, 2 pages, 3 im1, 4 im2, 5 smask, 6 stencil
	# mask, 7 form; duplicates start at 8.
	im1_number, im2_number, smask_number = 3, 4, 5
	stencil_number, form_number = 6, 7
	duplicate_count = duplicate_objects - 1
	resources_number = 8 + duplicate_count
	content_number = resources_number + 1
	page_number = content_number + 1
	resource_entries = [
		b"/Im1 %d 0 R" % im1_number,
		b"/Im2 %d 0 R" % im2_number,
		b"/Fm %d 0 R" % form_number,
		b"/Mask %d 0 R" % stencil_number,
	]
	for index in range(duplicate_count):
		number = 8 + index
		resource_entries.append(b"/ImDup%d %d 0 R" % (number, number))
	objects = [
		"<< /Type /Catalog /Pages 2 0 R >>",
		None,
		_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask %d 0 R" % smask_number,
			im1_pixels, compress=True),
		_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8",
			im2_pixels, compress=True),
		_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceGray /BitsPerComponent 8",
			mask_pixels, compress=True),
		_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width 8 /Height 1 /ImageMask true /BitsPerComponent 1",
			stencil_bits, compress=True),
		_pdf_stream(
			b"/Type /XObject /Subtype /Form /BBox [0 0 200 200] /Resources %d 0 R" % resources_number,
			b"q 1 0 0 1 0 0 cm /Im2 Do Q\nq 1 0 0 1 0 0 cm /Im1 Do Q\n", compress=True),
	]
	for index in range(duplicate_count):
		objects.append(_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask %d 0 R" % smask_number,
			im1_pixels, compress=True))
	objects.append(b"<< /XObject << " + b" ".join(resource_entries) + b" >> >>")
	second_im1 = b"/ImDup8" if duplicate_count else b"/Im1"
	content_parts = [
		b"q 1 0 0 1 10 20 cm /Im1 Do Q",
		b"q 1 0 0 1 30 20 cm " + second_im1 + b" Do Q",
		b"q 1 0 0 1 60 20 cm /Fm Do Q",
		b"q 1 0 0 1 90 20 cm /Mask Do Q",
	]
	objects.append(_pdf_stream(b"", b"\n".join(content_parts) + b"\n", compress=True))
	page_numbers = []
	for page_index in range(page_count):
		objects.append(
			b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources %d 0 R /Contents %d 0 R >>"
			% (resources_number, content_number))
		page_numbers.append(page_number + page_index)
	kids = b" ".join(b"%d 0 R" % number for number in page_numbers)
	objects[1] = b"<< /Type /Pages /Kids [" + kids + b"] /Count " + str(page_count).encode("ascii") + b" >>"
	for index, value in enumerate(objects):
		if value is None:
			raise AssertionError("missing object %d" % (index + 1))
	return _build_pdf(objects)


class PdfStructureTests(unittest.TestCase):
	def test_counts_visible_placements_forms_masks_and_unique_content(self):
		data = _build_structure_fixture(duplicate_objects=1, page_count=1)
		result = pdf_structure.analyze_pdf_bytes(data)
		self.assertEqual(result["page_count"], 1)
		self.assertEqual(result["total_placements"], 4)
		self.assertEqual(result["total_mask_draws"], 1)
		self.assertEqual(result["embedded_primary_image_objects"], 2)
		self.assertEqual(result["embedded_mask_image_objects"], 2)
		self.assertEqual(result["unique_decoded_images"], 2)
		placements = result["pages"][0]["placements"]
		self.assertEqual([item["bbox"] for item in placements[:2]], [[10.0, 179.0, 1.0, 1.0], [30.0, 179.0, 1.0, 1.0]])
		self.assertEqual(placements[2]["form_chain"], [7])
		self.assertEqual(placements[2]["resource_name"], "/Im2")
		self.assertEqual(placements[3]["resource_name"], "/Im1")
		self.assertTrue(all(item["smask"] == 5 for item in placements if item["resource_name"] == "/Im1"))
		self.assertNotIn(6, [item["image_object"] for item in placements])
		self.assertNotIn(5, [item["image_object"] for item in placements])

	def test_duplicate_embedded_resources_are_valid_content_but_inefficient(self):
		single = pdf_structure.analyze_pdf_bytes(_build_structure_fixture(duplicate_objects=1))
		duplicated = pdf_structure.analyze_pdf_bytes(_build_structure_fixture(duplicate_objects=3))
		# Correctness shape is preserved: same visible placements and same pixel
		# identities, only more embedded primary image resources.
		self.assertEqual(duplicated["total_placements"], single["total_placements"])
		self.assertEqual(duplicated["unique_decoded_images"], single["unique_decoded_images"])
		self.assertEqual(duplicated["unique_decoded_image_sha256"], single["unique_decoded_image_sha256"])
		self.assertEqual(single["embedded_primary_image_objects"], 2)
		self.assertEqual(duplicated["embedded_primary_image_objects"], 4)
		with self.assertRaises(AssertionError):
			self.assertLessEqual(duplicated["embedded_primary_image_objects"], single["unique_decoded_images"])

	def test_parser_fails_closed_on_unsupported_or_malformed_structures(self):
		# Inline image operator.
		base_objects = [
			"<< /Type /Catalog /Pages 2 0 R >>",
			"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 20 20] /Resources 4 0 R /Contents 5 0 R >>",
			"<< /XObject << /Im 6 0 R >> >>",
			_pdf_stream(b"", b"q 1 0 0 1 0 0 cm BI /W 1 /H 1 /CS /G /BPC 8 ID \x00 EI Q", compress=False),
			_pdf_stream(b"/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8", b"\x00\x00\x00", compress=False),
		]
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(_build_pdf(base_objects))
		bad_filter = copy.deepcopy(base_objects)
		bad_filter[4] = _pdf_stream(b"/Filter /DCTDecode", b"", compress=False)
		bad_filter[4] = bad_filter[4].replace(b" /Filter /FlateDecode", b"")
		bad_filter[4] = b"<< /Length 0 /Filter /DCTDecode >>\nstream\n\nendstream"
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(_build_pdf(bad_filter))
		bad_color = copy.deepcopy(base_objects)
		bad_color[4] = _pdf_stream(b"", b"q /Im Do Q", compress=True)
		bad_color[5] = _pdf_stream(b"/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceCMYK /BitsPerComponent 8", b"\x00" * 4, compress=True)
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(_build_pdf(bad_color))
		bad_subtype = copy.deepcopy(base_objects)
		bad_subtype[4] = _pdf_stream(b"", b"q /Im Do Q", compress=True)
		bad_subtype[5] = b"<< /Subtype /PS >>"
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(_build_pdf(bad_subtype))
		# Truncated stream data.
		truncated = _build_pdf(base_objects).replace(b"\nendstream", b"", 1)
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(truncated)
		# A startxref that points at an xref stream instead of a classic table.
		xref_stream = bytearray(b"%PDF-1.4\n1 0 obj\n<< /Type /XRef /Size 2 /Root 2 0 R >>\nstream\n\nendstream\nendobj\n")
		xref_stream += b"startxref\n9\n%%EOF\n"
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(bytes(xref_stream))
		# Non-zero page rotation and unknown XObject subtypes also fail closed.
		rotated = copy.deepcopy(base_objects)
		rotated[4] = _pdf_stream(b"", b"q /Im Do Q", compress=True)
		rotated[2] = b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 20 20] /Rotate 90 /Resources 4 0 R /Contents 5 0 R >>"
		with self.assertRaises(pdf_structure.PdfStructureError):
			pdf_structure.analyze_pdf_bytes(_build_pdf(rotated))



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


def _image_pdf(pngs, draws):
	"""Build a minimal 100x100 PDF drawing fixture PNGs at contain-fit rectangles.

	draws is a list of (png_index, x, y, width, height) in top-left page
	coordinates.  Image pixel data comes from the same decoded PNG bytes the
	validator expects.
	"""
	decoded = []
	for png in pngs:
		width, height, channels, color_type, rows = workload.decode_png_pixels(png)
		if color_type != 2:
			raise AssertionError("fixture helper expects opaque RGB PNGs")
		decoded.append((width, height, b"".join(bytes(row) for row in rows)))
	image_objects = []
	for width, height, raw in decoded:
		image_objects.append(_pdf_stream(
			b"/Type /XObject /Subtype /Image /Width %d /Height %d "
			b"/ColorSpace /DeviceRGB /BitsPerComponent 8" % (width, height),
			raw, compress=True))
	resource_entries = [b"/Im%d %d 0 R" % (index, 3 + index) for index in range(len(pngs))]
	objects = [
		"<< /Type /Catalog /Pages 2 0 R >>",
		None,
	]
	objects.extend(image_objects)
	resources_number = 3 + len(pngs)
	objects.append(b"<< /XObject << " + b" ".join(resource_entries) + b" >> >>")
	content_parts = []
	for png_index, x, y, width, height in draws:
		# PDF user space is y-up; the helper takes top-left coordinates.
		pdf_y = 100.0 - y - height
		content_parts.append(
			("q %g 0 0 %g %g %g cm /Im%d Do Q" % (width, height, x, pdf_y, png_index)).encode("ascii"))
	objects.append(_pdf_stream(b"", b"\n".join(content_parts) + b"\n", compress=True))
	page_number = 3 + len(pngs) + 2
	objects.append(
		b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources %d 0 R /Contents %d 0 R >>"
		% (resources_number, resources_number + 1))
	objects[1] = b"<< /Type /Pages /Kids [%d 0 R] /Count 1 >>" % page_number
	return _build_pdf(objects)


def _assignments_for(png_indices_frames):
	return [[{
		"frame": [float(value) for value in frame],
		"visible_bbox": [float(value) for value in frame],
		"png_index": png_index,
	} for png_index, frame in png_indices_frames]]


def _layout_for(png_indices_frames, image_size):
	return {"Body": [{
		"x": frame[0] - 10.0, "y": frame[1] - 76.0,
		"width": frame[2], "height": frame[3],
		"png_index": png_index, "image_width": image_size, "image_height": image_size,
	} for png_index, frame in png_indices_frames]}


class ImagePlacementValidationTests(unittest.TestCase):
	def test_correct_repeated_resource_passes_and_duplicate_embedded_fails_efficiency(self):
		png = workload.make_png(4, 4, 0)
		draws = [(0, 10, 76, 4, 4), (0, 30, 76, 4, 4)]
		assignments = _assignments_for([(0, [10.0, 76.0, 4.0, 4.0]),
			(0, [30.0, 76.0, 4.0, 4.0])])
		layout = {"PageHeader": [{
			"x": 10.0, "y": 76.0, "width": 4.0, "height": 4.0,
			"png_index": 0, "image_width": 4, "image_height": 4}]}
		good = pdf_structure.analyze_pdf_bytes(_image_pdf([png], draws))
		summary = workload.validate_pdf_correctness(good, assignments, [png], "repeated", 1,
			layout_images=layout)
		self.assertEqual(summary["pdf_placements"], 2)
		self.assertEqual(summary["pdf_unique_decoded_images"], 1)
		workload.validate_pdf_geometry(good, assignments)
		workload.validate_pdf_resource_efficiency(good, 1)
		# Two embedded copies of identical pixels: correctness still passes,
		# efficiency is a separate assertion and fails.
		duplicated = pdf_structure.analyze_pdf_bytes(
			_image_pdf([png, png], [(0, 10, 76, 4, 4), (1, 30, 76, 4, 4)]))
		workload.validate_pdf_correctness(duplicated, assignments, [png], "repeated", 1,
			layout_images=layout)
		workload.validate_pdf_geometry(duplicated, assignments)
		with self.assertRaises(workload.ValidationError):
			workload.validate_pdf_resource_efficiency(duplicated, 1)

	def test_removed_swapped_and_misplaced_controls_fail_with_plausible_resources(self):
		png0 = workload.make_png(4, 4, 0)
		png1 = workload.make_png(4, 4, 1)
		frames = [(0, [10.0, 76.0, 4.0, 4.0]), (1, [30.0, 76.0, 4.0, 4.0])]
		assignments = _assignments_for(frames)
		layout = {"PageHeader": [{
			"x": frame[0], "y": frame[1], "width": 4.0, "height": 4.0,
			"png_index": png_index, "image_width": 4, "image_height": 4}
			for png_index, frame in frames]}
		# Removed placement: embedded resource count (one) is still plausible for
		# one unique image, but visible placement count/content check fails.
		removed = pdf_structure.analyze_pdf_bytes(_image_pdf([png0], [(0, 10, 76, 4, 4)]))
		with self.assertRaises(workload.ValidationError):
			workload.validate_pdf_correctness(removed, assignments, [png0, png1],
				"distinct", 1, layout_images=layout)
		# Swapped logo: two resources, two unique contents, two placements; the
		# content-to-position identity check must fail.
		swapped = pdf_structure.analyze_pdf_bytes(
			_image_pdf([png0, png1], [(1, 10, 76, 4, 4), (0, 30, 76, 4, 4)]))
		with self.assertRaises(workload.ValidationError):
			workload.validate_pdf_correctness(swapped, assignments, [png0, png1],
				"distinct", 1, layout_images=layout)
		workload.validate_pdf_resource_efficiency(swapped, 2)
		# Misplaced image: one resource, two placements, correct content, but
		# geometry differs.
		misplaced = pdf_structure.analyze_pdf_bytes(
			_image_pdf([png0, png1], [(0, 10, 76, 4, 4), (1, 50, 76, 4, 4)]))
		with self.assertRaises(workload.ValidationError):
			workload.validate_pdf_geometry(misplaced, assignments)
		workload.validate_pdf_resource_efficiency(misplaced, 2)

	def test_raster_controls_catch_removed_swapped_misplaced_and_overflow(self):
		png0 = workload.make_png(4, 4, 0)
		png1 = workload.make_png(4, 4, 1)
		scale = 1.0
		width = height = 80
		assignments = [[
			{"frame": [10.0, 10.0, 20.0, 20.0], "visible_bbox": [10.0, 10.0, 20.0, 20.0], "png_index": 0},
			{"frame": [40.0, 10.0, 20.0, 20.0], "visible_bbox": [40.0, 10.0, 20.0, 20.0], "png_index": 1},
		]]

		def render_with(paint):
			raw = bytearray(b"\xff\xff\xff\xff" * (width * height))
			for png_index, frame in paint:
				_, _, channels, _, rows = workload.decode_png_pixels([png0, png1][png_index])
				x0, y0, fw, fh = [int(value) for value in frame]
				for py in range(y0, y0 + fh):
					for px in range(x0, x0 + fw):
						sx = min(3, int((px - x0) * 4 / fw))
						sy = min(3, int((py - y0) * 4 / fh))
						r, g, b = rows[sy][sx * channels:sx * channels + 3]
						offset = (py * width + px) * 4
						raw[offset:offset + 4] = bytes((r, g, b, 255))
			# validate_raster_geometry reads the raw bytes from the page path.
			import uuid
			path = Path(tempfile.gettempdir()) / ("mad-raster-test-%s.rgba" % uuid.uuid4().hex)
			path.write_bytes(bytes(raw))
			self.addCleanup(lambda: path.unlink(missing_ok=True))
			return {"scale": scale, "pages": [{
				"index": 0, "width": width, "height": height, "rgba": str(path),
				"sha256": hashlib.sha256(bytes(raw)).hexdigest()}]}

		good = render_with([(0, [10, 10, 20, 20]), (1, [40, 10, 20, 20])])
		result = workload.validate_raster_geometry(good, assignments, [png0, png1], "distinct")
		self.assertGreater(result["sampled_points"], 0)
		# Removed placement.
		removed = render_with([(0, [10, 10, 20, 20])])
		with self.assertRaises(workload.ValidationError):
			workload.validate_raster_geometry(removed, assignments, [png0, png1], "distinct")
		# Swapped logo.
		swapped = render_with([(1, [10, 10, 20, 20]), (0, [40, 10, 20, 20])])
		with self.assertRaises(workload.ValidationError):
			workload.validate_raster_geometry(swapped, assignments, [png0, png1], "distinct")
		# Misplaced image.
		misplaced = render_with([(0, [25, 10, 20, 20]), (1, [40, 10, 20, 20])])
		with self.assertRaises(workload.ValidationError):
			workload.validate_raster_geometry(misplaced, assignments, [png0, png1], "distinct")
		# Plausible placements plus overflow outside expected frames.
		allowed = [[[10.0, 10.0, 20.0, 20.0], [40.0, 10.0, 20.0, 20.0]]]
		overflow = render_with([(0, [10, 10, 20, 20]), (1, [40, 10, 20, 20])])
		raw_path = Path(overflow["pages"][0]["rgba"])
		raw = bytearray(raw_path.read_bytes())
		offset = (70 * width + 70) * 4
		raw[offset:offset + 3] = b"\x00\x00\x00"
		raw_path.write_bytes(bytes(raw))
		with self.assertRaises(workload.ValidationError):
			workload.validate_raster_geometry(overflow, assignments, [png0, png1],
				"distinct", allowed_frames=allowed)


if __name__ == "__main__":
	unittest.main(verbosity=2)
