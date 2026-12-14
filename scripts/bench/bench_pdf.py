#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""PDF content validation for the MAD benchmark.

The benchmark's timed interval only measures the CLI child process.  This
module runs afterwards, outside that measurement, to prove a PDF says what the
fixture says: page count, headings, group captions, data values and totals.
macOS uses a small Swift helper over PDFKit (scripts/bench/pdf_oracle.swift)
compiled on demand; no third-party Python package is required.  A structurally
valid PDF with a different report or different values fails validation.
"""

import atexit
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from decimal import Decimal
from pathlib import Path


class PdfOracleError(RuntimeError):
	pass


class PdfContentError(RuntimeError):
	pass


DEFAULT_PAGE_COUNTS = {
	"sales": 1,
	"grouped": 295,
	"detail": 1471,
	"archive": 4,
	"composition": 1,
}


def canonical_sha256(rows):
	text = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
	return hashlib.sha256(text.encode("utf-8")).hexdigest()


def sorted_canonical_rows(rows):
	return sorted(
		rows,
		key=lambda row: json.dumps(row, ensure_ascii=False, separators=(",", ":")),
	)


def normalize_line(line):
	return " ".join(line.split())


def _parse_typed(raw, value_type):
	if raw is None:
		return None
	if value_type == "Integer":
		try:
			return int(raw)
		except (TypeError, ValueError) as error:
			raise PdfContentError(f"PDF value {raw!r} is not an integer") from error
	if value_type == "Number":
		try:
			Decimal(str(raw))
		except Exception as error:
			raise PdfContentError(f"PDF value {raw!r} is not a number") from error
		return str(raw)
	return str(raw)


def _expected_sum_for_field(expected, field):
	for rule in expected.get("sum_rules", []):
		if rule.get("field") == field:
			return Decimal(str(rule["expected"]))
	if expected.get("total") is not None:
		return Decimal(str(expected["total"]))
	raise PdfContentError(f"fixture expected block has no sum for field {field!r}")


def _validate_parsed_rows(rows, expected):
	logical_order = expected.get("logical_columns")
	if not isinstance(logical_order, list) or not logical_order:
		raise PdfContentError("fixture expected block lacks logical_columns")
	if expected.get("sort_mode") == "sorted":
		check_rows = sorted_canonical_rows(rows)
	else:
		check_rows = rows
	if len(check_rows) != expected["row_count"]:
		raise PdfContentError(
			f"PDF parsed {len(check_rows)} rows, expected {expected['row_count']}"
		)
	digest = canonical_sha256(check_rows)
	if digest != expected["rows_sha256"]:
		raise PdfContentError(
			f"PDF row digest {digest} != expected {expected['rows_sha256']}"
		)
	for sample in expected.get("samples", []):
		index = sample["index"]
		if index >= len(check_rows) or check_rows[index] != sample["row"]:
			actual = check_rows[index] if index < len(check_rows) else None
			raise PdfContentError(
				f"PDF sample row {index} {actual!r} != expected {sample['row']!r}"
			)
	sums = {}
	for rule in expected.get("sum_rules", []):
		field = rule["field"]
		if field not in logical_order:
			raise PdfContentError(f"sum rule names unknown field {field}")
		column_index = logical_order.index(field)
		total = Decimal("0")
		for row in check_rows:
			value = row[column_index]
			if value is None:
				continue
			total += Decimal(str(value))
		want = Decimal(str(rule["expected"]))
		if total != want:
			raise PdfContentError(f"PDF sum({field}) {total} != expected {want}")
		sums[field] = str(total)
	null_counts = {}
	for field, want_count in expected.get("null_counts", {}).items():
		if field not in logical_order:
			raise PdfContentError(f"null count names unknown field {field}")
		column_index = logical_order.index(field)
		count = sum(1 for row in check_rows if row[column_index] is None)
		if count != want_count:
			raise PdfContentError(
				f"PDF null count({field}) {count} != expected {want_count}"
			)
		null_counts[field] = count
	return {
		"rows_checked": len(rows),
		"rows_sha256": digest,
		"sums": sums,
		"null_counts": null_counts,
		"totals_checked": len(expected.get("sum_rules", [])),
	}


def _row_pattern(row_by_column, layout_columns):
	parts = []
	captured = []
	last_token = None
	for column in layout_columns:
		if column not in row_by_column:
			raise PdfContentError(f"layout column {column!r} is absent from logical_columns")
		value = row_by_column[column]
		if value is None:
			continue
		token = str(value)
		if not token:
			continue
		if parts:
			if last_token is not None and last_token[-1].isdigit() and token[0].isdigit():
				parts.append(r"\s+")
			else:
				parts.append(r"\s*")
		parts.append("(" + re.escape(token) + ")")
		captured.append(column)
		last_token = token
	if not parts:
		raise PdfContentError("expected row has no non-NULL cells")
	return re.compile("^" + "".join(parts) + "$"), captured


def _validate_expected_sequence(all_lines, expected, spec, required_line_counts):
	rows = expected.get("rows")
	logical_order = expected.get("logical_columns")
	logical_types = expected.get("logical_types", {})
	if not isinstance(rows, list) or not logical_order:
		raise PdfContentError("expected_sequence needs fixture rows and logical_columns")
	layout_columns = spec.get("layout_columns")
	if not isinstance(layout_columns, list) or not layout_columns:
		raise PdfContentError("expected_sequence needs layout_columns")
	for column in layout_columns:
		if column not in logical_order:
			raise PdfContentError(f"layout column {column!r} is not a logical column")
	patterns = []
	for expected_row in rows:
		if len(expected_row) != len(logical_order):
			raise PdfContentError("expected row width differs from logical_columns")
		row_by_column = dict(zip(logical_order, expected_row))
		pattern, captured = _row_pattern(row_by_column, layout_columns)
		patterns.append((pattern, captured))
	parsed = []
	if spec.get("strict_lines"):
		remaining = list(all_lines)
		for line, count in required_line_counts.items():
			key = normalize_line(line)
			for _ in range(count):
				if key not in remaining:
					raise PdfContentError(
						f"required line {key!r} appears fewer than {count} times"
					)
				remaining.remove(key)
		if len(remaining) != len(patterns):
			raise PdfContentError(
				f"PDF has {len(remaining)} non-heading lines, expected {len(patterns)}"
			)
		matched_lines = remaining
	else:
		matched_lines = []
		cursor = 0
		for pattern, _captured in patterns:
			found = None
			for index in range(cursor, len(all_lines)):
				if pattern.fullmatch(all_lines[index]):
					found = all_lines[index]
					cursor = index + 1
					break
			if found is None:
				raise PdfContentError(f"PDF lacks an expected data row matching {pattern.pattern}")
			matched_lines.append(found)
	for line_index, (pattern, captured) in enumerate(patterns):
		line = matched_lines[line_index]
		match = pattern.fullmatch(line)
		if match is None:
			raise PdfContentError(
				f"PDF data row {line_index} is {line!r}, expected pattern {pattern.pattern!r}"
			)
		values = match.groups()
		row_by_column = {}
		for column in logical_order:
			row_by_column[column] = None
		for column, raw in zip(captured, values):
			row_by_column[column] = _parse_typed(raw, logical_types.get(column, "String"))
		parsed.append([row_by_column[column] for column in logical_order])
	summary = _validate_parsed_rows(parsed, expected)
	return summary


def _validate_pattern(all_lines, expected, spec):
	pattern_text = spec.get("pattern")
	if not pattern_text:
		raise PdfContentError("pattern rows mode needs a pattern")
	try:
		pattern = re.compile(pattern_text)
	except re.error as error:
		raise PdfContentError(f"invalid PDF row pattern: {error}") from error
	logical_order = expected.get("logical_columns")
	logical_types = expected.get("logical_types", {})
	if not isinstance(logical_order, list) or not logical_order:
		raise PdfContentError("fixture expected block lacks logical_columns")
	parsed = []
	for line in all_lines:
		match = pattern.fullmatch(line)
		if match is None:
			continue
		groups = match.groupdict()
		row = []
		for column in logical_order:
			if column not in groups:
				raise PdfContentError(
					f"PDF row pattern has no group for logical column {column!r}"
				)
			row.append(_parse_typed(groups[column], logical_types.get(column, "String")))
		parsed.append(row)
	summary = _validate_parsed_rows(parsed, expected)
	group_spec = spec.get("group_checks")
	if group_spec:
		field = group_spec.get("field")
		value_field = group_spec.get("value_field")
		if field not in logical_order or value_field not in logical_order:
			raise PdfContentError("group_checks names an unknown logical column")
		field_index = logical_order.index(field)
		value_index = logical_order.index(value_field)
		counts = {}
		totals = {}
		for row in parsed:
			key = row[field_index]
			counts[key] = counts.get(key, 0) + 1
			value = row[value_index]
			if value is not None:
				totals[key] = totals.get(key, Decimal("0")) + Decimal(str(value))
		expected_counts = expected.get("group_counts", {})
		expected_totals = expected.get("group_totals", {})
		if counts != {key: int(value) for key, value in expected_counts.items()}:
			raise PdfContentError(f"PDF group counts {counts} != expected {expected_counts}")
		formatted = {key: str(value) for key, value in totals.items()}
		if formatted != {key: str(value) for key, value in expected_totals.items()}:
			raise PdfContentError(f"PDF group totals {formatted} != expected {expected_totals}")
		summary["group_counts_checked"] = len(counts)
		summary["group_totals_checked"] = len(totals)
		summary["group_totals"] = formatted
	return summary


def _validate_amount_tokens(combined, expected, spec):
	logical_order = expected.get("logical_columns", [])
	amount_pattern = spec.get("amount_pattern", r"(?<![\d.])(-?\d+\.\d{2})(?![\d.])")
	try:
		tokens = re.findall(amount_pattern, combined)
	except re.error as error:
		raise PdfContentError(f"invalid amount pattern: {error}") from error
	want_count = int(spec.get("count", expected["row_count"]))
	if len(tokens) != want_count:
		raise PdfContentError(f"PDF has {len(tokens)} numeric tokens, expected {want_count}")
	total = sum((Decimal(token) for token in tokens), Decimal("0"))
	field = spec.get("sum_field", "amount")
	want_total = _expected_sum_for_field(expected, field)
	if total != want_total:
		raise PdfContentError(f"PDF sum({field}) {total} != expected {want_total}")
	if field in logical_order:
		field_index = logical_order.index(field)
		token_counts = Counter(tokens)
		for sample in expected.get("samples", []):
			row = sample.get("row", [])
			if field_index < len(row) and row[field_index] is not None:
				want = str(row[field_index])
				if token_counts[want] <= 0:
					raise PdfContentError(f"PDF lacks expected sample {field}={want}")
	summary = {
		"amounts_checked": len(tokens),
		"sums": {field: str(total)},
		"totals_checked": 1,
	}
	ordered = spec.get("ordered_ids")
	if ordered:
		try:
			values = [
				int(raw) for raw in re.findall(ordered["pattern"], combined)
			]
		except re.error as error:
			raise PdfContentError(f"invalid ordered-id pattern: {error}") from error
		first = int(ordered.get("first", 1))
		last = int(ordered.get("last", expected["row_count"]))
		want_ids = list(range(first, last + 1))
		if values != want_ids:
			raise PdfContentError(
				f"PDF ordered ids differ: got {len(values)} entries "
				f"({values[:2]}...{values[-2:] if values else []}), expected {first}..{last}"
			)
		summary["ids_checked"] = len(values)
	return summary


def validate_pdf_content(extracted, expected, spec):
	if not isinstance(extracted, dict) or "page_count" not in extracted or "pages" not in extracted:
		raise PdfContentError("PDF oracle returned an invalid extraction")
	pages = extracted["pages"]
	if not isinstance(pages, list) or len(pages) != extracted["page_count"]:
		raise PdfContentError("PDF oracle page list disagrees with page_count")
	page_count = extracted["page_count"]
	want_pages = spec.get("page_count")
	if want_pages is None:
		raise PdfContentError("PDF specification lacks page_count")
	if page_count != int(want_pages):
		raise PdfContentError(f"PDF has {page_count} pages, expected {int(want_pages)}")
	page_lines = []
	for page in pages:
		page_lines.append([
			normalize_line(line)
			for line in str(page).splitlines()
			if normalize_line(line)
		])
	all_lines = [line for lines in page_lines for line in lines]
	combined = "\n".join(str(page) for page in pages)

	page_header = spec.get("page_header_line")
	if page_header:
		header = normalize_line(page_header)
		for index, lines in enumerate(page_lines):
			if header not in lines:
				raise PdfContentError(
					f"PDF page {index + 1} lacks heading line {header!r}"
				)

	required_line_counts = spec.get("required_line_counts", {})
	line_counts = Counter(all_lines)
	for line, want in required_line_counts.items():
		key = normalize_line(line)
		if line_counts[key] != int(want):
			raise PdfContentError(
				f"PDF line {key!r} appears {line_counts[key]} times, expected {int(want)}"
			)

	required_substrings = spec.get("required_substrings", [])
	for text in required_substrings:
		if text not in combined:
			raise PdfContentError(f"PDF lacks expected text {text!r}")

	for pattern_text in spec.get("forbidden_regexes", []):
		try:
			match = re.search(pattern_text, combined)
		except re.error as error:
			raise PdfContentError(f"invalid forbidden pattern: {error}") from error
		if match is not None:
			start = max(0, match.start() - 30)
			snippet = combined[start:match.end() + 30].replace("\n", " | ")
			raise PdfContentError(
				f"PDF contains forbidden text matching {pattern_text!r}: {snippet!r}"
			)

	summary = {
		"page_count": page_count,
		"page_header_checked": bool(page_header),
		"required_lines_checked": len(required_line_counts),
		"required_substrings_checked": len(required_substrings),
		"forbidden_patterns_checked": len(spec.get("forbidden_regexes", [])),
		"pdf_text_sha256": hashlib.sha256(combined.encode("utf-8")).hexdigest(),
	}

	if spec.get("empty_text"):
		if combined.strip():
			snippet = combined.strip()[:80].replace("\n", " | ")
			raise PdfContentError(f"PDF should have no report text, found {snippet!r}")

	rows_spec = spec.get("rows")
	if rows_spec:
		mode = rows_spec.get("mode")
		if mode == "expected_sequence":
			row_summary = _validate_expected_sequence(
				all_lines, expected, rows_spec, required_line_counts
			)
		elif mode == "pattern":
			row_summary = _validate_pattern(all_lines, expected, rows_spec)
		elif mode == "amount_tokens":
			row_summary = _validate_amount_tokens(combined, expected, rows_spec)
		else:
			raise PdfContentError(f"unknown PDF row validation mode {mode!r}")
		summary.update(row_summary)

	return summary


def build_pdf_spec(workload_name, expected, page_count):
	forbidden = [r"(?i)\bnull\b", "\uFFFD"]
	if workload_name == "sales":
		logical = expected["logical_columns"]
		labels = []
		if "label" in logical:
			index = logical.index("label")
			for row in expected.get("rows", []):
				value = row[index]
				if isinstance(value, str) and value not in labels:
					labels.append(value)
		return {
			"page_count": int(page_count),
			"page_header_line": "id label amount",
			"required_line_counts": {"Sales": 1, "id label amount": 1},
			"required_substrings": labels,
			"forbidden_regexes": forbidden,
			"rows": {
				"mode": "expected_sequence",
				"layout_columns": ["id", "label", "amount"],
				"strict_lines": True,
			},
		}
	if workload_name == "grouped":
		group_totals = expected.get("group_totals", {})
		required = {}
		for region in sorted(group_totals):
			required[f"Region: {region}"] = 1
		for region in sorted(group_totals):
			required[f"Group total: {group_totals[region]}"] = 1
		required[f"Report total: {expected['total']}"] = 1
		return {
			"page_count": int(page_count),
			"page_header_line": "s.amount s.id s.region",
			"required_line_counts": required,
			"required_substrings": [],
			"forbidden_regexes": forbidden,
			"rows": {
				"mode": "pattern",
				"pattern": r"^(?P<amount>-?\d+\.\d{2}) (?P<id>\d+) (?P<region>\S+)$",
				"group_checks": {"field": "region", "value_field": "amount"},
			},
		}
	if workload_name == "detail":
		logical = expected["logical_columns"]
		prefixes = []
		if "description" in logical:
			index = logical.index("description")
			for sample in expected.get("samples", []):
				row = sample.get("row", [])
				if index >= len(row) or not isinstance(row[index], str):
					continue
				prefix = row[index][:24]
				if prefix and prefix not in prefixes:
					prefixes.append(prefix)
		return {
			"page_count": int(page_count),
			"page_header_line": "s.amount s.description s.id",
			"required_line_counts": {},
			"required_substrings": prefixes,
			"forbidden_regexes": forbidden,
			"rows": {
				"mode": "amount_tokens",
				"count": expected["row_count"],
				"sum_field": "amount",
				"amount_pattern": r"(?<![\d.])(-?\d+\.\d{2})(?![\d.])",
				"ordered_ids": {
					"pattern": r"Order (\d{5}):",
					"first": 1,
					"last": expected["row_count"],
				},
			},
		}
	if workload_name == "archive":
		return {
			"page_count": int(page_count),
			"page_header_line": "s.amount s.id s.name",
			"required_line_counts": {},
			"required_substrings": [],
			"forbidden_regexes": forbidden,
			"rows": {
				"mode": "pattern",
				"pattern": r"^(?P<amount>-?\d+\.\d{2}) (?P<id>\d+) (?P<name>.+)$",
			},
		}
	if workload_name == "composition":
		return {
			"page_count": int(page_count),
			"empty_text": True,
			"forbidden_regexes": forbidden,
		}
	raise PdfContentError(f"no PDF content specification for workload {workload_name!r}")


def default_pdf_spec(workload_name, expected):
	if isinstance(expected, dict) and isinstance(expected.get("pdf"), dict):
		return expected["pdf"]
	if workload_name in DEFAULT_PAGE_COUNTS:
		return build_pdf_spec(workload_name, expected, DEFAULT_PAGE_COUNTS[workload_name])
	raise PdfContentError(
		"fixture manifest lacks PDF content expectations; regenerate fixtures"
	)


_DIRECTORY = None
_HELPER_BINARY = None
_EXTRACTION_CACHE = {}


def _cleanup_helper_directory():
	global _DIRECTORY
	if _DIRECTORY is not None:
		shutil.rmtree(_DIRECTORY, ignore_errors=True)
		_DIRECTORY = None


def _compile_helper():
	global _DIRECTORY, _HELPER_BINARY
	if _HELPER_BINARY is not None:
		return _HELPER_BINARY
	if sys.platform != "darwin":
		raise PdfOracleError(
			"PDF content validation uses PDFKit on macOS; no equivalent oracle is configured on this platform"
		)
	source = Path(__file__).resolve().with_name("pdf_oracle.swift")
	if not source.is_file():
		raise PdfOracleError(f"PDF oracle helper source is missing: {source}")
	_DIRECTORY = tempfile.mkdtemp(prefix="mad-bench-pdf-oracle-")
	atexit.register(_cleanup_helper_directory)
	binary = Path(_DIRECTORY) / "pdf_oracle"
	swiftc = shutil.which("swiftc")
	if swiftc is not None:
		command = [swiftc, "-O", str(source), "-o", str(binary)]
	else:
		command = ["xcrun", "--sdk", "macosx", "swiftc", "-O", str(source), "-o", str(binary)]
	try:
		process = subprocess.run(
			command,
			stdin=subprocess.DEVNULL,
			stdout=subprocess.PIPE,
			stderr=subprocess.PIPE,
			timeout=240,
		)
	except (OSError, subprocess.SubprocessError) as error:
		_cleanup_helper_directory()
		raise PdfOracleError(f"could not run the Swift compiler for the PDF oracle: {error}") from error
	if process.returncode != 0 or not binary.is_file():
		detail = process.stderr.decode("utf-8", "replace").strip()
		_cleanup_helper_directory()
		raise PdfOracleError(f"could not compile the PDF oracle helper: {detail[:500]}")
	_HELPER_BINARY = binary
	return binary


def _sha256_file(path):
	digest = hashlib.sha256()
	with open(path, "rb") as handle:
		for block in iter(lambda: handle.read(1024 * 1024), b""):
			digest.update(block)
	return digest.hexdigest()


def extract_pdf(path, digest=None):
	key = digest or _sha256_file(path)
	cached = _EXTRACTION_CACHE.get(key)
	if cached is not None:
		return cached
	binary = _compile_helper()
	try:
		process = subprocess.run(
			[str(binary), str(path)],
			stdin=subprocess.DEVNULL,
			stdout=subprocess.PIPE,
			stderr=subprocess.PIPE,
			timeout=300,
		)
	except (OSError, subprocess.SubprocessError) as error:
		raise PdfOracleError(f"could not execute the PDF oracle: {error}") from error
	if process.returncode != 0:
		detail = process.stderr.decode("utf-8", "replace").strip()
		raise PdfOracleError(f"PDF oracle could not read {path}: {detail[:500]}")
	try:
		extracted = json.loads(process.stdout.decode("utf-8"))
	except (UnicodeDecodeError, json.JSONDecodeError) as error:
		raise PdfOracleError(f"PDF oracle returned invalid JSON: {error}") from error
	if not isinstance(extracted, dict) or "page_count" not in extracted or "pages" not in extracted:
		raise PdfOracleError("PDF oracle returned an unexpected result shape")
	_EXTRACTION_CACHE[key] = extracted
	return extracted
