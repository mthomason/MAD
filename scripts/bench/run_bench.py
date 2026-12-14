#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Run reproducible MAD CLI benchmarks against deterministic fixtures.

Usage:
	python3 -I scripts/bench/run_bench.py \
		--mad head=/tmp/mad-rel-head/mad \
		--mad pre232=/tmp/mad-rel-pre232/mad \
		--fixtures /tmp/mad-bench/fixtures \
		--out /tmp/mad-bench/results

A single --mad runs one build.  Two --mad paths run paired A/B measurements
in alternating ABBA blocks with one warm-up per cell and binary.  Every sample
copies the fixture into a fresh work directory and a fresh CFFIXED_USER_HOME so
cache state is isolated.  Timings use perf_counter_ns around the child and
per-child rusage from os.wait4.  Correctness is validated outside the timed
interval; invalid output is never accepted into the summary.
"""

import argparse
import csv
import datetime
import hashlib
import json
import os
import platform
import shlex
import shutil
import statistics
import subprocess
import sys
import time
import traceback
import uuid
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

WORKLOAD_ORDER = ["sales", "grouped", "detail", "composition", "archive"]
COMMON_OPERATIONS = [
	"refresh_cold", "refresh_warm", "result_summary", "result_json", "result_csv",
	"export_csv", "export_json", "export_html", "export_pdf",
]
COMPOSITION_NODE_OPERATIONS = [
	"node_result_accounts", "node_result_payments", "node_result_invoices",
	"node_result_billing", "node_result_root",
]
ARCHIVE_OPERATIONS = [
	"refresh_cold", "refresh_warm", "inspect", "validate", "result_summary",
	"result_json", "result_csv", "export_csv", "export_json", "export_html",
	"export_pdf",
]
EXPORT_FORMATS = {
	"export_csv": "csv",
	"export_json": "json",
	"export_html": "html",
	"export_pdf": "pdf",
}
TRACE_EMPTY_OPERATIONS = {
	"result_summary", "result_json", "result_csv", "export_csv", "export_json",
	"export_html", "export_pdf", "inspect", "validate",
} | set(COMPOSITION_NODE_OPERATIONS)
DETERMINISTIC_ARTIFACT_OPERATIONS = set(EXPORT_FORMATS)
DETERMINISTIC_STDOUT_OPERATIONS = {"result_csv"}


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


def fingerprint_file(path):
	path = Path(path)
	try:
		size = path.stat().st_size
		digest = sha256_file(path)
		readable = True
		exists = True
	except OSError:
		return {"exists": path.exists(), "readable": False, "bytes": None, "sha256": None}
	return {"exists": exists, "readable": readable, "bytes": size, "sha256": digest}


def canonical_sha256(rows):
	text = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
	return sha256_bytes(text.encode("utf-8"))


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


def canonical_rows_from_result(result, logical_order):
	columns = result["columns"]
	names = [logical_name(column) for column in columns]
	index_by_name = {}
	for index, name in enumerate(names):
		if name in index_by_name:
			raise ValidationError(f"result has duplicate logical column {name}: {columns}")
		index_by_name[name] = index
	missing = [name for name in logical_order if name not in index_by_name]
	if missing:
		raise ValidationError(f"result columns missing {missing}: {columns}")
	rows = []
	for row in result["rows"]:
		if len(row) != len(columns):
			raise ValidationError(f"result row width {len(row)} != {len(columns)}")
		rows.append([row[index_by_name[name]] for name in logical_order])
	return rows


def validate_expected_rows(rows, expected):
	rows = [list(row) for row in rows]
	if expected.get("sort_mode") == "sorted":
		rows = sorted_canonical_rows(rows)
	if len(rows) != expected["row_count"]:
		raise ValidationError(
			f"row count {len(rows)} != expected {expected['row_count']}"
		)
	digest = canonical_sha256(rows)
	if digest != expected["rows_sha256"]:
		raise ValidationError(
			f"rows digest {digest} != expected {expected['rows_sha256']}"
		)
	logical_order = expected["logical_columns"]
	for sample in expected.get("samples", []):
		index = sample["index"]
		if index >= len(rows) or rows[index] != sample["row"]:
			actual = rows[index] if index < len(rows) else None
			raise ValidationError(
				f"sample row {index} differs: {actual!r} != {sample['row']!r}"
			)
	sums = {}
	for rule in expected.get("sum_rules", []):
		field = rule["field"]
		if field not in logical_order:
			raise ValidationError(f"sum rule names unknown field {field}")
		column_index = logical_order.index(field)
		total = Decimal("0")
		for row in rows:
			value = row[column_index]
			if value is None:
				continue
			total += Decimal(str(value))
		want = Decimal(str(rule["expected"]))
		if total != want:
			raise ValidationError(
				f"sum({field}) {total} != expected {want}"
			)
		sums[field] = str(total)
	null_counts = {}
	for field, want_count in expected.get("null_counts", {}).items():
		if field not in logical_order:
			raise ValidationError(f"null count names unknown field {field}")
		column_index = logical_order.index(field)
		count = sum(1 for row in rows if row[column_index] is None)
		if count != want_count:
			raise ValidationError(
				f"null count({field}) {count} != expected {want_count}"
			)
		null_counts[field] = count
	return {
		"row_count": len(rows),
		"rows_sha256": digest,
		"sums": sums,
		"null_counts": null_counts,
	}


def load_json_file(path):
	try:
		return json.loads(Path(path).read_text(encoding="utf-8"))
	except Exception as error:
		raise ValidationError(f"could not read JSON {path}: {error}") from error


def validate_result_json(result, expected):
	if result.get("ok") is not True:
		raise ValidationError(f"result JSON is not ok: {result.get('error')}")
	if result.get("truncated") is not False:
		raise ValidationError("result JSON is truncated")
	if result.get("rowCount") != expected["row_count"]:
		raise ValidationError(
			f"result rowCount {result.get('rowCount')} != {expected['row_count']}"
		)
	if result.get("returned") != expected["row_count"]:
		raise ValidationError(
			f"result returned {result.get('returned')} != {expected['row_count']}"
		)
	actual_columns = columns_summary(result.get("columns", []))
	if actual_columns != expected["columns"]:
		raise ValidationError(
			f"result columns differ:\nactual={actual_columns}\nexpected={expected['columns']}"
		)
	if expected.get("query_id") is not None and result.get("query") != expected["query_id"]:
		raise ValidationError(
			f"result query id {result.get('query')} != expected {expected['query_id']}"
		)
	generation = result.get("generation")
	if not isinstance(generation, str) or not generation:
		raise ValidationError("result JSON has no generation")
	rows = canonical_rows_from_result(result, expected["logical_columns"])
	validated = validate_expected_rows(rows, expected)
	validated["generation"] = generation
	validated["columns"] = actual_columns
	validated["returned"] = result.get("returned")
	validated["truncated"] = result.get("truncated")
	validated["query"] = result.get("query")
	return validated


def header_logical_name(text):
	text = text.strip()
	if "." in text:
		return text.split(".")[-1].strip('"')
	return text.strip('"')


def validate_result_csv(path, expected):
	with open(path, "r", encoding="utf-8", newline="") as handle:
		reader = csv.reader(handle)
		try:
			header = next(reader)
		except StopIteration:
			raise ValidationError("CSV output is empty")
		names = [header_logical_name(cell) for cell in header]
		if len(set(names)) != len(names):
			raise ValidationError(f"CSV header has duplicate names: {header}")
		if sorted(names) != sorted(expected["logical_columns"]):
			raise ValidationError(
				f"CSV header {names} does not match {expected['logical_columns']}"
			)
		ordered_names = [logical_name(column) for column in expected["columns"]]
		if names != ordered_names:
			raise ValidationError(
				f"CSV header order {names} does not match the compiled order {ordered_names}"
			)
		index_by_name = {name: index for index, name in enumerate(names)}
		rows = []
		for line_number, row in enumerate(reader, 2):
			if len(row) != len(names):
				raise ValidationError(
					f"CSV line {line_number} has {len(row)} fields, expected {len(names)}"
				)
			values = []
			for field in expected["logical_columns"]:
				raw = row[index_by_name[field]]
				value_type = expected["logical_types"][field]
				if raw == "":
					values.append(None)
				elif value_type == "Integer":
					try:
						values.append(int(raw))
					except ValueError as error:
						raise ValidationError(
							f"CSV field {field} on line {line_number} is not an integer: {raw!r}"
						) from error
				elif value_type == "Number":
					values.append(raw)
				else:
					values.append(raw)
			rows.append(values)
	validated = validate_expected_rows(rows, expected)
	validated["columns"] = header
	return validated


def validate_export_json(path, expected):
	data = load_json_file(path)
	if data.get("format") != "mad.report/1":
		raise ValidationError(f"export JSON format differs: {data.get('format')}")
	columns = data.get("columns", [])
	names = [logical_name(column) for column in columns]
	if sorted(names) != sorted(expected["logical_columns"]) or len(set(names)) != len(names):
		raise ValidationError(f"export JSON columns {names} mismatch {expected['logical_columns']}")
	key_by_name = {logical_name(column): column.get("key") for column in columns}
	rows = []
	for row_object in data.get("rows", []):
		if not isinstance(row_object, dict):
			raise ValidationError("export JSON row is not an object")
		values = []
		for field in expected["logical_columns"]:
			if key_by_name[field] not in row_object:
				raise ValidationError(f"export JSON row lacks key {key_by_name[field]}")
			raw = row_object[key_by_name[field]]
			value_type = expected["logical_types"][field]
			if raw is None:
				values.append(None)
			elif value_type == "Integer":
				values.append(int(raw))
			elif value_type == "Number":
				dec = Decimal(str(raw)).quantize(Decimal("0.01"))
				values.append(format(dec, "f"))
			else:
				values.append(raw)
		rows.append(values)
	validated = validate_expected_rows(rows, expected)
	validated["format"] = data.get("format")
	validated["columns"] = columns
	query = data.get("query") or {}
	if "rowCount" in query and query["rowCount"] != expected["row_count"]:
		raise ValidationError(
			f"export JSON query.rowCount {query['rowCount']} != {expected['row_count']}"
		)
	validated["query_row_count"] = query.get("rowCount")
	return validated


def validate_export_html(path, expected):
	fingerprint = fingerprint_file(path)
	if not fingerprint["exists"] or not fingerprint["readable"] or fingerprint["bytes"] == 0:
		raise ValidationError("HTML artifact is missing, unreadable, or empty")
	try:
		text = Path(path).read_text(encoding="utf-8")
	except UnicodeDecodeError as error:
		raise ValidationError(f"HTML artifact is not UTF-8: {error}") from error
	lower = text.lower()
	if "<!doctype html" not in lower and "<html" not in lower:
		raise ValidationError("HTML artifact does not contain an HTML document")
	markers = expected.get("html_contains", [])
	missing = [marker for marker in markers if marker not in text]
	if missing:
		raise ValidationError(f"HTML artifact is missing expected markers: {missing[:5]}")
	return {
		"format": "html",
		"bytes": fingerprint["bytes"],
		"markers_checked": len(markers),
		"markers_missing": 0,
	}


def validate_export_pdf(path, expected, workload_name=None):
	fingerprint = fingerprint_file(path)
	if not fingerprint["exists"] or not fingerprint["readable"] or fingerprint["bytes"] < 512:
		raise ValidationError("PDF artifact is missing, unreadable, or too small")
	with open(path, "rb") as handle:
		head = handle.read(8)
		handle.seek(max(0, fingerprint["bytes"] - 2048))
		tail = handle.read()
	if not head.startswith(b"%PDF-"):
		raise ValidationError(f"PDF artifact header is {head!r}")
	if b"%%EOF" not in tail:
		raise ValidationError("PDF artifact has no %%EOF trailer")
	try:
		pdf_spec = bench_pdf.default_pdf_spec(workload_name, expected)
		extracted = bench_pdf.extract_pdf(path, fingerprint["sha256"])
		content = bench_pdf.validate_pdf_content(extracted, expected, pdf_spec)
	except bench_pdf.PdfOracleError as error:
		raise ValidationError(f"PDF content oracle failed: {error}") from error
	except bench_pdf.PdfContentError as error:
		raise ValidationError(f"PDF content validation failed: {error}") from error
	return {
		"format": "pdf",
		"header": head.decode("ascii", "replace"),
		"has_eof": True,
		"bytes": fingerprint["bytes"],
		"pdf_content": content,
	}


def validate_refresh_object(obj, expected_row_count):
	if obj.get("ok") is not True:
		raise ValidationError(f"refresh is not ok: {obj.get('error')}")
	if obj.get("published") is not True:
		raise ValidationError("refresh did not publish")
	available = obj.get("available") or {}
	attempt = obj.get("attempt") or {}
	if attempt.get("status") != "ok":
		raise ValidationError(f"refresh attempt status is {attempt.get('status')}")
	if attempt.get("rowCount") != expected_row_count:
		raise ValidationError(f"refresh attempt rowCount {attempt.get('rowCount')} != {expected_row_count}")
	if available.get("rowCount") != expected_row_count:
		raise ValidationError(f"refresh available rowCount {available.get('rowCount')} != {expected_row_count}")
	generation = available.get("generation")
	if not isinstance(generation, str) or not generation:
		raise ValidationError("refresh published no generation")
	elapsed = attempt.get("elapsed")
	if not isinstance(elapsed, (int, float)) or elapsed < 0:
		raise ValidationError(f"refresh attempt elapsed is invalid: {elapsed!r}")
	return {
		"status": attempt.get("status"),
		"attemptRowCount": attempt.get("rowCount"),
		"elapsed": elapsed,
		"published": obj.get("published"),
		"rowCount": available.get("rowCount"),
		"availableRowCount": available.get("rowCount"),
		"generation": generation,
		"publishedAt": available.get("publishedAt"),
	}


def validate_summary_object(obj, expected):
	if obj.get("ok") is not True:
		raise ValidationError(f"result summary is not ok: {obj.get('error')}")
	if obj.get("summary") is not True:
		raise ValidationError("result --summary JSON lacks summary:true")
	if obj.get("rowCount") != expected["row_count"]:
		raise ValidationError(f"summary rowCount {obj.get('rowCount')} != {expected['row_count']}")
	columns = columns_summary(obj.get("columns", []))
	if columns != expected["columns"]:
		raise ValidationError(
			f"summary columns differ:\nactual={columns}\nexpected={expected['columns']}"
		)
	generation = obj.get("generation")
	if not isinstance(generation, str) or not generation:
		raise ValidationError("summary has no generation")
	if expected.get("query_id") is not None and obj.get("query") != expected["query_id"]:
		raise ValidationError(
			f"summary query {obj.get('query')} != expected {expected['query_id']}"
		)
	return {
		"columns": columns,
		"row_count": obj.get("rowCount"),
		"generation": generation,
		"query": obj.get("query"),
	}


def validate_inspect_object(obj, workload_name, workload):
	if obj.get("ok") is not True:
		raise ValidationError("inspect is not ok")
	document = obj.get("document") or {}
	container = obj.get("container") or {}
	expected_workload = workload["expected"]
	if workload_name == "composition":
		if document.get("type") != "composed":
			raise ValidationError(f"composition document type is {document.get('type')}")
		if document.get("rootQuery") != expected_workload["root_query_id"]:
			raise ValidationError(
				f"composition rootQuery {document.get('rootQuery')} != {expected_workload['root_query_id']}"
			)
		actual_queries = {query.get("name"): query.get("id") for query in document.get("queries", [])}
		if actual_queries != expected_workload["query_ids"]:
			raise ValidationError(
				f"composition queries {actual_queries} != {expected_workload['query_ids']}"
			)
	else:
		if document.get("type") != "standard":
			raise ValidationError(f"standard document type is {document.get('type')}")
	expected_document = expected_workload.get("document")
	if expected_document:
		for key, want in expected_document.items():
			if want is not None and document.get(key) != want:
				raise ValidationError(
					f"inspect document.{key} {document.get(key)} != {want}"
				)
	store = container.get("store") or {}
	if not store.get("present"):
		raise ValidationError("inspect container store is not present")
	if not isinstance(store.get("pageCount"), int) or store["pageCount"] <= 0:
		raise ValidationError(f"inspect store pageCount invalid: {store.get('pageCount')}")
	return {
		"type": document.get("type"),
		"elements": document.get("elements"),
		"sections": document.get("sections"),
		"rootQuery": document.get("rootQuery"),
		"queries": [
			{"id": query.get("id"), "name": query.get("name"), "isRoot": query.get("isRoot")}
			for query in document.get("queries", [])
		],
		"store": {
			"present": store.get("present"),
			"pageSize": store.get("pageSize"),
			"pageCount": store.get("pageCount"),
			"sqliteVersion": store.get("sqliteVersion"),
			"kind": store.get("kind"),
		},
	}


def validate_validate_object(obj):
	if obj.get("ok") is not True:
		raise ValidationError("validate is not ok")
	if obj.get("valid") is not True:
		raise ValidationError(f"validate returned valid={obj.get('valid')}")
	diagnostics = obj.get("diagnostics")
	if diagnostics:
		raise ValidationError(f"validate returned diagnostics: {diagnostics[:3]}")
	warnings = obj.get("warnings")
	if warnings:
		raise ValidationError(f"validate returned warnings: {warnings[:3]}")
	return {
		"valid": True,
		"diagnostics": 0,
		"warnings": 0,
	}


def validate_export_envelope(obj, fmt, artifact_path):
	if obj.get("ok") is not True:
		raise ValidationError(f"export {fmt} envelope is not ok: {obj.get('error')}")
	if obj.get("format") != fmt:
		raise ValidationError(f"export envelope format {obj.get('format')} != {fmt}")
	fingerprint = fingerprint_file(artifact_path)
	if not fingerprint["exists"] or not fingerprint["readable"]:
		raise ValidationError(f"export {fmt} artifact is missing or unreadable")
	if obj.get("bytes") != fingerprint["bytes"]:
		raise ValidationError(
			f"export envelope bytes {obj.get('bytes')} != artifact bytes {fingerprint['bytes']}"
		)
	if not isinstance(obj.get("path"), str) or not obj["path"]:
		raise ValidationError("export envelope lacks path")
	return {
		"format": fmt,
		"envelope_bytes": obj.get("bytes"),
		"envelope_path": obj.get("path"),
		"artifact": fingerprint,
	}


def make_base_env(home, extra=None):
	env = dict(os.environ)
	for key in ("MAD_CLI_TEST_TRACE", "MAD_SALES_FIXTURE_DIR", "MAD_BIN", "MAD_CLI_MESSAGES"):
		env.pop(key, None)
	env["LLVM_PROFILE_FILE"] = "/dev/null"
	env["CFFIXED_USER_HOME"] = str(home)
	env["MAD_LOCALE"] = "en"
	env["NO_COLOR"] = "1"
	if extra:
		for key, value in extra.items():
			env[key] = str(value)
	return env


def run_quick(argv, cwd, env, timeout=600):
	return subprocess.run(
		[str(arg) for arg in argv],
		cwd=str(cwd),
		env=env,
		stdin=subprocess.DEVNULL,
		stdout=subprocess.PIPE,
		stderr=subprocess.PIPE,
		timeout=timeout,
	)


def measure_child(argv, cwd, env, stdout_path, stderr_path):
	with open(stdout_path, "wb") as stdout_handle, open(stderr_path, "wb") as stderr_handle:
		start = time.perf_counter_ns()
		process = subprocess.Popen(
			[str(arg) for arg in argv],
			cwd=str(cwd),
			env=env,
			stdin=subprocess.DEVNULL,
			stdout=stdout_handle,
			stderr=stderr_handle,
		)
		pid, status, rusage = os.wait4(process.pid, 0)
		end = time.perf_counter_ns()
		exit_code = os.waitstatus_to_exitcode(status)
		process.returncode = exit_code
	wall_ns = end - start
	cpu_user_ns = int(round(rusage.ru_utime * 1_000_000_000))
	cpu_sys_ns = int(round(rusage.ru_stime * 1_000_000_000))
	maxrss = int(rusage.ru_maxrss)
	if sys.platform != "darwin":
		maxrss *= 1024
	return {
		"wall_ns": wall_ns,
		"cpu_user_ns": cpu_user_ns,
		"cpu_sys_ns": cpu_sys_ns,
		"cpu_total_ns": cpu_user_ns + cpu_sys_ns,
		"maxrss_bytes": maxrss,
		"exit_code": exit_code,
		"signaled": bool(os.WIFSIGNALED(status)),
		"signal": os.WTERMSIG(status) if os.WIFSIGNALED(status) else 0,
		"page_faults_minor": int(rusage.ru_minflt),
		"page_faults_major": int(rusage.ru_majflt),
		"voluntary_context_switches": int(rusage.ru_nvcsw),
		"involuntary_context_switches": int(rusage.ru_nivcsw),
	}


def workload_operations(workload_name):
	if workload_name == "composition":
		return (
			["refresh_cold", "refresh_warm", "result_summary", "result_json", "result_csv"]
			+ COMPOSITION_NODE_OPERATIONS
			+ ["export_csv", "export_json", "export_html", "export_pdf"]
		)
	if workload_name == "archive":
		return list(ARCHIVE_OPERATIONS)
	return list(COMMON_OPERATIONS)


def expected_for_operation(workload_name, workload, operation):
	expected = workload["expected"]
	if operation.startswith("node_result_"):
		node = operation[len("node_result_"):]
		return expected["nodes"][node]
	if workload_name == "composition":
		root_expected = dict(expected["root"])
		if "html_contains" not in root_expected:
			root_expected["html_contains"] = expected.get("html_contains", [])
		return root_expected
	return expected


def operation_doc_expected(workload_name, workload, operation):
	expected = expected_for_operation(workload_name, workload, operation)
	return expected


def parse_export_inspect_operation(operation):
	if not operation.startswith("node_result_"):
		return None
	return operation[len("node_result_"):]


def prepare_workdir(workload_name, workload, manifest, fixtures_root, workdir):
	template_rel = workload["template"]
	doc_name = workload["doc_name"]
	workdir.mkdir(parents=True, exist_ok=True)
	template_copy = workdir / doc_name
	shutil.copy2(fixtures_root / template_rel, template_copy)
	copied = {doc_name: template_rel}
	for source in workload["sources"]:
		rel = source["sqlite"]
		source_copy = workdir / Path(rel).name
		if source_copy.name in copied:
			raise ValidationError(f"work layout collision for {source_copy.name}")
		shutil.copy2(fixtures_root / rel, source_copy)
		copied[source_copy.name] = rel
	for name, rel in copied.items():
		want = manifest["files"][rel]["sha256"]
		actual = sha256_file(workdir / name)
		if actual != want:
			raise ValidationError(f"copied file {name} hash {actual} != manifest {want}")
	return doc_name, copied


def integrity_relpaths(workload_name, workload, manifest):
	paths = {workload["template"]}
	for source in workload["sources"]:
		paths.add(source["sqlite"])
	if workload_name == "composition":
		prefix = Path(workload["template"]).parent
		for rel in manifest["files"]:
			if Path(rel).parent == prefix and rel.endswith(".mad"):
				paths.add(rel)
	return sorted(paths)


def check_integrity(workload_name, workload, manifest, fixtures_root, workdir, copied, initial_work_hashes):
	checked_fixture = []
	for rel in integrity_relpaths(workload_name, workload, manifest):
		path = fixtures_root / rel
		want = manifest["files"][rel]["sha256"]
		if not path.exists():
			raise ValidationError(f"fixture input disappeared: {rel}")
		actual = sha256_file(path)
		if actual != want:
			raise ValidationError(f"fixture input changed: {rel} {actual} != {want}")
		checked_fixture.append(rel)
	for name, rel in copied.items():
		path = workdir / name
		if not path.exists():
			raise ValidationError(f"work copy disappeared: {name}")
		actual = sha256_file(path)
		if actual != initial_work_hashes[name]:
			raise ValidationError(f"work copy changed during run: {name}")
	return {
		"fixture_inputs_unchanged": True,
		"work_copies_unchanged": True,
		"fixture_inputs_checked": checked_fixture,
		"work_copies_checked": sorted(copied.keys()),
	}


def inspect_cache_stats(inspected, doc_path):
	cache = inspected.get("cache") or {}
	cache_path = cache.get("path")
	stats = {
		"available": cache.get("available"),
		"generation": cache.get("generation"),
		"rowCount": cache.get("rowCount"),
		"publishedAt": cache.get("publishedAt"),
		"path": cache_path,
		"parent_exists": False,
		"file_count": 0,
		"bytes": 0,
		"by_extension": {},
	}
	if not isinstance(cache_path, str) or not cache_path:
		return stats
	parent = Path(cache_path).parent
	stats["parent_path"] = str(parent)
	if not parent.is_dir():
		return stats
	stats["parent_exists"] = True
	by_extension = {}
	for entry in sorted(parent.iterdir()):
		if not entry.is_file():
			continue
		size = entry.stat().st_size
		extension = entry.suffix.lower() or "(none)"
		bucket = by_extension.setdefault(extension, {"files": 0, "bytes": 0})
		bucket["files"] += 1
		bucket["bytes"] += size
		stats["file_count"] += 1
		stats["bytes"] += size
	stats["by_extension"] = by_extension
	return stats


def make_metadata(manifest, manifest_path, manifest_sha, binary_specs):
	try:
		cpu_brand = subprocess.check_output(
			["sysctl", "-n", "machdep.cpu.brand_string"], stderr=subprocess.DEVNULL
		).decode("utf-8", "replace").strip()
	except Exception:
		cpu_brand = platform.processor() or platform.machine()
	return {
		"os": platform.platform(),
		"system": platform.system(),
		"os_release": platform.release(),
		"os_version": platform.version(),
		"mac_ver": platform.mac_ver()[0],
		"arch": platform.machine(),
		"processor": platform.processor(),
		"cpu": cpu_brand,
		"cpu_count": os.cpu_count(),
		"python": sys.version.split()[0],
		"fixture_manifest_path": str(manifest_path),
		"fixture_manifest_sha256": manifest_sha,
		"fixture_hashes": manifest["files"],
		"fixture_parameters": manifest.get("parameters"),
		"binaries": {
			spec["label"]: {
				"path": spec["path"],
				"sha256": spec["sha256"],
				"version": spec["version_json"],
			}
			for spec in binary_specs
		},
	}


def preflight_binary(label, mad_path, fixtures_root, manifest, work_root, run_id):
	mad = str(mad_path)
	home = work_root / run_id / f"preflight-{label}-home"
	home.mkdir(parents=True, exist_ok=True)
	env = make_base_env(home)
	version_proc = run_quick([mad, "version", "--json"], fixtures_root, env, timeout=120)
	if version_proc.returncode != 0:
		raise SystemExit(
			f"binary {label} version failed: {version_proc.stderr.decode('utf-8', 'replace')}"
		)
	version_json = json.loads(version_proc.stdout.decode("utf-8"))
	workdir = work_root / run_id / f"preflight-{label}"
	workdir.mkdir(parents=True, exist_ok=False)
	sales_root = fixtures_root / "sales"
	for name in ("sales.madql", "sales-bindings.json", "sales.sqlite3"):
		shutil.copy2(sales_root / name, workdir / name)
	trace_path = workdir / "positive.trace"
	trace_env = make_base_env(workdir / "home", {"MAD_CLI_TEST_TRACE": str(trace_path)})
	(workdir / "home").mkdir(exist_ok=True)
	positive_proc = run_quick(
		[mad, "run", "sales.madql", "--bindings", "sales-bindings.json", "--format", "csv"],
		workdir,
		trace_env,
		timeout=120,
	)
	if positive_proc.returncode != 0:
		raise SystemExit(
			f"positive-control run failed for {label}: {positive_proc.stderr.decode('utf-8', 'replace')}"
		)
	trace_lines = (
		trace_path.read_text(encoding="utf-8").splitlines() if trace_path.exists() else []
	)
	if "source-open\tsales" not in trace_lines:
		raise SystemExit(f"positive-control trace for {label} did not record source-open: {trace_lines}")
	refresh_trace = workdir / "refresh.trace"
	shutil.copy2(fixtures_root / manifest["workloads"]["sales"]["template"], workdir / "Sales.mad")
	refresh_env = make_base_env(workdir / "home", {"MAD_CLI_TEST_TRACE": str(refresh_trace)})
	refresh_proc = run_quick(
		[mad, "refresh", "Sales.mad", "--json"], workdir, refresh_env, timeout=120
	)
	if refresh_proc.returncode != 0:
		raise SystemExit(f"refresh trace observation failed for {label}")
	refresh_trace_lines = (
		refresh_trace.read_text(encoding="utf-8").splitlines() if refresh_trace.exists() else []
	)
	shutil.rmtree(workdir, ignore_errors=True)
	shutil.rmtree(home, ignore_errors=True)
	return {
		"version_json": version_json,
		"version_command": [mad, "version", "--json"],
		"positive_control": {
			"command": [
				mad, "run", "sales.madql", "--bindings", "sales-bindings.json",
				"--format", "csv",
			],
			"exit_code": positive_proc.returncode,
			"trace_lines": trace_lines,
			"observed_source_open": True,
		},
		"refresh_trace_observation": {
			"command": [mad, "refresh", "Sales.mad", "--json"],
			"exit_code": refresh_proc.returncode,
			"trace_lines": refresh_trace_lines,
			"trace_nonempty": bool(refresh_trace_lines),
		},
		"trace_note": (
			"MAD_CLI_TEST_TRACE records source-open for the live run/sources capture "
			"connection path in these builds; the refresh execution path emits no trace "
			"events, so the live run is the positive control and cached/offline "
			"operations are required to leave the trace empty."
		),
	}


def operation_command(mad, operation, workload_name, workload, doc_name, workdir):
	expected = expected_for_operation(workload_name, workload, operation)
	if operation in ("refresh_cold", "refresh_warm"):
		return [mad, "refresh", doc_name, "--json"], None
	if operation == "result_summary":
		return [mad, "result", doc_name, "--summary", "--json"], None
	if operation == "result_json":
		return [mad, "result", doc_name, "--json"], None
	if operation == "result_csv":
		return [mad, "result", doc_name, "--format", "csv"], None
	if operation.startswith("node_result_"):
		query_id = expected.get("query_id")
		if query_id is None:
			raise ValidationError(f"no query id for {operation}")
		return [mad, "result", doc_name, "--query", str(query_id), "--json"], None
	if operation in EXPORT_FORMATS:
		fmt = EXPORT_FORMATS[operation]
		artifact = workdir / f"artifact.{fmt}"
		return [
			mad, "export", doc_name, "--cached", "--format", fmt,
			"--deterministic", "--out", artifact.name, "--json",
		], artifact
	if operation == "inspect":
		return [mad, "inspect", doc_name, "--json"], None
	if operation == "validate":
		return [mad, "validate", doc_name, "--json"], None
	raise ValidationError(f"unknown operation {operation}")


def validate_timed_operation(
	operation, workload_name, workload, expected, workdir, stdout_path, artifact_path, env_base
):
	stdout_fp = fingerprint_file(stdout_path)
	artifact_fp = fingerprint_file(artifact_path) if artifact_path is not None else None
	observed = {}
	extra_validation = {}
	if operation in ("refresh_cold", "refresh_warm"):
		obj = load_json_file(stdout_path)
		refresh_obs = validate_refresh_object(obj, expected["row_count"])
		observed["refresh"] = refresh_obs
		post = validate_post_refresh(workload_name, workload, workdir, env_base)
		observed["post_refresh"] = post
		observed["row_count"] = expected["row_count"]
		observed["rows_sha256"] = post["root"]["rows_sha256"]
		observed["sums"] = post["root"]["sums"]
		observed["null_counts"] = post["root"]["null_counts"]
	elif operation == "result_summary":
		obj = load_json_file(stdout_path)
		summary_obs = validate_summary_object(obj, expected)
		observed.update(summary_obs)
		observed["row_count"] = summary_obs["row_count"]
	elif operation == "result_json" or operation.startswith("node_result_"):
		obj = load_json_file(stdout_path)
		result_obs = validate_result_json(obj, expected)
		observed.update(result_obs)
		observed["row_count"] = result_obs["row_count"]
	elif operation == "result_csv":
		csv_obs = validate_result_csv(stdout_path, expected)
		observed.update(csv_obs)
		observed["row_count"] = csv_obs["row_count"]
	elif operation in EXPORT_FORMATS:
		fmt = EXPORT_FORMATS[operation]
		envelope = load_json_file(stdout_path)
		envelope_obs = validate_export_envelope(envelope, fmt, artifact_path)
		observed["envelope"] = envelope_obs
		observed["format"] = fmt
		if fmt == "csv":
			rows_obs = validate_result_csv(artifact_path, expected)
			observed.update(rows_obs)
			observed["row_count"] = rows_obs["row_count"]
		elif fmt == "json":
			rows_obs = validate_export_json(artifact_path, expected)
			observed.update(rows_obs)
			observed["row_count"] = expected["row_count"]
		elif fmt == "html":
			html_obs = validate_export_html(artifact_path, expected)
			observed.update(html_obs)
		elif fmt == "pdf":
			pdf_obs = validate_export_pdf(artifact_path, expected, workload_name)
			observed.update(pdf_obs)
	elif operation == "inspect":
		obj = load_json_file(stdout_path)
		inspect_obs = validate_inspect_object(obj, workload_name, workload)
		observed["document"] = inspect_obs
		observed["inspect"] = inspect_obs
	elif operation == "validate":
		obj = load_json_file(stdout_path)
		observed["validate"] = validate_validate_object(obj)
	else:
		raise ValidationError(f"unsupported operation {operation}")
	return stdout_fp, artifact_fp, observed, extra_validation


def validate_post_refresh(workload_name, workload, workdir, env_base):
	if workload_name == "composition":
		nodes = {}
		for name in ("accounts", "payments", "invoices", "billing", "root"):
			node_expected = workload["expected"]["nodes"][name]
			proc = run_quick(
				[str(workload["_mad"]), "result", workload["doc_name"],
				 "--query", str(node_expected["query_id"]), "--json"],
				workdir,
				env_base,
				timeout=600,
			)
			if proc.returncode != 0:
				raise ValidationError(
					f"post-refresh node {name} result failed: {proc.stderr.decode('utf-8', 'replace')[:500]}"
				)
			result = json.loads(proc.stdout.decode("utf-8"))
			obs = validate_result_json(result, node_expected)
			nodes[name] = {
				"row_count": obs["row_count"],
				"rows_sha256": obs["rows_sha256"],
				"sums": obs["sums"],
				"null_counts": obs["null_counts"],
				"generation": obs["generation"],
			}
		return {"root": nodes["root"], "nodes": nodes}
	expected = workload["expected"]
	proc = run_quick(
		[str(workload["_mad"]), "result", workload["doc_name"], "--json"],
		workdir,
		env_base,
		timeout=600,
	)
	if proc.returncode != 0:
		raise ValidationError(
			f"post-refresh result failed: {proc.stderr.decode('utf-8', 'replace')[:500]}"
		)
	result = json.loads(proc.stdout.decode("utf-8"))
	obs = validate_result_json(result, expected)
	return {
		"root": {
			"row_count": obs["row_count"],
			"rows_sha256": obs["rows_sha256"],
			"sums": obs["sums"],
			"null_counts": obs["null_counts"],
			"generation": obs["generation"],
		}
	}


def strip_generation_fields(value):
	if isinstance(value, dict):
		return {
			key: strip_generation_fields(item)
			for key, item in value.items()
			if key not in ("generation", "publishedAt")
		}
	if isinstance(value, list):
		return [strip_generation_fields(item) for item in value]
	return value


def validation_signature(observed):
	keys = (
		"row_count", "rows_sha256", "sums", "null_counts", "columns", "format",
		"markers_checked", "markers_missing", "header", "has_eof", "valid",
		"diagnostics", "warnings", "type", "elements", "sections", "rootQuery",
		"queries", "store", "post_refresh", "summary", "query", "pdf_content",
	)
	signature = {}
	for key in keys:
		if key in observed:
			if key == "post_refresh":
				signature[key] = strip_generation_fields(observed[key])
			else:
				signature[key] = observed[key]
	if "inspect" in observed:
		signature["inspect"] = observed["inspect"]
	return signature


def build_schedule(labels, runs):
	if len(labels) == 1:
		return [(labels[0], index, {"block": index, "pattern": "single"}) for index in range(runs)]
	if len(labels) != 2:
		raise SystemExit("paired A/B scheduling supports at most two --mad binaries")
	first, second = labels
	remaining = {first: runs, second: runs}
	sequence = []
	block = 0
	while remaining[first] > 0 or remaining[second] > 0:
		order = [first, second] if block % 2 == 0 else [second, first]
		pattern = [order[0], order[1], order[1], order[0]]
		for position, label in enumerate(pattern):
			if remaining[label] > 0:
				sequence.append(
					(label, runs - remaining[label], {
						"block": block,
						"block_position": position,
						"pattern": "ABBA" if block % 2 == 0 else "BAAB",
						"block_order": "ABBA" if block % 2 == 0 else "BAAB",
						"labels": [first, second],
					})
				)
				remaining[label] -= 1
		block += 1
	return sequence


def numeric_stats(values):
	values = list(values)
	if not values:
		return {"count": 0, "min": None, "max": None, "median": None, "mad": None, "mean": None}
	median = statistics.median(values)
	deviations = [abs(value - median) for value in values]
	return {
		"count": len(values),
		"min": min(values),
		"max": max(values),
		"median": median,
		"mad": statistics.median(deviations),
		"mean": statistics.fmean(values),
	}


def sample_expected_view(workload_name, workload, operation):
	expected = expected_for_operation(workload_name, workload, operation)
	view = {
		"logical_columns": expected.get("logical_columns"),
		"logical_types": expected.get("logical_types"),
		"row_count": expected.get("row_count"),
		"rows_sha256": expected.get("rows_sha256"),
		"sum_rules": expected.get("sum_rules"),
		"null_counts": expected.get("null_counts"),
		"columns": expected.get("columns"),
		"samples": expected.get("samples"),
		"total": expected.get("total"),
		"sort_mode": expected.get("sort_mode"),
		"html_contains": expected.get("html_contains", []),
	}
	if workload_name == "composition":
		view["parameters"] = workload["expected"].get("parameters")
		view["sums"] = workload["expected"].get("sums")
		view["query_ids"] = workload["expected"].get("query_ids")
	if "document" in expected:
		view["document"] = expected.get("document")
		view["archive"] = expected.get("archive")
	if "group_totals" in expected:
		view["group_totals"] = expected.get("group_totals")
		view["group_counts"] = expected.get("group_counts")
	if "pdf" in expected:
		view["pdf"] = expected.get("pdf")
	return view


class BenchmarkRunner:
	def __init__(self, args, manifest, manifest_path, fixtures_root, binary_specs, metadata, work_root, raw_handle):
		self.args = args
		self.manifest = manifest
		self.manifest_path = manifest_path
		self.fixtures_root = fixtures_root
		self.binary_specs = binary_specs
		self.metadata = metadata
		self.work_root = work_root
		self.raw_handle = raw_handle
		self.run_id = uuid.uuid4().hex
		self.sample_counter = 0
		self.samples = []
		self.failures = []
		self.skipped = []
		self.run_root = work_root / self.run_id
		self.run_root.mkdir(parents=True, exist_ok=True)

	def write_raw(self, sample):
		self.raw_handle.write(
			json.dumps(sample, sort_keys=True, ensure_ascii=False, allow_nan=False) + "\n"
		)
		self.raw_handle.flush()

	def execute_sample(self, workload_name, workload, operation, binary, phase, run_index, schedule_info):
		self.sample_counter += 1
		workdir = self.run_root / (
			f"{self.sample_counter:04d}-{binary['label']}-{workload_name}-{operation}-{phase}-{run_index}"
		)
		if workdir.exists():
			raise SystemExit(f"work directory already exists: {workdir}")
		workdir.mkdir(parents=True)
		home = workdir / "home"
		home.mkdir()
		env_base = make_base_env(home)
		workload_with_mad = dict(workload)
		workload_with_mad["_mad"] = binary["path"]
		workload_with_mad["doc_name"] = workload["doc_name"]
		expected = expected_for_operation(workload_name, workload, operation)
		document_expected = expected_for_operation(workload_name, workload, "result_json")
		document_row_count = document_expected["row_count"]
		expected_row_count = expected["row_count"]
		doc_name = workload["doc_name"]
		doc_name, copied = prepare_workdir(
			workload_name, workload, self.manifest, self.fixtures_root, workdir
		)
		initial_work_hashes = {
			name: self.manifest["files"][rel]["sha256"] for name, rel in copied.items()
		}
		sample = {
			"sample_id": f"{self.run_id}-{self.sample_counter:04d}",
			"run_id": self.run_id,
			"phase": phase,
			"workload": workload_name,
			"operation": operation,
			"run_index": run_index,
			"schedule": schedule_info,
			"timestamp_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
			"binary": {
				"label": binary["label"],
				"path": binary["path"],
				"sha256": binary["sha256"],
				"version": binary["version_json"],
			},
			"metadata": self.metadata,
		}
		setup_observation = None
		try:
			if operation != "refresh_cold":
				setup_stdout = workdir / "setup.stdout"
				setup_stderr = workdir / "setup.stderr"
				setup_timing = measure_child(
					[binary["path"], "refresh", doc_name, "--json"],
					workdir,
					env_base,
					setup_stdout,
					setup_stderr,
				)
				if setup_timing["exit_code"] != 0:
					raise ValidationError(
						f"setup refresh failed ({setup_timing['exit_code']}): "
						f"{setup_stderr.read_bytes()[:500]!r}"
					)
				setup_obj = load_json_file(setup_stdout)
				setup_obs = validate_refresh_object(setup_obj, document_row_count)
				setup_observation = {
					"command": [binary["path"], "refresh", doc_name, "--json"],
					"refresh": setup_obs,
					"timing_ns": setup_timing["wall_ns"],
				}
			argv, artifact_path = operation_command(
				binary["path"], operation, workload_name, workload, doc_name, workdir
			)
			trace_path = None
			timed_env = dict(env_base)
			if operation in TRACE_EMPTY_OPERATIONS:
				trace_path = workdir / "cached.trace"
				trace_path.write_bytes(b"")
				timed_env["MAD_CLI_TEST_TRACE"] = str(trace_path)
			stdout_path = workdir / "stdout.bin"
			stderr_path = workdir / "stderr.bin"
			timing = measure_child(argv, workdir, timed_env, stdout_path, stderr_path)
			if timing["exit_code"] != 0:
				raise ValidationError(
					f"timed command exited {timing['exit_code']}: "
					f"stdout={stdout_path.read_bytes()[:500]!r} "
					f"stderr={stderr_path.read_bytes()[:500]!r}"
				)
			stdout_fp, artifact_fp, observed, _ = validate_timed_operation(
				operation, workload_name, workload_with_mad, expected, workdir,
				stdout_path, artifact_path, env_base
			)
			trace_validation = {"enabled": trace_path is not None}
			if trace_path is not None:
				trace_fp = fingerprint_file(trace_path)
				if not trace_fp["exists"] or trace_fp["bytes"] != 0:
					raise ValidationError(
						f"cached/offline operation wrote trace events: "
						f"{trace_path.read_text(encoding='utf-8', errors='replace')[:500]!r}"
					)
				trace_validation["cached_trace_empty"] = True
				trace_validation["trace_bytes"] = trace_fp["bytes"]
			integrity = check_integrity(
				workload_name, workload, self.manifest, self.fixtures_root,
				workdir, copied, initial_work_hashes
			)
			if operation == "inspect":
				inspected = load_json_file(stdout_path)
			else:
				proc = run_quick(
					[binary["path"], "inspect", doc_name, "--json"],
					workdir,
					env_base,
					timeout=600,
				)
				if proc.returncode != 0:
					raise ValidationError(
						f"cache inspect failed: {proc.stderr.decode('utf-8', 'replace')[:500]}"
					)
				inspected = json.loads(proc.stdout.decode("utf-8"))
				if workload_name == "composition":
					validate_inspect_object(inspected, workload_name, workload)
			cache_stats = inspect_cache_stats(inspected, workdir / doc_name)
			stderr_fp = fingerprint_file(stderr_path)
			artifact_public = None
			if artifact_fp is not None:
				artifact_public = {
					"name": artifact_path.name,
					"exists": artifact_fp["exists"],
					"readable": artifact_fp["readable"],
					"bytes": artifact_fp["bytes"],
					"sha256": artifact_fp["sha256"],
				}
			refresh_observation = observed.get("refresh")
			sample.update({
				"setup": setup_observation,
				"command": {
					"argv": [str(arg) for arg in argv],
					"command_line": shlex.join([str(arg) for arg in argv]),
					"cwd": str(workdir),
					"env_overrides": {
						"LLVM_PROFILE_FILE": "/dev/null",
						"CFFIXED_USER_HOME": "<workdir>/home",
						"MAD_LOCALE": "en",
						"NO_COLOR": "1",
						**({"MAD_CLI_TEST_TRACE": "<workdir>/cached.trace"}
						   if trace_path is not None else {}),
					},
					"artifact_path": str(artifact_path) if artifact_path is not None else None,
				},
				"expected": sample_expected_view(workload_name, workload, operation),
				"observed": observed,
				"validation": {
					"ok": True,
					"trace": trace_validation,
					"integrity": integrity,
					"expected_rows_digest": expected.get("rows_sha256"),
					"expected_row_count": expected_row_count,
				},
				"timing": timing,
				"sizes": {
					"stdout": stdout_fp,
					"stderr": stderr_fp,
					"artifact": artifact_public,
				},
				"cache": cache_stats,
				"refresh": refresh_observation,
				"validation_signature": validation_signature(observed),
			})
			if phase == "measured":
				self.samples.append(sample)
			self.write_raw(sample)
			return sample
		except Exception as error:
			failure = dict(sample)
			failure.update({
				"phase": phase,
				"validation": {
					"ok": False,
					"error": str(error),
				},
				"setup": setup_observation,
			})
			self.failures.append(failure)
			self.write_raw(failure)
			failure["workdir_kept"] = str(workdir) if self.args.keep_workdirs else None
			raise
		finally:
			if self.args.keep_workdirs:
				pass
			elif workdir.exists():
				shutil.rmtree(workdir, ignore_errors=True)

	def run(self):
		selected_workloads = [
			name for name in WORKLOAD_ORDER
			if name in self.args.workload_set and name in self.manifest["workloads"]
		]
		for name in self.args.workload_set:
			if name not in self.manifest["workloads"]:
				raise SystemExit(f"unknown workload: {name}")
		binaries = {spec["label"]: spec for spec in self.binary_specs}
		labels = list(binaries.keys())
		for workload_name in selected_workloads:
			workload = self.manifest["workloads"][workload_name]
			operations = workload_operations(workload_name)
			for operation in operations:
				if self.args.operation_set is not None and operation not in self.args.operation_set:
					continue
				expected = expected_for_operation(workload_name, workload, operation)
				runs = self.args.runs if self.args.runs is not None else workload["default_runs"]
				warmup = self.args.warmup
				cell_label = f"{workload_name}/{operation}"
				print(
					f"[cell] {cell_label} runs={runs} warmup={warmup} binaries={','.join(labels)}",
					file=sys.stderr,
					flush=True,
				)
				for warm_index in range(warmup):
					for label in labels:
						binary = binaries[label]
						sample = self.execute_sample(
							workload_name, workload, operation, binary, "warmup", warm_index,
							{"block": None, "pattern": "warmup", "labels": labels},
						)
						print(
							f"  warmup {label} {cell_label} wall_ms="
							f"{sample['timing']['wall_ns'] / 1e6:.1f} rss_mb="
							f"{sample['timing']['maxrss_bytes'] / (1024 * 1024):.1f}",
							file=sys.stderr,
							flush=True,
						)
				schedule = build_schedule(labels, runs)
				for label, run_index, schedule_info in schedule:
					binary = binaries[label]
					sample = self.execute_sample(
						workload_name, workload, operation, binary, "measured",
						run_index, schedule_info,
					)
					print(
						f"  measured {label}#{run_index} {cell_label} wall_ms="
						f"{sample['timing']['wall_ns'] / 1e6:.1f} rss_mb="
						f"{sample['timing']['maxrss_bytes'] / (1024 * 1024):.1f} "
						f"sig={sample['validation_signature'].get('rows_sha256', '')[:12]}",
						file=sys.stderr,
						flush=True,
					)
			if self.args.operation_set is not None:
				supported = set(operations)
				for requested in sorted(self.args.operation_set - supported):
					entry = {"workload": workload_name, "operation": requested, "reason": "not defined for workload"}
					if entry not in self.skipped:
						self.skipped.append(entry)
		if self.args.operation_set is not None:
			all_operations = set()
			for name in selected_workloads:
				all_operations.update(workload_operations(name))
			for requested in sorted(self.args.operation_set - all_operations):
				self.skipped.append({"workload": "*", "operation": requested, "reason": "unknown operation"})
		return self.build_summary()

	def build_summary(self):
		cells = []
		grouped = {}
		for sample in self.samples:
			key = (sample["workload"], sample["operation"], sample["binary"]["label"])
			grouped.setdefault(key, []).append(sample)
		cell_keys = []
		seen = set()
		for sample in self.samples:
			key = (sample["workload"], sample["operation"])
			if key not in seen:
				seen.add(key)
				cell_keys.append(key)
		labels = [spec["label"] for spec in self.binary_specs]
		differences = []
		determinism_failures = []
		for workload_name, operation in cell_keys:
			cell = {
				"workload": workload_name,
				"operation": operation,
				"binaries": {},
			}
			for label in labels:
				samples = grouped.get((workload_name, operation, label), [])
				if not samples:
					continue
				wall_ns = [s["timing"]["wall_ns"] for s in samples]
				cpu_user_ns = [s["timing"]["cpu_user_ns"] for s in samples]
				cpu_sys_ns = [s["timing"]["cpu_sys_ns"] for s in samples]
				cpu_total_ns = [s["timing"]["cpu_total_ns"] for s in samples]
				maxrss_bytes = [s["timing"]["maxrss_bytes"] for s in samples]
				artifact_shas = sorted({
					s["sizes"]["artifact"]["sha256"]
					for s in samples
					if s["sizes"]["artifact"] and s["sizes"]["artifact"]["sha256"]
				})
				stdout_shas = sorted({s["sizes"]["stdout"]["sha256"] for s in samples if s["sizes"]["stdout"]["sha256"]})
				artifact_bytes = [s["sizes"]["artifact"]["bytes"] for s in samples if s["sizes"]["artifact"]]
				stdout_bytes = [s["sizes"]["stdout"]["bytes"] for s in samples if s["sizes"]["stdout"]["bytes"] is not None]
				refresh_elapsed = [
					s["refresh"]["elapsed"] for s in samples
					if isinstance(s.get("refresh"), dict) and isinstance(s["refresh"].get("elapsed"), (int, float))
				]
				raw_records = []
				for sample in samples:
					raw_records.append({
						"run_index": sample["run_index"],
						"sample_id": sample["sample_id"],
						"wall_ns": sample["timing"]["wall_ns"],
						"cpu_user_ns": sample["timing"]["cpu_user_ns"],
						"cpu_sys_ns": sample["timing"]["cpu_sys_ns"],
						"cpu_total_ns": sample["timing"]["cpu_total_ns"],
						"maxrss_bytes": sample["timing"]["maxrss_bytes"],
						"stdout_bytes": sample["sizes"]["stdout"]["bytes"],
						"stdout_sha256": sample["sizes"]["stdout"]["sha256"],
						"artifact_bytes": sample["sizes"]["artifact"]["bytes"] if sample["sizes"]["artifact"] else None,
						"artifact_sha256": sample["sizes"]["artifact"]["sha256"] if sample["sizes"]["artifact"] else None,
						"refresh_elapsed": sample["refresh"]["elapsed"] if isinstance(sample.get("refresh"), dict) else None,
						"refresh_generation": sample["refresh"]["generation"] if isinstance(sample.get("refresh"), dict) else None,
						"cache_files": sample["cache"]["file_count"],
						"cache_bytes": sample["cache"]["bytes"],
					})
				stats = {
					"wall_ns": numeric_stats(wall_ns),
					"wall_ms": numeric_stats([value / 1e6 for value in wall_ns]),
					"cpu_user_ns": numeric_stats(cpu_user_ns),
					"cpu_sys_ns": numeric_stats(cpu_sys_ns),
					"cpu_total_ns": numeric_stats(cpu_total_ns),
					"maxrss_bytes": numeric_stats(maxrss_bytes),
					"maxrss_mb": numeric_stats([value / (1024 * 1024) for value in maxrss_bytes]),
					"stdout_bytes": numeric_stats(stdout_bytes) if stdout_bytes else None,
					"artifact_bytes": numeric_stats(artifact_bytes) if artifact_bytes else None,
					"refresh_attempt_elapsed_s": numeric_stats(refresh_elapsed) if refresh_elapsed else None,
				}
				if operation in DETERMINISTIC_ARTIFACT_OPERATIONS:
					if len(artifact_shas) != 1:
						determinism_failures.append({
							"workload": workload_name, "operation": operation,
							"binary": label, "kind": "artifact",
							"sha256_values": artifact_shas,
						})
				if operation in DETERMINISTIC_STDOUT_OPERATIONS:
					if len(stdout_shas) != 1:
						determinism_failures.append({
							"workload": workload_name, "operation": operation,
							"binary": label, "kind": "stdout",
							"sha256_values": stdout_shas,
						})
				signatures = sorted({
					json.dumps(sample["validation_signature"], sort_keys=True, ensure_ascii=False)
					for sample in samples
				})
				cell["binaries"][label] = {
					"count": len(samples),
					"stats": stats,
					"artifact_sha256_values": artifact_shas,
					"stdout_sha256_values": stdout_shas,
					"validation_signatures": signatures,
					"all_validation_ok": all(s["validation"]["ok"] for s in samples),
					"raw_samples": raw_records,
				}
			if len(labels) == 2:
				first, second = labels
				if first in cell["binaries"] and second in cell["binaries"]:
					a = cell["binaries"][first]
					b = cell["binaries"][second]
					first_median = a["stats"]["wall_ns"]["median"]
					second_median = b["stats"]["wall_ns"]["median"]
					cell["paired"] = {
						"a": first,
						"b": second,
						"a_median_wall_ns": first_median,
						"b_median_wall_ns": second_median,
						"b_over_a": (second_median / first_median) if first_median else None,
						"a_over_b": (first_median / second_median) if second_median else None,
						"signatures_equal": a["validation_signatures"] == b["validation_signatures"],
						"stdout_sha256_equal": a["stdout_sha256_values"] == b["stdout_sha256_values"],
						"artifact_sha256_equal": a["artifact_sha256_values"] == b["artifact_sha256_values"],
					}
					if not cell["paired"]["signatures_equal"]:
						differences.append({
							"workload": workload_name, "operation": operation,
							"kind": "validation_signature",
							"a": first, "b": second,
							"a_values": a["validation_signatures"],
							"b_values": b["validation_signatures"],
						})
					if operation in DETERMINISTIC_ARTIFACT_OPERATIONS and not cell["paired"]["artifact_sha256_equal"]:
						differences.append({
							"workload": workload_name, "operation": operation,
							"kind": "artifact_sha256",
							"a": first, "b": second,
							"a_values": a["artifact_sha256_values"],
							"b_values": b["artifact_sha256_values"],
						})
					if operation in DETERMINISTIC_STDOUT_OPERATIONS and not cell["paired"]["stdout_sha256_equal"]:
						differences.append({
							"workload": workload_name, "operation": operation,
							"kind": "stdout_sha256",
							"a": first, "b": second,
							"a_values": a["stdout_sha256_values"],
							"b_values": b["stdout_sha256_values"],
						})
			cells.append(cell)
		fixture_workloads = {}
		for name, workload in self.manifest["workloads"].items():
			fixture_workloads[name] = {
				"category": workload["category"],
				"default_runs": workload["default_runs"],
				"template": workload["template"],
				"template_bytes": self.manifest["files"][workload["template"]]["bytes"],
				"template_sha256": self.manifest["files"][workload["template"]]["sha256"],
				"row_count": expected_for_operation(
					name, workload, "result_summary" if name != "composition" else "result_summary"
				)["row_count"],
			}
			if name == "archive":
				fixture_workloads[name]["archive"] = workload["expected"].get("archive")
			if name == "composition":
				fixture_workloads[name]["composition"] = {
					"parameters": workload["expected"].get("parameters"),
					"sums": workload["expected"].get("sums"),
					"query_ids": workload["expected"].get("query_ids"),
				}
			if name == "grouped":
				fixture_workloads[name]["group_totals"] = workload["expected"].get("group_totals")
		return {
			"summary_version": 1,
			"run_id": self.run_id,
			"generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
			"args": {
				"mad": [spec["label"] + "=" + spec["path"] for spec in self.binary_specs],
				"fixtures": str(self.fixtures_root),
				"fixture_manifest": str(self.manifest_path),
				"out": str(self.args.out),
				"runs": self.args.runs,
				"warmup": self.args.warmup,
				"workloads": sorted(self.args.workload_set),
				"operations": sorted(self.args.operation_set) if self.args.operation_set else None,
			},
			"metadata": self.metadata,
			"environment": {
				"platform": platform.platform(),
				"os": platform.system(),
				"arch": platform.machine(),
				"cpu": self.metadata.get("cpu"),
				"python": sys.version.split()[0],
			},
			"fixtures": {
				"manifest_path": str(self.manifest_path),
				"manifest_sha256": self.metadata["fixture_manifest_sha256"],
				"files": self.manifest["files"],
				"parameters": self.manifest.get("parameters"),
				"workloads": fixture_workloads,
			},
			"binaries": [
				{
					"label": spec["label"],
					"path": spec["path"],
					"sha256": spec["sha256"],
					"version_json": spec["version_json"],
					"preflight": spec.get("preflight"),
				}
				for spec in self.binary_specs
			],
			"runner": {
				"runs_policy": "auto" if self.args.runs is None else self.args.runs,
				"default_runs_per_workload": {
					name: workload["default_runs"]
					for name, workload in self.manifest["workloads"].items()
				},
				"warmup_per_cell_and_binary": self.args.warmup,
				"paired_order": "ABBA blocks, alternating block direction BAAB",
				"timing_method": "perf_counter_ns around subprocess.Popen + os.wait4 rusage",
				"maxrss_units": "bytes (macOS ru_maxrss is bytes; Linux normalized from KiB)",
				"fixture_copy_policy": "fresh document and source copy plus fresh CFFIXED_USER_HOME per sample",
				"trace_policy": "positive control via mad run source-open; cached/offline ops must leave MAD_CLI_TEST_TRACE empty",
				"sample_filtering": "warmup samples are in samples.jsonl and excluded from summary statistics",
			},
			"cells": cells,
			"skipped": self.skipped,
			"determinism_failures": determinism_failures,
			"cross_binary_differences": differences,
			"failures": [
				{
					"sample_id": failure.get("sample_id"),
					"workload": failure.get("workload"),
					"operation": failure.get("operation"),
					"binary": (failure.get("binary") or {}).get("label"),
					"phase": failure.get("phase"),
					"error": failure.get("validation", {}).get("error"),
				}
				for failure in self.failures
			],
		}


def parse_mad_specs(entries):
	specs = []
	seen = set()
	for entry in entries:
		if "=" in entry:
			label, path = entry.split("=", 1)
		else:
			path = entry
			label = Path(path).parent.name
			if "head" in label:
				label = "head"
			elif "pre232" in label:
				label = "pre232"
			else:
				label = Path(path).stem
		if not label or "/" in label:
			raise SystemExit(f"invalid --mad label in {entry!r}")
		if label in seen:
			raise SystemExit(f"duplicate --mad label: {label}")
		path_obj = Path(path).expanduser()
		if not path_obj.exists() or not os.access(path_obj, os.X_OK):
			raise SystemExit(f"CLI binary is not executable: {path_obj}")
		seen.add(label)
		specs.append({"label": label, "path": str(path_obj)})
	if not specs:
		raise SystemExit("at least one --mad label=PATH is required")
	if len(specs) > 2:
		raise SystemExit("at most two --mad binaries are supported for A/B pairing")
	return specs


def parse_name_set(values):
	if not values:
		return None
	names = set()
	for value in values:
		for part in value.split(","):
			part = part.strip()
			if part:
				names.add(part)
	return names or None


def verify_fixture_manifest(fixtures_root, manifest):
	for relative, info in manifest["files"].items():
		path = fixtures_root / relative
		if not path.is_file():
			raise SystemExit(f"fixture file missing: {relative}")
		actual_bytes = path.stat().st_size
		if actual_bytes != info["bytes"]:
			raise SystemExit(
				f"fixture file size changed: {relative} {actual_bytes} != {info['bytes']}"
			)
		actual_sha = sha256_file(path)
		if actual_sha != info["sha256"]:
			raise SystemExit(
				f"fixture file hash changed: {relative} {actual_sha} != {info['sha256']}"
			)


def main():
	parser = argparse.ArgumentParser(description="Run MAD CLI benchmarks on deterministic fixtures.")
	parser.add_argument(
		"--mad", action="append", required=True,
		help="LABEL=/path/to/mad (repeat twice for paired A/B runs)",
	)
	parser.add_argument("--fixtures", default="/tmp/mad-bench/fixtures", help="Fixture directory")
	parser.add_argument("--out", default="/tmp/mad-bench/results", help="Results directory")
	parser.add_argument(
		"--work-root", default=None,
		help="Scratch work root (default: <out>/../work)",
	)
	parser.add_argument(
		"--runs", default=None,
		help="Measured runs per binary per cell; omit for per-workload defaults (5 small, 3-4 large)",
	)
	parser.add_argument("--warmup", type=int, default=1, help="Warm-up samples per cell and binary")
	parser.add_argument("--workloads", action="append", default=None, help="Comma-separated workload filter")
	parser.add_argument("--operations", action="append", default=None, help="Comma-separated operation filter")
	parser.add_argument("--keep-workdirs", action="store_true", help="Keep per-sample work directories")
	parser.add_argument("--append", action="store_true", help="Append to existing samples.jsonl")
	args = parser.parse_args()

	args.runs = None if args.runs is None else int(args.runs)
	if args.runs is not None and args.runs < 1:
		raise SystemExit("--runs must be positive")
	if args.warmup < 0:
		raise SystemExit("--warmup must not be negative")
	fixtures_root = Path(args.fixtures).expanduser().resolve()
	manifest_path = fixtures_root / "fixture_manifest.json"
	if not manifest_path.is_file():
		raise SystemExit(f"fixture manifest not found: {manifest_path}")
	manifest_sha = sha256_file(manifest_path)
	manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
	if manifest.get("manifest_version") != 1:
		raise SystemExit("unsupported fixture manifest version")
	verify_fixture_manifest(fixtures_root, manifest)
	args.workload_set = parse_name_set(args.workloads) or set(WORKLOAD_ORDER)
	args.operation_set = parse_name_set(args.operations)
	out = Path(args.out).expanduser().resolve()
	out.mkdir(parents=True, exist_ok=True)
	work_root = (
		Path(args.work_root).expanduser().resolve()
		if args.work_root else out.parent / "work"
	)
	work_root.mkdir(parents=True, exist_ok=True)
	mad_specs = parse_mad_specs(args.mad)
	for spec in mad_specs:
		spec["sha256"] = sha256_file(spec["path"])
	run_preflight_id = uuid.uuid4().hex
	for spec in mad_specs:
		preflight = preflight_binary(
			spec["label"], spec["path"], fixtures_root, manifest, work_root, run_preflight_id
		)
		spec["version_json"] = preflight["version_json"]
		spec["preflight"] = preflight
	preflight_root = work_root / run_preflight_id
	if preflight_root.exists():
		shutil.rmtree(preflight_root, ignore_errors=True)
	metadata = make_metadata(manifest, manifest_path, manifest_sha, mad_specs)
	raw_path = out / "samples.jsonl"
	raw_mode = "a" if args.append else "w"
	with open(raw_path, raw_mode, encoding="utf-8") as raw_handle:
		runner = BenchmarkRunner(
			args, manifest, manifest_path, fixtures_root, mad_specs, metadata, work_root, raw_handle
		)
		try:
			summary = runner.run()
		except ValidationError as error:
			print(f"VALIDATION FAILURE: {error}", file=sys.stderr)
			traceback.print_exc()
			summary = runner.build_summary()
			summary["aborted"] = True
			summary["abort_error"] = str(error)
			summary["failures"] = [
				{
					"sample_id": failure.get("sample_id"),
					"workload": failure.get("workload"),
					"operation": failure.get("operation"),
					"binary": (failure.get("binary") or {}).get("label"),
					"phase": failure.get("phase"),
					"error": failure.get("validation", {}).get("error"),
				}
				for failure in runner.failures
			]
			summary_path = out / "summary.json"
			summary_path.write_text(
				json.dumps(summary, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
				encoding="utf-8",
			)
			print(f"raw samples: {raw_path}", file=sys.stderr)
			print(f"summary: {summary_path} (aborted)", file=sys.stderr)
			return 1
		except Exception as error:
			print(f"BENCHMARK FAILURE: {error}", file=sys.stderr)
			traceback.print_exc()
			summary = runner.build_summary()
			summary["aborted"] = True
			summary["abort_error"] = repr(error)
			summary_path = out / "summary.json"
			summary_path.write_text(
				json.dumps(summary, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
				encoding="utf-8",
			)
			return 1
	summary_path = out / "summary.json"
	summary_path.write_text(
		json.dumps(summary, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
		encoding="utf-8",
	)
	if summary.get("determinism_failures"):
		print(
			f"DETERMINISM FAILURE: {len(summary['determinism_failures'])} cells had non-deterministic outputs",
			file=sys.stderr,
		)
		for failure in summary["determinism_failures"]:
			print(
				f"  {failure['workload']}/{failure['operation']} {failure['binary']} "
				f"{failure['kind']}: {failure['sha256_values']}",
				file=sys.stderr,
			)
		print(f"raw samples: {raw_path}", file=sys.stderr)
		print(f"summary: {summary_path}", file=sys.stderr)
		return 1
	print(f"raw samples: {raw_path}", file=sys.stderr)
	print(f"summary: {summary_path}", file=sys.stderr)
	if summary.get("cross_binary_differences"):
		print(
			f"cross-binary differences noted: {len(summary['cross_binary_differences'])}",
			file=sys.stderr,
		)
	return 0


if __name__ == "__main__":
	sys.exit(main())
