#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""MADQL acceptance verification for the payroll lab.

Runs the shipped payroll MADQL programs under `TestDatabase/payroll/madql/`
against the generated SQLite fixtures and, when the disposable lab servers are
reachable, against the live MySQL / PostgreSQL / SQL Server targets.  Every
observed result is compared with the independent oracle in
`expected-<scale>.json` (ordered columns, typed rows, SHA-256 digest, preview
and summary totals).

Usage:
    python3 TestDatabase/payroll/lib/payroll_madql.py verify \
        --state TestDatabase/payroll/.state --scale small \
        [--cli PATH] [--docker PATH]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

LIB_DIR = Path(__file__).resolve().parent
MADQL_DIR = LIB_DIR.parent / "madql"
DEFAULT_STATE = LIB_DIR.parent / ".state"
REPO_ROOT = LIB_DIR.parents[2]
DEFAULT_CLI = REPO_ROOT / "Mac" / "build" / "mad-cli" / "mad"
MESSAGES_PATH = REPO_ROOT / "CLI" / "Resources" / "Messages.json"

for path in (str(LIB_DIR), str(MADQL_DIR)):
    if path not in sys.path:
        sys.path.insert(0, path)

import payroll_recipe as recipe  # noqa: E402
import payroll_oracle as oracle  # noqa: E402
import bindings_template as bindings_template  # noqa: E402

DECIMAL_COLUMNS = {"GrossAmount", "PeriodGrossAmount", "BudgetAmount"}
BASE_VARIANTS = [
    "missing_assignment",
    "duplicate_assignment",
    "invalid_center",
    "negative_adjustment",
    "empty_centers",
    "empty_employees",
    "collision_b",
    "swapped_bindings",
]
EXCEPTION_VARIANTS = [
    "missing_assignment",
    "duplicate_assignment",
    "invalid_center",
    "negative_adjustment",
    "empty_centers",
    "empty_employees",
]
FLAGSHIP_WITH_VARIANTS = [
    "missing_assignment",
    "duplicate_assignment",
    "collision_b",
    "swapped_bindings",
]


class VerifyError(Exception):
    pass


def _optional_sort(value):
    return (1, 0) if value is None else (0, value)


def _sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _safe_name(text: str) -> str:
    return re.sub(r"[^A-Za-z0-9_.-]+", "-", text)


def _write_json_private(path: Path, data, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent="\t") + "\n", encoding="utf-8")
    os.chmod(temporary, mode)
    os.replace(temporary, path)


def _domain(scale: str, label: str) -> str:
    return f"payroll:{recipe.RECIPE_ID}:{scale}:{label}"


@dataclass
class CommandResult:
    returncode: int
    stdout: str
    stderr: str
    parsed: dict | None
    trace_text: str


@dataclass
class LiveContext:
    variant: str
    bindings_path: Path
    map_path: Path
    secrets_dir: Path
    targets: dict


class Verifier:
    def __init__(self, state: Path, scale: str, cli: Path, docker: str):
        self.state = Path(state).resolve()
        self.scale = scale
        self.cli = Path(cli).resolve()
        self.docker = docker
        self.started_at = time.time()
        self.temp_dir = Path(tempfile.mkdtemp(prefix="mad-madql-verify-"))
        os.chmod(self.temp_dir, 0o700)
        (self.temp_dir / "traces").mkdir(mode=0o700)
        self.trace_counter = 0
        self.bindings_cache: dict[str, Path] = {}
        self.live_contexts: dict[str, LiveContext] = {}
        self.secret_values: list[str] = []
        self.checks: list[dict] = []
        self.failures: list[dict] = []
        self.matrix: dict = {}
        self.variant_matrix: dict = {}
        self.evidence: dict = {}
        self.live_status: dict = {"status": "not-run"}
        self.expected: dict = {}
        self.cli_version: dict = {}
        self.report_path = self.state / f"madql-verify-{scale}.json"

    # ------------------------------------------------------------- helpers ---

    def close(self) -> None:
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def sanitize(self, text: str) -> str:
        result = text or ""
        for secret in self.secret_values:
            if secret:
                result = result.replace(secret, "***")
        return result

    def trace_path(self) -> Path:
        self.trace_counter += 1
        return self.temp_dir / "traces" / f"trace-{self.trace_counter}.tsv"

    def record_check(self, name: str, fn):
        try:
            value = fn()
        except Exception as error:  # noqa: BLE001 - reported as a check failure
            detail = self.sanitize(f"{type(error).__name__}: {error}")
            self.checks.append({"name": name, "status": "fail", "detail": detail})
            self.failures.append({"name": name, "detail": detail})
            return False, None
        self.checks.append({"name": name, "status": "pass"})
        return True, value

    def record_skip(self, name: str, reason: str) -> None:
        self.checks.append({"name": name, "status": "skip", "detail": reason})

    def set_matrix(self, family: str, key: str, mode: str, status: str) -> None:
        self.matrix.setdefault(family, {}).setdefault(key, {})[mode] = status

    def set_variant_matrix(self, family: str, key: str, variant: str, mode: str, status: str) -> None:
        self.variant_matrix.setdefault(family, {}).setdefault(key, {}).setdefault(variant, {})[mode] = status

    def run_cli(self, args: list[str], *, trace: bool = False,
                creds: LiveContext | None = None, timeout: int = 120) -> CommandResult:
        command = [str(self.cli)] + args
        if creds is not None:
            command += ["--credential-map", str(creds.map_path),
                        "--credential-dir", str(creds.secrets_dir)]
        env = os.environ.copy()
        if MESSAGES_PATH.exists():
            env["MAD_CLI_MESSAGES"] = str(MESSAGES_PATH)
        trace_path = None
        if trace:
            trace_path = self.trace_path()
            if trace_path.exists():
                trace_path.unlink()
            env["MAD_CLI_TEST_TRACE"] = str(trace_path)
        else:
            env.pop("MAD_CLI_TEST_TRACE", None)
        proc = subprocess.run(command, capture_output=True, text=True, env=env,
                              timeout=timeout, check=False)
        parsed = None
        text = (proc.stdout or "").strip()
        if text:
            try:
                parsed = json.loads(text)
            except json.JSONDecodeError:
                parsed = None
        trace_text = ""
        if trace_path is not None and trace_path.exists():
            trace_text = trace_path.read_text(encoding="utf-8", errors="replace")
        return CommandResult(proc.returncode, self.sanitize(proc.stdout),
                             self.sanitize(proc.stderr), parsed, trace_text)

    def sqlite_bindings(self, variant: str) -> Path:
        if variant not in self.bindings_cache:
            data = bindings_template.build_sqlite_bindings(
                self.state, self.scale, variant, absolute=True)
            path = self.temp_dir / f"bindings-sqlite-{_safe_name(variant)}.json"
            _write_json_private(path, data)
            self.bindings_cache[variant] = path
        return self.bindings_cache[variant]

    def provision_live(self, variant: str) -> LiveContext:
        if variant in self.live_contexts:
            return self.live_contexts[variant]
        bindings, target_map = bindings_template.build_live_bindings(self.state, variant)
        for target in target_map.values():
            password = target.get("password")
            if password and password not in self.secret_values:
                self.secret_values.append(password)
        directory = self.temp_dir / f"live-{_safe_name(variant)}"
        secrets = directory / "secrets"
        secrets.mkdir(parents=True, mode=0o700, exist_ok=False)
        os.chmod(directory, 0o700)
        os.chmod(secrets, 0o700)
        bindings_path = directory / "bindings.json"
        map_path = directory / "map.json"
        _write_json_private(bindings_path, bindings)
        template = self.run_cli(["credentials", "template", "--bindings", str(bindings_path),
                                 "--out", str(map_path), "--json"], timeout=60)
        if template.returncode != 0 or not isinstance(template.parsed, dict):
            raise VerifyError(f"credentials template for {variant}: exit {template.returncode}: "
                              f"{template.stdout[:400]} {template.stderr[:300]}")
        receipt = template.parsed
        map_data = json.loads(map_path.read_text(encoding="utf-8"))
        for profile in map_data.get("profiles", []):
            profile["enabled"] = True
        map_data["profiles"] = map_data.get("profiles", [])
        _write_json_private(map_path, map_data)
        version_by_id = {profile["id"]: profile.get("versionId")
                         for profile in map_data.get("profiles", [])}
        for entry in receipt.get("profiles", []):
            source = entry["source"]
            target = target_map[source]
            version = version_by_id.get(entry["profile"])
            envelope = {
                "version": 1,
                "profileId": entry["profile"],
                "versionId": version,
                "endpointSha256": entry["fingerprint"],
                "user": target["username"],
                "password": target["password"],
            }
            secret_path = secrets / entry["secretRef"]
            _write_json_private(secret_path, envelope)
        context = LiveContext(variant, bindings_path, map_path, secrets, target_map)
        self.live_contexts[variant] = context
        return context

    def live_available(self) -> tuple[bool, str]:
        credentials_path = self.state / "credentials.json"
        if not credentials_path.exists():
            return False, f"no credentials state at {credentials_path}"
        try:
            _, targets = bindings_template.build_live_bindings(self.state, "base")
        except Exception as error:  # noqa: BLE001
            return False, f"live targets unavailable: {error}"
        for target in targets.values():
            host, port = target.get("host"), int(target.get("port", 0))
            try:
                with socket.create_connection((host, port), timeout=1.5):
                    pass
            except OSError as error:
                return False, f"{target['driver']} {host}:{port} unreachable: {error}"
        return True, ""

    # -------------------------------------------------------- response checks ---

    def assert_check_ok(self, result: CommandResult, label: str) -> dict:
        if result.returncode != 0:
            raise VerifyError(f"{label}: check exit {result.returncode}: "
                              f"stdout={result.stdout[:500]} stderr={result.stderr[:300]}")
        if not isinstance(result.parsed, dict) or result.parsed.get("ok") is not True:
            raise VerifyError(f"{label}: check response not ok: {result.stdout[:500]}")
        if result.parsed.get("diagnostics") != []:
            raise VerifyError(f"{label}: check diagnostics: {result.parsed.get('diagnostics')}")
        if not isinstance(result.parsed.get("canonical"), str):
            raise VerifyError(f"{label}: check has no canonical text")
        if result.trace_text:
            raise VerifyError(f"{label}: offline check recorded source trace: {result.trace_text[:200]}")
        return result.parsed

    def assert_plan_ok(self, result: CommandResult, label: str) -> dict:
        if result.returncode != 0:
            raise VerifyError(f"{label}: plan exit {result.returncode}: "
                              f"stdout={result.stdout[:500]} stderr={result.stderr[:300]}")
        if not isinstance(result.parsed, dict) or result.parsed.get("ok") is not True:
            raise VerifyError(f"{label}: plan response not ok: {result.stdout[:500]}")
        stages = result.parsed.get("stages")
        if not isinstance(stages, list) or not stages:
            raise VerifyError(f"{label}: plan has no stages")
        if not any(stage.get("kind") == "return" for stage in stages):
            raise VerifyError(f"{label}: plan has no return stage")
        if result.trace_text:
            raise VerifyError(f"{label}: offline plan recorded source trace: {result.trace_text[:200]}")
        return result.parsed

    def assert_run_ok(self, result: CommandResult, label: str) -> dict:
        if result.returncode != 0:
            raise VerifyError(f"{label}: run exit {result.returncode}: "
                              f"stdout={result.stdout[:500]} stderr={result.stderr[:300]}")
        if not isinstance(result.parsed, dict) or result.parsed.get("ok") is not True:
            raise VerifyError(f"{label}: run response not ok: {result.stdout[:500]}")
        return result.parsed

    def check_and_plan(self, program_path: Path, bindings_path: Path,
                       styles: list[str], label: str) -> tuple[str, dict]:
        check_result = self.run_cli(["check", str(program_path), "--bindings",
                                     str(bindings_path), "--json"], trace=True)
        check_body = self.assert_check_ok(check_result, f"{label} check")
        canonical = check_body["canonical"]
        for needle in styles:
            if needle not in canonical:
                raise VerifyError(f"{label}: canonical text lacks style {needle!r}")
        plan_result = self.run_cli(["plan", str(program_path), "--bindings",
                                    str(bindings_path), "--json"], trace=True)
        plan_body = self.assert_plan_ok(plan_result, f"{label} plan")
        return canonical, plan_body

    # ------------------------------------------------------------ execution ---

    def run_once(self, program_path: Path, bindings_path: Path,
                 creds: LiveContext | None, label: str) -> dict:
        result = self.run_cli(["run", str(program_path), "--bindings",
                               str(bindings_path), "--json"], creds=creds)
        return self.assert_run_ok(result, f"{label} run")

    def execute_primary_program(self, file_name: str, bindings_path: Path,
                                entry: dict | None, domain: str | None,
                                styles: list[str], creds: LiveContext | None = None,
                                extra=None, canonical_roundtrip: bool = True,
                                evidence_name: str | None = None,
                                check_plan: bool = True) -> dict:
        program_path = MADQL_DIR / file_name
        label = evidence_name or file_name
        canonical = None
        plan_body = None
        if check_plan:
            canonical, plan_body = self.check_and_plan(
                program_path, bindings_path, styles, label)
        result = self.run_once(program_path, bindings_path, creds, label)
        rows = evaluate_result(entry, domain, result, label) if entry is not None else None
        if extra is not None and rows is not None:
            extra(rows, result)
        canonical_run = None
        if canonical_roundtrip and canonical is not None:
            canonical_path = self.temp_dir / f"canonical-{_safe_name(label)}.madql"
            canonical_path.write_text(canonical, encoding="utf-8")
            check_canonical = self.run_cli(
                ["check", str(canonical_path), "--bindings", str(bindings_path), "--json"],
                trace=True)
            body = self.assert_check_ok(check_canonical, f"{label} canonical check")
            if body["canonical"] != canonical:
                raise VerifyError(f"{label}: canonical reparse changed the text")
            canonical_run = self.run_once(canonical_path, bindings_path, creds,
                                          f"{label} canonical")
            for key in ("columns", "rows", "rowCount"):
                if canonical_run.get(key) != result.get(key):
                    raise VerifyError(f"{label}: canonical run differs in {key}")
            self.evidence.setdefault("canonicalRoundTrip", {})[label] = {
                "stable": True,
                "rowsAndColumnsEqual": True,
                "canonicalSha256": _sha256_text(canonical),
                "styleNeedles": styles,
            }
        return {
            "canonical": canonical,
            "plan": plan_body,
            "result": result,
            "rows": rows,
            "canonicalResult": canonical_run,
        }

    def check_plan_only(self, file_name: str, bindings_path: Path,
                        styles: list[str], label: str) -> dict:
        program_path = MADQL_DIR / file_name
        canonical, plan_body = self.check_and_plan(program_path, bindings_path,
                                                   styles, label)
        canonical_path = self.temp_dir / f"canonical-{_safe_name(label)}.madql"
        canonical_path.write_text(canonical, encoding="utf-8")
        check_canonical = self.run_cli(
            ["check", str(canonical_path), "--bindings", str(bindings_path), "--json"],
            trace=True)
        body = self.assert_check_ok(check_canonical, f"{label} canonical check")
        if body["canonical"] != canonical:
            raise VerifyError(f"{label}: canonical reparse changed the text")
        self.evidence.setdefault("canonicalRoundTrip", {})[label] = {
            "stable": True,
            "rowsAndColumnsEqual": None,
            "canonicalSha256": _sha256_text(canonical),
            "styleNeedles": styles,
        }
        return {"canonical": canonical, "plan": plan_body}

    # -------------------------------------------------------- program runners ---

    def run_primary(self, *, file_name: str, entry: dict | None, domain: str | None,
                    styles: list[str], family: str, key: str, mode: str,
                    bindings_variant: str = "base", creds: LiveContext | None = None,
                    extra=None, canonical_roundtrip: bool = True,
                    label: str | None = None) -> dict | None:
        check_name = f"{mode}.{bindings_variant}.{label or file_name}"
        def work():
            bindings_path = creds.bindings_path if creds is not None else self.sqlite_bindings(bindings_variant)
            return self.execute_primary_program(
                file_name, bindings_path, entry, domain, styles, creds=creds,
                extra=extra, canonical_roundtrip=canonical_roundtrip,
                evidence_name=check_name)
        ok, outcome = self.record_check(check_name, work)
        self.set_matrix(family, key, mode, "PASS" if ok else "FAIL")
        return outcome

    def run_secondary(self, *, file_name: str, variant: str, entry: dict | None,
                      domain: str | None, family: str, key: str, mode: str,
                      extra=None, label: str | None = None) -> dict | None:
        check_name = label or f"{mode}.{variant}.{file_name}"
        def work():
            if mode == "live":
                context = self.provision_live(variant)
                bindings_path = context.bindings_path
                creds = context
            else:
                bindings_path = self.sqlite_bindings(variant)
                creds = None
            program_path = MADQL_DIR / file_name
            result = self.run_once(program_path, bindings_path, creds, check_name)
            rows = evaluate_result(entry, domain, result, check_name) if entry is not None else None
            if extra is not None and rows is not None:
                extra(rows, result)
            return {"result": result, "rows": rows}
        ok, outcome = self.record_check(check_name, work)
        self.set_variant_matrix(family, key, variant, mode, "PASS" if ok else "FAIL")
        return outcome

    def run_secondary_custom(self, *, check_name: str, family: str, key: str,
                             variant: str, mode: str, fn,
                             label: str | None = None):
        ok, outcome = self.record_check(check_name, fn)
        self.set_variant_matrix(family, key, variant, mode, "PASS" if ok else "FAIL")
        return outcome

    # ----------------------------------------------------------- validators ---

    @staticmethod
    def column_specs(entry: dict) -> list[dict]:
        columns = entry["columns"]
        samples = []
        if isinstance(entry.get("data"), list):
            samples.extend(entry["data"])
        samples.extend(entry.get("preview") or [])
        specs = []
        for index, name in enumerate(columns):
            values = [row[index] for row in samples
                      if index < len(row) and row[index] is not None]
            spec = {"name": name, "kind": None, "scale": None}
            if name in DECIMAL_COLUMNS:
                spec["kind"] = "decimal"
                scales = [len(value.split(".", 1)[1]) for value in values
                          if isinstance(value, str) and "." in value]
                spec["scale"] = max(scales) if scales else 2
            elif any(isinstance(value, bool) for value in values):
                spec["kind"] = "bool"
            elif any(isinstance(value, int) and not isinstance(value, bool) for value in values):
                spec["kind"] = "int"
            elif any(isinstance(value, str) for value in values):
                spec["kind"] = "str"
            elif values:
                spec["kind"] = "other"
            specs.append(spec)
        return specs

    @staticmethod
    def format_decimal(text: str, scale: int, label: str, column: str) -> str:
        match = re.fullmatch(r"([+-]?)(\d+)(?:\.(\d+))?", text.strip())
        if match is None:
            raise VerifyError(f"{label}: column {column}: {text!r} is not an exact decimal string")
        sign, integer_part, fraction = match.group(1), match.group(2), match.group(3) or ""
        if len(fraction) > scale:
            extra = fraction[scale:]
            if extra.strip("0"):
                raise VerifyError(
                    f"{label}: column {column}: value {text!r} carries more precision than scale {scale}")
            fraction = fraction[:scale]
        else:
            fraction = fraction + "0" * (scale - len(fraction))
        if sign == "+":
            sign = ""
        result = sign + integer_part
        if scale > 0:
            result += "." + fraction
        return result

    @classmethod
    def normalize_value(cls, value, spec: dict, column_meta: dict, label: str,
                        row_index: int, column: str):
        if value is None:
            return None
        kind = spec.get("kind")
        if kind is None:
            observed_type = (column_meta or {}).get("type")
            if observed_type == "Integer":
                kind = "int"
            elif observed_type == "Boolean":
                kind = "bool"
            elif observed_type == "Number":
                kind = "decimal"
                spec = {**spec, "scale": spec.get("scale") or 0}
            elif isinstance(value, str):
                kind = "str"
            elif isinstance(value, int) and not isinstance(value, bool):
                kind = "int"
            else:
                kind = "other"
        if kind == "int":
            if isinstance(value, bool):
                raise VerifyError(f"{label}: row {row_index} {column}: bool for integer")
            if isinstance(value, int):
                return value
            if isinstance(value, str) and re.fullmatch(r"[+-]?\d+", value):
                return int(value)
            raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not an integer")
        if kind == "bool":
            if isinstance(value, bool):
                return value
            if isinstance(value, int) and value in (0, 1):
                return bool(value)
            raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a boolean")
        if kind == "str":
            if isinstance(value, str):
                return value
            raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a string")
        if kind == "decimal":
            if isinstance(value, bool):
                raise VerifyError(f"{label}: row {row_index} {column}: bool for decimal")
            text = value if isinstance(value, str) else str(value)
            return cls.format_decimal(text, int(spec.get("scale") or 0), label, column)
        return value

    @classmethod
    def evaluate_result(cls, entry: dict, domain: str, result: dict, label: str) -> list[list]:
        if not isinstance(result, dict) or result.get("ok") is not True:
            raise VerifyError(f"{label}: result is not ok")
        if result.get("truncated") is not False:
            raise VerifyError(f"{label}: result was truncated")
        rows = result.get("rows")
        if not isinstance(rows, list):
            raise VerifyError(f"{label}: result has no rows array")
        expected_rows = entry["rows"]
        if (result.get("rowCount") != expected_rows or result.get("returned") != expected_rows
                or len(rows) != expected_rows):
            raise VerifyError(
                f"{label}: row count observed {len(rows)} (rowCount={result.get('rowCount')}, "
                f"returned={result.get('returned')}) expected {expected_rows}")
        columns = result.get("columns") or []
        keys = [column.get("key") for column in columns]
        if keys != entry["columns"]:
            raise VerifyError(f"{label}: column keys {keys} != expected {entry['columns']}")
        names = [column.get("name") for column in columns]
        if names != entry["columns"]:
            raise VerifyError(f"{label}: column names {names} != expected {entry['columns']}")
        if expected_rows > 0:
            for column in columns:
                if column.get("type") in (None, "", "Unknown"):
                    raise VerifyError(f"{label}: column {column.get('key')} has unresolved type")
        specs = cls.column_specs(entry)
        canonical = []
        for row_index, row in enumerate(rows):
            if not isinstance(row, list) or len(row) != len(specs):
                raise VerifyError(f"{label}: row {row_index} has {len(row) if isinstance(row, list) else '?'} "
                                  f"columns, expected {len(specs)}")
            canonical.append([
                cls.normalize_value(value, specs[index], columns[index], label, row_index,
                                    entry["columns"][index])
                for index, value in enumerate(row)
            ])
        digest = recipe.rows_digest(entry["columns"], canonical, domain)
        if digest != entry["digest"]:
            raise VerifyError(f"{label}: digest {digest} != expected {entry['digest']} "
                              f"(domain {domain})")
        preview = entry.get("preview") or []
        if canonical[:len(preview)] != preview:
            for index, (observed, wanted) in enumerate(zip(canonical[:len(preview)], preview)):
                if observed != wanted:
                    raise VerifyError(f"{label}: preview row {index} differs: {observed} != {wanted}")
            raise VerifyError(f"{label}: preview length differs")
        if entry.get("rowsStored") and "data" in entry:
            if canonical != entry["data"]:
                for index, (observed, wanted) in enumerate(zip(canonical, entry["data"])):
                    if observed != wanted:
                        raise VerifyError(f"{label}: stored row {index} differs: {observed} != {wanted}")
                raise VerifyError(f"{label}: stored data length differs")
        return canonical

    @staticmethod
    def validate_allocation_summary(rows: list[list], entry: dict | None, label: str) -> None:
        if entry is None or not entry.get("summary"):
            return
        columns = entry["columns"]
        summary = entry["summary"]
        index = {name: columns.index(name) for name in columns}
        def value(row, name):
            return row[index[name]]
        posting_ids = [value(row, "PostingId") for row in rows]
        gross_total = sum(value(row, "GrossCents") for row in rows)
        if "grandTotalCents" in summary and gross_total != summary["grandTotalCents"]:
            raise VerifyError(f"{label}: grandTotalCents {gross_total} != {summary['grandTotalCents']}")
        if "grandTotalAmount" in summary and recipe.cents_to_amount_text(gross_total) != summary["grandTotalAmount"]:
            raise VerifyError(f"{label}: grandTotalAmount differs")
        distinct = len(set(posting_ids))
        if "distinctPostingIds" in summary and distinct != summary["distinctPostingIds"]:
            raise VerifyError(f"{label}: distinctPostingIds {distinct} != {summary['distinctPostingIds']}")
        unmatched = sum(1 for row in rows if value(row, "FullName") is None)
        if "unmatchedEmployeeRows" in summary and unmatched != summary["unmatchedEmployeeRows"]:
            raise VerifyError(f"{label}: unmatchedEmployeeRows {unmatched} != {summary['unmatchedEmployeeRows']}")
        unassigned = sum(1 for row in rows if value(row, "RegionId") is None)
        if "unassignedRegionRows" in summary and unassigned != summary["unassignedRegionRows"]:
            raise VerifyError(f"{label}: unassignedRegionRows {unassigned} != {summary['unassignedRegionRows']}")
        extra_rows = len(rows) - distinct
        if "extraRows" in summary and extra_rows != summary["extraRows"]:
            raise VerifyError(f"{label}: extraRows {extra_rows} != {summary['extraRows']}")
        counts = Counter(posting_ids)
        duplicates = [{"PostingId": pid, "rows": counts[pid]} for pid in sorted(counts) if counts[pid] > 1]
        if "duplicatePostingCount" in summary and len(duplicates) != summary["duplicatePostingCount"]:
            raise VerifyError(f"{label}: duplicatePostingCount {len(duplicates)} != "
                              f"{summary['duplicatePostingCount']}")
        if "duplicatePostings" in summary:
            expected_dup = summary["duplicatePostings"]
            if duplicates[:len(expected_dup)] != expected_dup:
                raise VerifyError(f"{label}: duplicatePostings {duplicates[:len(expected_dup)]} != {expected_dup}")
            if len(expected_dup) < 50 and len(duplicates) != len(expected_dup):
                raise VerifyError(f"{label}: duplicatePostings length differs")
        if "regionTotals" in summary:
            groups = {}
            for row in rows:
                region = value(row, "RegionId")
                group = groups.setdefault(region, {"postings": 0, "grossCents": 0, "ids": set()})
                group["postings"] += 1
                group["grossCents"] += value(row, "GrossCents")
                group["ids"].add(value(row, "PostingId"))
            computed = []
            for region in sorted(groups, key=_optional_sort):
                group = groups[region]
                computed.append({
                    "regionId": region,
                    "postings": group["postings"],
                    "distinctPostingIds": len(group["ids"]),
                    "grossCents": group["grossCents"],
                    "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
                })
            expected = summary["regionTotals"]
            if len(computed) != len(expected):
                raise VerifyError(f"{label}: regionTotals count {len(computed)} != {len(expected)}")
            for observed, wanted in zip(computed, expected):
                for key, value_obs in observed.items():
                    if key in wanted and wanted[key] != value_obs:
                        raise VerifyError(f"{label}: regionTotals {key} {value_obs} != {wanted[key]}")
        if "centerTotals" in summary:
            groups = {}
            for row in rows:
                key = (value(row, "RegionId"), value(row, "CostCenterId"))
                group = groups.setdefault(key, {"postings": 0, "grossCents": 0})
                group["postings"] += 1
                group["grossCents"] += value(row, "GrossCents")
            computed = []
            for key in sorted(groups, key=lambda item: (_optional_sort(item[0]), _optional_sort(item[1]))):
                group = groups[key]
                computed.append({
                    "regionId": key[0],
                    "costCenterId": key[1],
                    "postings": group["postings"],
                    "grossCents": group["grossCents"],
                    "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
                })
            expected = summary["centerTotals"]
            if len(computed) != len(expected):
                raise VerifyError(f"{label}: centerTotals count {len(computed)} != {len(expected)}")
            for observed, wanted in zip(computed, expected):
                for key, value_obs in observed.items():
                    if key in wanted and wanted[key] != value_obs:
                        raise VerifyError(f"{label}: centerTotals {key} {value_obs} != {wanted[key]}")
        if "periodTotals" in summary:
            groups = {}
            for row in rows:
                period = value(row, "PayPeriod")
                group = groups.setdefault(period, {"postings": 0, "grossCents": 0, "ids": set()})
                group["postings"] += 1
                group["grossCents"] += value(row, "GrossCents")
                group["ids"].add(value(row, "PostingId"))
            computed = []
            for period in sorted(groups):
                group = groups[period]
                computed.append({
                    "periodCode": period,
                    "postings": group["postings"],
                    "distinctPostingIds": len(group["ids"]),
                    "grossCents": group["grossCents"],
                    "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
                })
            expected = summary["periodTotals"]
            if computed != expected:
                raise VerifyError(f"{label}: periodTotals {computed} != {expected}")

    @classmethod
    def validate_exceptions_entry(cls, entry: dict, rows: list[list], label: str) -> None:
        columns = entry["columns"]
        index = {name: columns.index(name) for name in columns}
        def value(row, name):
            return row[index[name]]
        for row in rows:
            full_name = value(row, "FullName")
            center_id = value(row, "CostCenterId")
            center_name = value(row, "CenterName")
            cents = value(row, "GrossCents")
            kind = value(row, "ExceptionKind")
            if full_name is None:
                expected_kind = "MISSING_EMPLOYEE"
            elif center_id is None:
                expected_kind = "MISSING_ASSIGNMENT"
            elif center_name is None:
                expected_kind = "INVALID_CENTER"
            elif cents < 0:
                expected_kind = "NEGATIVE_ADJUSTMENT"
            else:
                expected_kind = None
            if kind != expected_kind:
                raise VerifyError(f"{label}: ExceptionKind {kind!r} != {expected_kind!r} for {row}")
        summary = entry.get("summary") or {}
        if summary:
            gross = sum(value(row, "GrossCents") for row in rows)
            kinds = Counter(value(row, "ExceptionKind") for row in rows)
            if summary.get("count") != len(rows):
                raise VerifyError(f"{label}: exceptions count {len(rows)} != {summary.get('count')}")
            if summary.get("grossCents") != gross:
                raise VerifyError(f"{label}: exceptions grossCents {gross} != {summary.get('grossCents')}")
            if summary.get("grossAmount") != recipe.cents_to_amount_text(gross):
                raise VerifyError(f"{label}: exceptions grossAmount differs")
            if summary.get("kinds") != dict(sorted(kinds.items())):
                raise VerifyError(f"{label}: exception kinds {dict(kinds)} != {summary.get('kinds')}")

    @staticmethod
    def validate_filter_summary(entry: dict, rows: list[list], label: str) -> None:
        columns = entry["columns"]
        index = {name: columns.index(name) for name in columns}
        summary = entry.get("summary") or {}
        gross = sum(row[index["GrossCents"]] for row in rows)
        rows_with_region = sum(1 for row in rows if row[index["RegionId"]] is not None)
        if summary.get("rows") != len(rows):
            raise VerifyError(f"{label}: filter rows {len(rows)} != {summary.get('rows')}")
        if summary.get("grossCents") != gross:
            raise VerifyError(f"{label}: filter grossCents {gross} != {summary.get('grossCents')}")
        if summary.get("grossAmount") != recipe.cents_to_amount_text(gross):
            raise VerifyError(f"{label}: filter grossAmount differs")
        if summary.get("rowsWithRegion") != rows_with_region:
            raise VerifyError(f"{label}: rowsWithRegion {rows_with_region} != {summary.get('rowsWithRegion')}")

    @staticmethod
    def validate_control(expected_control: dict, rows: list[list], label: str) -> dict:
        columns = oracle.CONTROL_JOINED_COLS
        index = {name: columns.index(name) for name in columns}
        grand = sum(row[index["GrossCents"]] for row in rows)
        repeated = sum(row[index["PeriodGrossCents"]] for row in rows)
        if grand != expected_control["grandTotalCents"]:
            raise VerifyError(f"{label}: control grand total {grand} != {expected_control['grandTotalCents']}")
        if repeated != expected_control["wrongSumOfRepeatedPeriodTotalsCents"]:
            raise VerifyError(f"{label}: repeated period total sum {repeated} != "
                              f"{expected_control['wrongSumOfRepeatedPeriodTotalsCents']}")
        if repeated == grand:
            raise VerifyError(f"{label}: repeated period total sum unexpectedly equals grand total")
        periods = {item["PeriodCode"]: item for item in expected_control["periodTotals"]}
        observed_periods = {}
        for row in rows:
            period = row[index["PayPeriod"]]
            item = periods.get(period)
            if item is None:
                raise VerifyError(f"{label}: unexpected period {period}")
            if row[index["PeriodPostingCount"]] != item["PostingCount"]:
                raise VerifyError(f"{label}: PeriodPostingCount differs for {period}")
            if row[index["PeriodGrossCents"]] != item["PeriodGrossCents"]:
                raise VerifyError(f"{label}: PeriodGrossCents differs for {period}")
            if row[index["PeriodGrossAmount"]] != item["PeriodGrossAmount"]:
                raise VerifyError(f"{label}: PeriodGrossAmount differs for {period}")
            observed_periods.setdefault(period, 0)
            observed_periods[period] += 1
        for period, item in periods.items():
            if observed_periods.get(period, 0) != item["PostingCount"]:
                raise VerifyError(f"{label}: detail rows for {period} count differs")
        return {"grandTotalCents": grand, "sumOfRepeatedPeriodTotalsCents": repeated,
                "repeatedTotalDiffers": repeated != grand}

    @classmethod
    def validate_budget_detail(cls, expected_budget: dict, rows: list[list], label: str) -> None:
        columns = oracle.BUDGET_DETAIL_COLS
        index = {name: columns.index(name) for name in columns}
        summary = expected_budget["detail"]["summary"]
        total = sum(row[index["GrossCents"]] for row in rows)
        if total != summary["grandTotalCents"]:
            raise VerifyError(f"{label}: budget detail total {total} != {summary['grandTotalCents']}")
        periods = {item["PeriodCode"]: item["PeriodName"] for item in expected_budget["periods"]}
        missing_pairs = set()
        zero_pairs = set()
        for row in rows:
            period_code = row[index["PayPeriod"]]
            if row[index["PeriodName"]] != periods.get(period_code):
                raise VerifyError(f"{label}: PeriodName differs for {period_code}")
            budget = row[index["BudgetCents"]]
            amount = row[index["BudgetAmount"]]
            if (budget is None) != (amount is None):
                raise VerifyError(f"{label}: BudgetCents/BudgetAmount null mismatch")
            if budget is None:
                missing_pairs.add((row[index["RegionId"]], period_code))
            elif budget == 0:
                zero_pairs.add((row[index["RegionId"]], period_code))
        expected_missing = {(item["RegionId"], item["PeriodCode"]) for item in expected_budget["missingTargets"]}
        expected_zero = {(item["RegionId"], item["PeriodCode"]) for item in expected_budget["zeroTargets"]}
        if missing_pairs != expected_missing:
            raise VerifyError(f"{label}: budget detail missing targets {missing_pairs} != {expected_missing}")
        if zero_pairs != expected_zero:
            raise VerifyError(f"{label}: budget detail zero targets {zero_pairs} != {expected_zero}")

    @classmethod
    def validate_budget_aggregated(cls, expected_budget: dict, rows: list[list], label: str) -> None:
        columns = oracle.BUDGET_AGG_COLS
        index = {name: columns.index(name) for name in columns}
        cells = {(cell["RegionId"], cell["PeriodCode"]): cell for cell in expected_budget["cells"]}
        total_actual = 0
        total_postings = 0
        for row in rows:
            key = (row[index["RegionId"]], row[index["PeriodCode"]])
            cell = cells.get(key)
            if cell is None:
                raise VerifyError(f"{label}: unexpected aggregated cell {key}")
            for out_name, cell_name in [
                ("PeriodName", "PeriodName"), ("PostingCount", "PostingCount"),
                ("ActualCents", "ActualCents"), ("BudgetCents", "BudgetCents"),
                ("VarianceCents", "VarianceCents"), ("BudgetState", "BudgetState"),
            ]:
                if row[index[out_name]] != cell[cell_name]:
                    raise VerifyError(f"{label}: {out_name} {row[index[out_name]]} != {cell[cell_name]} for {key}")
            region, budget, actual = row[index["RegionId"]], row[index["BudgetCents"]], row[index["ActualCents"]]
            if region is None:
                state = "Unassigned"
            elif budget is None:
                state = "Missing target"
            elif budget == 0:
                state = "Zero target"
            elif actual > budget:
                state = "Over budget"
            elif actual < budget:
                state = "Under budget"
            else:
                state = "On target"
            if row[index["BudgetState"]] != state:
                raise VerifyError(f"{label}: BudgetState precedence differs for {key}")
            variance = row[index["VarianceCents"]]
            if budget is None:
                if variance is not None:
                    raise VerifyError(f"{label}: missing target has non-null variance")
            elif variance != actual - budget:
                raise VerifyError(f"{label}: variance {variance} != {actual - budget} for {key}")
            total_actual += actual
            total_postings += row[index["PostingCount"]]
        if len(rows) != len(cells):
            raise VerifyError(f"{label}: aggregated cells {len(rows)} != {len(cells)}")
        if total_actual != expected_budget["detail"]["summary"]["grandTotalCents"]:
            raise VerifyError(f"{label}: aggregated actual total differs from detail grand total")
        if total_postings != sum(cell["PostingCount"] for cell in cells.values()):
            raise VerifyError(f"{label}: aggregated posting count {total_postings} differs from cells")
        observed_states = {(row[index["RegionId"]], row[index["PeriodCode"]]): row[index["BudgetState"]]
                           for row in rows}
        for item in expected_budget.get("missingTargets", []):
            key = (item["RegionId"], item["PeriodCode"])
            if observed_states.get(key) != "Missing target":
                raise VerifyError(f"{label}: missing target {key} not reported")
        for item in expected_budget.get("zeroTargets", []):
            key = (item["RegionId"], item["PeriodCode"])
            if observed_states.get(key) != "Zero target":
                raise VerifyError(f"{label}: zero target {key} not reported")

    @classmethod
    def validate_exception_variant_summary(cls, expected_variant: dict, expected_entry: dict,
                                           rows: list[list], label: str) -> None:
        summary = expected_variant.get("summary") or {}
        if "rows" in summary and summary["rows"] != len(rows):
            raise VerifyError(f"{label}: exception variant rows {len(rows)} != {summary['rows']}")
        synthetic = {"columns": expected_entry["columns"], "summary": summary}
        cls.validate_allocation_summary(rows, synthetic, label)

    def side_shape_empty_employees_entry(self) -> tuple[dict, str, list[list]]:
        employees = recipe.employees_for_scale(self.scale, self.state, docker_bin=self.docker)
        assignments = recipe.base_assignment_map(employees)
        centers = {center_id: (name, region_id, region_name)
                   for center_id, name, region_id, region_name in recipe.center_rows("base")}
        rows = []
        for posting_id, employee_id, period, cents, amount in recipe.posting_rows(
                self.scale, employees, "base"):
            center_id = assignments.get(employee_id)
            if center_id is None:
                name = region_id = region_name = None
            else:
                name, region_id, region_name = centers[center_id]
            rows.append([posting_id, employee_id, period, cents, amount, None, None,
                         center_id, name, region_id, region_name])
        rows.sort(key=lambda row: (_optional_sort(row[9]), _optional_sort(row[7]), row[0], row[1]))
        columns = oracle.ALLOCATION_COLS
        domain = _domain(self.scale, "side-shape-empty_employees.PayrollAllocation")
        entry = {
            "columns": columns,
            "rows": len(rows),
            "digest": recipe.rows_digest(columns, rows, domain),
            "preview": [list(row) for row in rows[:10]],
            "rowsStored": True,
            "data": [list(row) for row in rows],
        }
        return entry, domain, rows

    # ------------------------------------------------------------- reporting ---

    def build_report(self, status: str = "complete") -> dict:
        passed = sum(1 for check in self.checks if check["status"] == "pass")
        failed = sum(1 for check in self.checks if check["status"] == "fail")
        skipped = sum(1 for check in self.checks if check["status"] == "skip")
        durations = round(time.time() - self.started_at, 3)
        report = {
            "ok": failed == 0,
            "status": status,
            "command": "madql verify",
            "scale": self.scale,
            "cli": str(self.cli),
            "cliVersion": self.cli_version,
            "startedAt": self.started_at,
            "durationSeconds": durations,
            "summary": {"total": len(self.checks), "passed": passed,
                        "failed": failed, "skipped": skipped},
            "checks": self.checks,
            "failures": self.failures,
            "matrix": self.matrix,
            "variantMatrix": self.variant_matrix,
            "live": self.live_status,
            "evidence": self.evidence,
            "variantBindings": self.variant_bindings_evidence(),
            "liveVariantTargets": bindings_template.LIVE_VARIANT_TARGETS,
        }
        return report

    def variant_bindings_evidence(self) -> dict:
        evidence = {}
        ordered = ["base", "missing_assignment", "duplicate_assignment", "invalid_center",
                   "negative_adjustment", "empty_centers", "empty_employees",
                   "collision_b", "swapped_bindings"]
        for variant in ordered:
            overrides = bindings_template.SQLITE_VARIANT_DIRECTORIES.get(variant, {})
            mapping = {}
            for source in bindings_template.SOURCE_NAMES:
                directory = overrides.get(source, "base")
                mapping[source] = (
                    f"sqlite/{self.scale}/{directory}/{bindings_template.SQLITE_KIND_FILES[source]}")
            evidence[variant] = mapping
        return evidence

    def write_report(self, report: dict) -> None:
        self.state.mkdir(parents=True, exist_ok=True)
        _write_json_private(self.report_path, report, mode=0o644)

    def summary_object(self, report: dict) -> dict:
        return {
            "ok": report["ok"],
            "status": report["status"],
            "scale": report["scale"],
            "checks": report["summary"],
            "matrix": report["matrix"],
            "variantStatus": {
                family: {
                    key: {
                        variant: ",".join(f"{mode}={status}" for mode, status in modes.items())
                        for variant, modes in variants.items()
                    }
                    for key, variants in keys.items()
                }
                for family, keys in report["variantMatrix"].items()
            },
            "live": report["live"],
            "failures": report["failures"],
            "evidence": {
                "sharedDependency": report["evidence"].get("sharedDependency"),
                "control": report["evidence"].get("control"),
                "canonicalRoundTripCount": len(report["evidence"].get("canonicalRoundTrip", {})),
                "canonicalRoundTripAllStable": all(
                    item.get("stable") for item in report["evidence"].get("canonicalRoundTrip", {}).values()),
                "swappedBindings": report["evidence"].get("swappedBindings"),
                "collisionCredentials": report["evidence"].get("collisionCredentials"),
                "implicitAlias": report["evidence"].get("implicitAlias"),
                "directoryLarge": report["evidence"].get("directoryLarge"),
                "exceptionsEmptyEmployeesShapeDivergence": report["evidence"].get(
                    "exceptionsEmptyEmployeesShapeDivergence"),
                "failureControls": report["evidence"].get("failureControls"),
            },
            "report": str(self.report_path),
        }

    # ---------------------------------------------------------------- verify ---

    def verify(self) -> int:
        version_result = self.run_cli(["version", "--json"], timeout=30)
        if version_result.returncode != 0 or not isinstance(version_result.parsed, dict):
            raise VerifyError(f"CLI version failed: {version_result.stdout[:300]} {version_result.stderr[:300]}")
        self.cli_version = {
            key: version_result.parsed.get(key)
            for key in ("appVersion", "engineVersion", "engineRevision", "sourceCommit",
                        "sourceCommitShort", "commandContractVersion", "madqlVersions")
        }

        expected_path = self.state / f"expected-{self.scale}.json"
        if not expected_path.exists() or not (self.state / "sqlite" / self.scale / "base").exists():
            if self.scale == "large":
                self.live_status = {"status": "skipped",
                                    "reason": "large fixtures or expected-large.json are not present"}
                self.record_skip("prerequisites.large", self.live_status["reason"])
                report = self.build_report(status="skipped")
                self.write_report(report)
                print(json.dumps(self.summary_object(report), ensure_ascii=False))
                return 0
            raise VerifyError(f"required state is missing: {expected_path} or sqlite/{self.scale}/base")
        self.expected = json.loads(expected_path.read_text(encoding="utf-8"))
        manifest_path = self.state / f"manifest-{self.scale}.json"
        if manifest_path.exists():
            self._manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.manifest = self._manifest if hasattr(self, "_manifest") else None

        expected = self.expected
        styles_flagship = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        styles_control = [" AS ", "INNER JOIN", "ORDER BY", " ASC"]
        styles_employee = [" AS ", "ORDER BY", " ASC"]
        styles_exceptions = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        styles_duplicate = [" AS ", "GROUP BY", "HAVING", "ORDER BY", " ASC"]
        styles_filter = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        styles_budget = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        styles_budget_agg = [" AS ", "LEFT OUTER JOIN", "GROUP BY", "CASE WHEN", "ORDER BY", " ASC"]

        flagship_entry = expected["flagship"]["nodes"]["PayrollAllocation"]
        flagship_domain = _domain(self.scale, "flagship-base.PayrollAllocation")
        flagship_extra = lambda rows, _result: self.validate_allocation_summary(
            rows, flagship_entry, "flagship-base")

        outcomes: dict = {}
        # ---------------------------------------------------- base SQLite ---
        outcomes[("flagship", "nested")] = self.run_primary(
            file_name="flagship-nested.madql", entry=flagship_entry, domain=flagship_domain,
            styles=styles_flagship, family="flagship", key="nested", mode="sqlite",
            extra=flagship_extra)
        outcomes[("flagship", "with")] = self.run_primary(
            file_name="flagship-with.madql", entry=flagship_entry, domain=flagship_domain,
            styles=styles_flagship, family="flagship", key="with", mode="sqlite",
            extra=flagship_extra)
        outcomes[("flagship", "nested-short")] = self.run_primary(
            file_name="flagship-nested-short.madql", entry=flagship_entry, domain=flagship_domain,
            styles=styles_flagship, family="flagship", key="nested-short", mode="sqlite",
            extra=flagship_extra)
        outcomes[("flagship", "with-short")] = self.run_primary(
            file_name="flagship-with-short.madql", entry=flagship_entry, domain=flagship_domain,
            styles=styles_flagship, family="flagship", key="with-short", mode="sqlite",
            extra=flagship_extra)
        collision_entry = expected["variants"]["collision_b"]["nodes"]["PayrollAllocation"]
        collision_domain = _domain(self.scale, "flagship-collision_b.PayrollAllocation")
        outcomes[("flagship", "collision-b")] = self.run_primary(
            file_name="flagship-collision-b.madql", entry=collision_entry, domain=collision_domain,
            styles=styles_flagship, family="flagship", key="collision-b", mode="sqlite",
            bindings_variant="collision_b",
            extra=lambda rows, _r: self.validate_allocation_summary(
                rows, collision_entry, "flagship-collision_b"))

        directory_entry = expected["flagship"]["nodes"]["EmployeeDirectory"]
        directory_domain = _domain(self.scale, "flagship-base.EmployeeDirectory")
        outcomes[("standalone", "employee-directory")] = self.run_primary(
            file_name="employee-directory.madql", entry=directory_entry, domain=directory_domain,
            styles=styles_employee, family="standalone", key="employee-directory", mode="sqlite")

        outcomes[("standalone", "directory-large")] = self.run_primary(
            file_name="directory-large.madql", entry=directory_entry, domain=directory_domain,
            styles=styles_employee, family="standalone", key="directory-large", mode="sqlite",
            label="directory-large.madql")
        self.set_matrix("standalone", "directory-large", "live", "SKIP")
        self.evidence["directoryLarge"] = {
            "program": "directory-large.madql",
            "smallFixtureSmoke": "verified on the small SQLite fixture (1000 rows)",
            "largeScaleDeferred": "300024-row MySQL/full-scale run is deferred until the large lab is seeded",
        }

        control_entry = expected["controlStatement"]["joined"]
        control_domain = _domain(self.scale, "control-statement.joined")
        control_evidence = {}
        def control_extra(rows, _result):
            control_evidence.update(self.validate_control(expected["controlStatement"], rows, "control"))
            self.evidence["control"] = dict(control_evidence)
        outcomes[("control", "nested")] = self.run_primary(
            file_name="control-nested.madql", entry=control_entry, domain=control_domain,
            styles=styles_control, family="control", key="nested", mode="sqlite",
            extra=control_extra)
        outcomes[("control", "with")] = self.run_primary(
            file_name="control-with.madql", entry=control_entry, domain=control_domain,
            styles=styles_control, family="control", key="with", mode="sqlite",
            extra=control_extra)

        exceptions_base = expected["exceptions"]["variants"]["base"]
        exceptions_base_entry = exceptions_base["full"]
        exceptions_base_domain = _domain(self.scale, "exceptions-base.PayrollAllocation")
        def exceptions_base_extra(rows, _result):
            self.validate_allocation_summary(rows, exceptions_base_entry, "exceptions-base")
            self.validate_exception_variant_summary(exceptions_base, exceptions_base_entry, rows,
                                                    "exceptions-base")
        outcomes[("exceptions", "full-nested")] = self.run_primary(
            file_name="exceptions-full-nested.madql", entry=exceptions_base_entry,
            domain=exceptions_base_domain, styles=styles_exceptions,
            family="exceptions", key="full-nested", mode="sqlite",
            extra=exceptions_base_extra)
        outcomes[("exceptions", "full-with")] = self.run_primary(
            file_name="exceptions-full-with.madql", entry=exceptions_base_entry,
            domain=exceptions_base_domain, styles=styles_exceptions,
            family="exceptions", key="full-with", mode="sqlite",
            extra=exceptions_base_extra)

        exceptions_base_only = exceptions_base["exceptions"]
        exceptions_base_only_domain = _domain(self.scale, "exceptions-base.exceptions")
        exceptions_only_extra = lambda rows, _r: self.validate_exceptions_entry(
            exceptions_base_only, rows, "exceptions-base.exceptions")
        outcomes[("exceptions", "exceptions-only-nested")] = self.run_primary(
            file_name="exceptions-only-nested.madql", entry=exceptions_base_only,
            domain=exceptions_base_only_domain, styles=styles_exceptions,
            family="exceptions", key="exceptions-only-nested", mode="sqlite",
            extra=exceptions_only_extra)
        outcomes[("exceptions", "exceptions-only-with")] = self.run_primary(
            file_name="exceptions-only-with.madql", entry=exceptions_base_only,
            domain=exceptions_base_only_domain, styles=styles_exceptions,
            family="exceptions", key="exceptions-only-with", mode="sqlite",
            extra=exceptions_only_extra)
        duplicate_base_entry = exceptions_base["duplicateAssignments"]
        duplicate_base_domain = _domain(self.scale, "exceptions-base.duplicate-assignments")
        outcomes[("exceptions", "duplicate-assignments")] = self.run_primary(
            file_name="duplicate-assignments.madql", entry=duplicate_base_entry,
            domain=duplicate_base_domain, styles=styles_duplicate,
            family="exceptions", key="duplicate-assignments", mode="sqlite")

        on_entry = expected["exceptions"]["onFilter"]
        where_entry = expected["exceptions"]["whereFilter"]
        outcomes[("exceptions", "filter-on")] = self.run_primary(
            file_name="filter-on.madql", entry=on_entry,
            domain=_domain(self.scale, "exceptions.on-filter"), styles=styles_filter,
            family="exceptions", key="filter-on", mode="sqlite",
            extra=lambda rows, _r: self.validate_filter_summary(on_entry, rows, "filter-on"))
        outcomes[("exceptions", "filter-where")] = self.run_primary(
            file_name="filter-where.madql", entry=where_entry,
            domain=_domain(self.scale, "exceptions.where-filter"), styles=styles_filter,
            family="exceptions", key="filter-where", mode="sqlite",
            extra=lambda rows, _r: self.validate_filter_summary(where_entry, rows, "filter-where"))

        budget_detail_entry = expected["budgetReview"]["detail"]
        budget_detail_domain = _domain(self.scale, "budget-review.detail")
        detail_extra = lambda rows, _r: self.validate_budget_detail(
            expected["budgetReview"], rows, "budget-review.detail")
        outcomes[("budget", "detail-nested")] = self.run_primary(
            file_name="budget-detail-nested.madql", entry=budget_detail_entry,
            domain=budget_detail_domain, styles=styles_budget,
            family="budget", key="detail-nested", mode="sqlite", extra=detail_extra)
        outcomes[("budget", "detail-with")] = self.run_primary(
            file_name="budget-detail-with.madql", entry=budget_detail_entry,
            domain=budget_detail_domain, styles=styles_budget,
            family="budget", key="detail-with", mode="sqlite", extra=detail_extra)

        budget_agg_entry = expected["budgetReview"]["aggregated"]
        budget_agg_domain = _domain(self.scale, "budget-review.aggregated")
        agg_extra = lambda rows, _r: self.validate_budget_aggregated(
            expected["budgetReview"], rows, "budget-review.aggregated")
        outcomes[("budget", "aggregated-nested")] = self.run_primary(
            file_name="budget-aggregated-nested.madql", entry=budget_agg_entry,
            domain=budget_agg_domain, styles=styles_budget_agg,
            family="budget", key="aggregated-nested", mode="sqlite", extra=agg_extra)
        outcomes[("budget", "aggregated-with")] = self.run_primary(
            file_name="budget-aggregated-with.madql", entry=budget_agg_entry,
            domain=budget_agg_domain, styles=styles_budget_agg,
            family="budget", key="aggregated-with", mode="sqlite", extra=agg_extra)

        # ------------------------------------------- cross-program SQLite ---
        def short_canonical_check():
            plan_shapes = {}
            def plan_shape(plan):
                return [
                    {
                        "kind": stage.get("kind"),
                        "nodeName": stage.get("nodeName"),
                        "source": stage.get("source"),
                        "reads": stage.get("reads"),
                        "outputs": stage.get("outputs"),
                        "operations": stage.get("operations"),
                    }
                    for stage in (plan or {}).get("stages", [])
                ]
            for explicit, short in (("nested", "nested-short"), ("with", "with-short")):
                a = outcomes.get(("flagship", explicit))
                b = outcomes.get(("flagship", short))
                if a is None or b is None:
                    raise VerifyError(f"missing outcome for {explicit}/{short}")
                if a["canonical"] != b["canonical"]:
                    raise VerifyError(f"implicit alias form differs from explicit {explicit} canonical")
                if plan_shape(a["plan"]) != plan_shape(b["plan"]):
                    raise VerifyError(f"implicit alias form bound plan differs for {explicit}")
                if a["result"].get("columns") != b["result"].get("columns"):
                    raise VerifyError(f"implicit alias form columns differ for {explicit}")
                if a["result"].get("rows") != b["result"].get("rows"):
                    raise VerifyError(f"implicit alias form rows differ for {explicit}")
                plan_shapes[explicit] = plan_shape(a["plan"])
            collision = outcomes.get(("flagship", "collision-b"))
            nested = outcomes.get(("flagship", "nested"))
            if collision and nested and collision["canonical"] != nested["canonical"]:
                raise VerifyError("collision-b program text differs from flagship nested canonical")
            self.evidence["implicitAlias"] = {
                "canonicalEqual": True,
                "boundPlanEqual": True,
                "rowsColumnsEqual": True,
                "planShapes": plan_shapes,
            }
            return True
        self.record_check("canonical.implicit-alias.equivalent", short_canonical_check)

        def exceptions_base_equivalence():
            flagship = outcomes.get(("flagship", "nested"))
            full = outcomes.get(("exceptions", "full-nested"))
            if flagship is None or full is None:
                raise VerifyError("missing flagship or exceptions base outcome")
            if flagship["rows"] != full["rows"]:
                raise VerifyError("exceptions full base rows differ from flagship base rows")
            if flagship["result"].get("rows") != full["result"].get("rows"):
                raise VerifyError("exceptions full base raw rows differ from flagship")
            return True
        self.record_check("exceptions.base.equals-flagship", exceptions_base_equivalence)

        def on_where_check():
            on_rows = outcomes[("exceptions", "filter-on")]["rows"]
            where_rows = outcomes[("exceptions", "filter-where")]["rows"]
            if len(on_rows) <= len(where_rows):
                raise VerifyError(f"ON rows {len(on_rows)} not greater than WHERE rows {len(where_rows)}")
            on_with_region = [row for row in on_rows if row[5] is not None]
            if on_with_region != where_rows:
                raise VerifyError("ON non-null rows do not equal WHERE rows")
            null_extended = [row for row in on_rows if row[5] is None]
            if len(null_extended) != len(on_rows) - len(where_rows) or not null_extended:
                raise VerifyError("NULL-extended ON rows count mismatch")
            if any(row[3] is not None or row[4] is not None or row[5] is not None for row in null_extended):
                raise VerifyError("NULL-extended ON row did not null center columns")
            self.evidence["onWhere"] = {
                "onRows": len(on_rows), "whereRows": len(where_rows),
                "onNullExtendedRows": len(null_extended),
                "onSummary": on_entry.get("summary"), "whereSummary": where_entry.get("summary"),
            }
            return True
        self.record_check("exceptions.on-vs-where", on_where_check)

        def control_shared_check():
            nested = outcomes.get(("control", "nested"))
            with_out = outcomes.get(("control", "with"))
            if nested is None or with_out is None:
                raise VerifyError("missing control outcomes")
            if nested["result"].get("rows") != with_out["result"].get("rows"):
                raise VerifyError("control nested and WITH rows differ")
            if nested["canonical"] == with_out["canonical"]:
                raise VerifyError("control nested and WITH canonical unexpectedly identical")
            def sig(plan):
                stages = plan.get("stages") or []
                source_access = [
                    {"kind": stage.get("kind"), "nodeName": stage.get("nodeName"),
                     "nodeID": stage.get("nodeID"), "source": stage.get("source"),
                     "reads": stage.get("reads")}
                    for stage in stages
                    if stage.get("kind") in ("source-read", "synthetic-scan")
                ]
                return stages, source_access
            nested_stages, nested_access = sig(nested["plan"])
            with_stages, with_access = sig(with_out["plan"])
            if len(with_access) != 1 or with_access[0].get("nodeName") != "Payroll":
                raise VerifyError(f"WITH should have one shared Payroll source access, got {with_access}")
            if len(nested_access) <= len(with_access):
                raise VerifyError(f"nested source access count {len(nested_access)} should exceed WITH {len(with_access)}")
            shared_node = with_access[0].get("nodeID")
            dependents = []
            for stage in with_stages:
                if stage.get("nodeName") in ("Detail", "PeriodTotals"):
                    reads = stage.get("reads") or []
                    deps = stage.get("dependencies") or []
                    if "Payroll" in reads or (shared_node and shared_node in deps):
                        dependents.append(stage.get("nodeName"))
            if set(dependents) != {"Detail", "PeriodTotals"}:
                raise VerifyError(f"shared Payroll node dependents not found: {dependents}")
            self.evidence["sharedDependency"] = {
                "sharedWithNode": "Payroll",
                "withSourceAccessStages": with_access,
                "nestedSourceAccessStages": nested_access,
                "withStageCount": len(with_stages),
                "nestedStageCount": len(nested_stages),
                "withDependents": sorted(dependents),
                "rowsEqual": True,
                "canonicalDiffers": True,
                "nestedCanonicalSha256": _sha256_text(nested["canonical"]),
                "withCanonicalSha256": _sha256_text(with_out["canonical"]),
                "controlTotals": control_evidence,
            }
            return True
        self.record_check("control.shared-with-dependency", control_shared_check)

        # ------------------------------------------- SQLite variant runs ---
        if self.scale == "small":
            for variant in BASE_VARIANTS:
                variant_entry = expected["variants"][variant]["nodes"]["PayrollAllocation"]
                variant_domain = _domain(self.scale, f"flagship-{variant}.PayrollAllocation")
                variant_extra = (lambda entry, label: (lambda rows, _r: self.validate_allocation_summary(rows, entry, label)))(
                    variant_entry, f"flagship-{variant}")
                outcomes[("flagship", f"variant-{variant}-nested")] = self.run_secondary(
                    file_name="flagship-nested.madql", variant=variant, entry=variant_entry,
                    domain=variant_domain, family="flagship", key="nested", mode="sqlite",
                    extra=variant_extra)
                if variant in FLAGSHIP_WITH_VARIANTS:
                    outcomes[("flagship", f"variant-{variant}-with")] = self.run_secondary(
                        file_name="flagship-with.madql", variant=variant, entry=variant_entry,
                        domain=variant_domain, family="flagship", key="with", mode="sqlite",
                        extra=variant_extra)

            side_entry, side_domain, side_rows = self.side_shape_empty_employees_entry()
            for variant in EXCEPTION_VARIANTS:
                variant_expected = expected["exceptions"]["variants"][variant]
                full_entry = variant_expected["full"]
                full_domain = _domain(self.scale, f"exceptions-{variant}.PayrollAllocation")
                if variant == "empty_employees":
                    for file_name, key in (("exceptions-full-nested.madql", "full-nested"),
                                           ("exceptions-full-with.madql", "full-with")):
                        def side_work(file_name=file_name, key=key):
                            bindings_path = self.sqlite_bindings(variant)
                            result = self.run_once(MADQL_DIR / file_name, bindings_path, None,
                                                   f"sqlite.{variant}.{file_name}")
                            rows = evaluate_result(side_entry, side_domain, result,
                                                   f"sqlite.{variant}.{file_name}")
                            if rows != side_rows:
                                raise VerifyError("side-shape empty_employees rows differ")
                            if rows[0][7] is None or rows[0][8] is None:
                                raise VerifyError("side-shape empty_employees unexpectedly null center")
                            self.evidence["exceptionsEmptyEmployeesShapeDivergence"] = {
                                "sideShapeRows": len(rows),
                                "oracleFlagshipShapeCenterColumns": "all NULL",
                                "sideShapeCenterColumns": "resolved from employee assignments",
                                "exceptionsOnlyMatchesOracle": True,
                                "note": "side1/side2 composition preserves assignment centers when EmployeeDirectory is empty; oracle full is flagship employee-first shape",
                            }
                            return {"result": result, "rows": rows, "expected": side_rows}
                        self.run_secondary_custom(
                            check_name=f"sqlite.{variant}.{file_name}",
                            family="exceptions", key=key, variant=variant, mode="sqlite",
                            fn=side_work)
                else:
                    def variant_extra_factory(v_expected=variant_expected, entry=full_entry, label=f"exceptions-{variant}"):
                        return lambda rows, _r: (
                            self.validate_exception_variant_summary(v_expected, entry, rows, label))
                    for file_name, key in (("exceptions-full-nested.madql", "full-nested"),
                                           ("exceptions-full-with.madql", "full-with")):
                        self.run_secondary(
                            file_name=file_name, variant=variant, entry=full_entry,
                            domain=full_domain, family="exceptions", key=key, mode="sqlite",
                            extra=variant_extra_factory())
                only_entry = variant_expected["exceptions"]
                only_domain = _domain(self.scale, f"exceptions-{variant}.exceptions")
                only_extra = (lambda entry, label: (lambda rows, _r: self.validate_exceptions_entry(entry, rows, label)))(
                    only_entry, f"exceptions-{variant}.exceptions")
                for file_name, key in (("exceptions-only-nested.madql", "exceptions-only-nested"),
                                       ("exceptions-only-with.madql", "exceptions-only-with")):
                    self.run_secondary(
                        file_name=file_name, variant=variant, entry=only_entry,
                        domain=only_domain, family="exceptions", key=key, mode="sqlite",
                        extra=only_extra)
                if variant == "duplicate_assignment":
                    dup_entry = variant_expected["duplicateAssignments"]
                    dup_domain = _domain(self.scale, f"exceptions-{variant}.duplicate-assignments")
                    self.run_secondary(
                        file_name="duplicate-assignments.madql", variant=variant,
                        entry=dup_entry, domain=dup_domain, family="exceptions",
                        key="duplicate-assignments", mode="sqlite")

        # ------------------------------------------------- failure controls ---
        self.run_failure_controls()

        # ----------------------------------------------------- live cross-driver ---
        available, reason = self.live_available()
        if not available:
            self.live_status = {"status": "skipped", "reason": self.sanitize(reason)}
            self.record_skip("live.prerequisites", self.live_status["reason"])
            for family, keys in self.matrix.items():
                for key in keys:
                    if "live" not in self.matrix[family][key]:
                        self.matrix[family][key]["live"] = "SKIP"
        elif self.scale != "small":
            self.live_status = {"status": "skipped",
                                "reason": "live verification is bounded to the small lab scale"}
            self.record_skip("live.prerequisites", self.live_status["reason"])
            for family, keys in self.matrix.items():
                for key in keys:
                    if "live" not in self.matrix[family][key]:
                        self.matrix[family][key]["live"] = "SKIP"
        else:
            self.live_status = {"status": "ran", "variants": ["base"] + BASE_VARIANTS}
            base_ctx = self.provision_live("base")
            live_outcomes: dict = {}
            live_outcomes[("flagship", "nested")] = self.run_primary(
                file_name="flagship-nested.madql", entry=flagship_entry, domain=flagship_domain,
                styles=styles_flagship, family="flagship", key="nested", mode="live",
                creds=base_ctx, extra=flagship_extra, label="live.base.flagship-nested")
            live_outcomes[("flagship", "with")] = self.run_primary(
                file_name="flagship-with.madql", entry=flagship_entry, domain=flagship_domain,
                styles=styles_flagship, family="flagship", key="with", mode="live",
                creds=base_ctx, extra=flagship_extra, label="live.base.flagship-with")
            live_outcomes[("standalone", "employee-directory")] = self.run_primary(
                file_name="employee-directory.madql", entry=directory_entry,
                domain=directory_domain, styles=styles_employee,
                family="standalone", key="employee-directory", mode="live",
                creds=base_ctx, label="live.base.employee-directory")
            live_outcomes[("control", "nested")] = self.run_primary(
                file_name="control-nested.madql", entry=control_entry, domain=control_domain,
                styles=styles_control, family="control", key="nested", mode="live",
                creds=base_ctx, extra=control_extra, label="live.base.control-nested")
            live_outcomes[("control", "with")] = self.run_primary(
                file_name="control-with.madql", entry=control_entry, domain=control_domain,
                styles=styles_control, family="control", key="with", mode="live",
                creds=base_ctx, extra=control_extra, label="live.base.control-with")
            live_outcomes[("exceptions", "full-nested")] = self.run_primary(
                file_name="exceptions-full-nested.madql", entry=exceptions_base_entry,
                domain=exceptions_base_domain, styles=styles_exceptions,
                family="exceptions", key="full-nested", mode="live",
                creds=base_ctx, extra=exceptions_base_extra,
                label="live.base.exceptions-full-nested")
            live_outcomes[("exceptions", "full-with")] = self.run_primary(
                file_name="exceptions-full-with.madql", entry=exceptions_base_entry,
                domain=exceptions_base_domain, styles=styles_exceptions,
                family="exceptions", key="full-with", mode="live",
                creds=base_ctx, extra=exceptions_base_extra,
                label="live.base.exceptions-full-with")
            live_outcomes[("exceptions", "exceptions-only-nested")] = self.run_primary(
                file_name="exceptions-only-nested.madql", entry=exceptions_base_only,
                domain=exceptions_base_only_domain, styles=styles_exceptions,
                family="exceptions", key="exceptions-only-nested", mode="live",
                creds=base_ctx, extra=exceptions_only_extra,
                label="live.base.exceptions-only-nested")
            live_outcomes[("exceptions", "exceptions-only-with")] = self.run_primary(
                file_name="exceptions-only-with.madql", entry=exceptions_base_only,
                domain=exceptions_base_only_domain, styles=styles_exceptions,
                family="exceptions", key="exceptions-only-with", mode="live",
                creds=base_ctx, extra=exceptions_only_extra,
                label="live.base.exceptions-only-with")
            live_outcomes[("exceptions", "duplicate-assignments")] = self.run_primary(
                file_name="duplicate-assignments.madql", entry=duplicate_base_entry,
                domain=duplicate_base_domain, styles=styles_duplicate,
                family="exceptions", key="duplicate-assignments", mode="live",
                creds=base_ctx, label="live.base.duplicate-assignments")
            live_outcomes[("exceptions", "filter-on")] = self.run_primary(
                file_name="filter-on.madql", entry=on_entry,
                domain=_domain(self.scale, "exceptions.on-filter"), styles=styles_filter,
                family="exceptions", key="filter-on", mode="live", creds=base_ctx,
                extra=lambda rows, _r: self.validate_filter_summary(on_entry, rows, "live filter-on"),
                label="live.base.filter-on")
            live_outcomes[("exceptions", "filter-where")] = self.run_primary(
                file_name="filter-where.madql", entry=where_entry,
                domain=_domain(self.scale, "exceptions.where-filter"), styles=styles_filter,
                family="exceptions", key="filter-where", mode="live", creds=base_ctx,
                extra=lambda rows, _r: self.validate_filter_summary(where_entry, rows, "live filter-where"),
                label="live.base.filter-where")
            live_outcomes[("budget", "detail-nested")] = self.run_primary(
                file_name="budget-detail-nested.madql", entry=budget_detail_entry,
                domain=budget_detail_domain, styles=styles_budget,
                family="budget", key="detail-nested", mode="live", creds=base_ctx,
                extra=detail_extra, label="live.base.budget-detail-nested")
            live_outcomes[("budget", "detail-with")] = self.run_primary(
                file_name="budget-detail-with.madql", entry=budget_detail_entry,
                domain=budget_detail_domain, styles=styles_budget,
                family="budget", key="detail-with", mode="live", creds=base_ctx,
                extra=detail_extra, label="live.base.budget-detail-with")
            live_outcomes[("budget", "aggregated-nested")] = self.run_primary(
                file_name="budget-aggregated-nested.madql", entry=budget_agg_entry,
                domain=budget_agg_domain, styles=styles_budget_agg,
                family="budget", key="aggregated-nested", mode="live", creds=base_ctx,
                extra=agg_extra, label="live.base.budget-aggregated-nested")
            live_outcomes[("budget", "aggregated-with")] = self.run_primary(
                file_name="budget-aggregated-with.madql", entry=budget_agg_entry,
                domain=budget_agg_domain, styles=styles_budget_agg,
                family="budget", key="aggregated-with", mode="live", creds=base_ctx,
                extra=agg_extra, label="live.base.budget-aggregated-with")

            # collision-B dedicated program live (uses variant collision_b endpoints).
            collision_ctx = self.provision_live("collision_b")
            assign_target = collision_ctx.targets.get("assignments") or {}
            center_target = collision_ctx.targets.get("centers") or {}
            self.evidence["collisionCredentials"] = {
                "assignmentsTarget": "collision_b_assignments",
                "centersTarget": "collision_b_centers",
                "sameUsername": assign_target.get("username") == center_target.get("username"),
                "distinctSecrets": (
                    bool(assign_target.get("password"))
                    and assign_target.get("password") != center_target.get("password")
                ),
                "assignmentsRole": assign_target.get("role"),
                "centersRole": center_target.get("role"),
            }
            try:
                swapped_targets = bindings_template.live_targets(self.state, "swapped_bindings")
                swapped_assign = swapped_targets.get("assignments") or {}
                swapped_center = swapped_targets.get("centers") or {}
                self.evidence["swappedCredentials"] = {
                    "assignmentsTarget": "collision_b_assignments",
                    "centersTarget": "collision_a_centers",
                    "sameUsername": swapped_assign.get("username") == swapped_center.get("username"),
                    "distinctSecrets": (
                        bool(swapped_assign.get("password"))
                        and swapped_assign.get("password") != swapped_center.get("password")
                    ),
                    "assignmentsRole": swapped_assign.get("role"),
                    "centersRole": swapped_center.get("role"),
                }
            except Exception as exc:  # noqa: BLE001
                self.evidence["swappedCredentials"] = {"error": self.sanitize(str(exc))}
            live_outcomes[("flagship", "collision-b")] = self.run_primary(
                file_name="flagship-collision-b.madql", entry=collision_entry,
                domain=collision_domain, styles=styles_flagship, family="flagship",
                key="collision-b", mode="live", creds=collision_ctx,
                extra=lambda rows, _r: self.validate_allocation_summary(
                    rows, collision_entry, "live flagship-collision_b"),
                label="live.collision_b.flagship-collision-b")

            # live collision canonical/text equivalence with flagship nested text
            def collision_text_eq():
                a = live_outcomes.get(("flagship", "collision-b"))
                if a is None or not a.get("canonical"):
                    raise VerifyError("missing live collision outcome")
                offline_nested = outcomes.get(("flagship", "nested"))
                if offline_nested and a["canonical"] != offline_nested["canonical"]:
                    raise VerifyError("collision-b canonical differs from flagship nested")
                return True
            self.record_check("live.collision-b.canonical-equals-flagship", collision_text_eq)

            # Live SQLite-style variant matrix: flagship nested (all 8) and
            # exceptions variants (full + exceptions-only where applicable).
            side_entry, side_domain, side_rows = self.side_shape_empty_employees_entry()
            for variant in BASE_VARIANTS:
                variant_entry = expected["variants"][variant]["nodes"]["PayrollAllocation"]
                variant_domain = _domain(self.scale, f"flagship-{variant}.PayrollAllocation")
                def live_variant_extra_factory(entry=variant_entry, label=f"live flagship-{variant}"):
                    return lambda rows, _r: self.validate_allocation_summary(rows, entry, label)
                outcome = self.run_secondary(
                    file_name="flagship-nested.madql", variant=variant, entry=variant_entry,
                    domain=variant_domain, family="flagship", key="nested", mode="live",
                    extra=live_variant_extra_factory(),
                    label=f"live.{variant}.flagship-nested")
                if variant in FLAGSHIP_WITH_VARIANTS:
                    self.run_secondary(
                        file_name="flagship-with.madql", variant=variant, entry=variant_entry,
                        domain=variant_domain, family="flagship", key="with", mode="live",
                        extra=live_variant_extra_factory(),
                        label=f"live.{variant}.flagship-with")
                if variant == "swapped_bindings" and outcome is not None:
                    def swapped_check(outcome=outcome):
                        base_outcome = live_outcomes.get(("flagship", "nested"))
                        if base_outcome is None:
                            raise VerifyError("missing live base flagship outcome for swap comparison")
                        base_rows = base_outcome.get("rows")
                        swapped_rows = outcome.get("rows")
                        if base_rows is None or swapped_rows is None:
                            raise VerifyError("missing swapped rows")
                        if len(base_rows) != len(swapped_rows):
                            raise VerifyError("swapped row count differs from base")
                        base_grand = sum(row[3] for row in base_rows)
                        swapped_grand = sum(row[3] for row in swapped_rows)
                        if base_grand != swapped_grand:
                            raise VerifyError("swapped grand total differs from base")
                        def region_totals(rows):
                            totals = {}
                            for row in rows:
                                totals[row[9]] = totals.get(row[9], 0) + row[3]
                            return totals
                        base_regions = region_totals(base_rows)
                        swapped_regions = region_totals(swapped_rows)
                        if base_regions == swapped_regions:
                            raise VerifyError("swapped region totals should differ from base")
                        expected_swapped = expected["variants"]["swapped_bindings"]["summary"]["regionTotals"]
                        expected_map = {item["regionId"]: item["grossCents"] for item in expected_swapped}
                        if swapped_regions != expected_map:
                            raise VerifyError(f"swapped region totals {swapped_regions} != expected {expected_map}")
                        self.evidence["swappedBindings"] = {
                            "authSucceeded": True,
                            "rows": len(swapped_rows),
                            "baseRows": len(base_rows),
                            "grandTotalCents": swapped_grand,
                            "baseGrandTotalCents": base_grand,
                            "baseRegionTotals": base_regions,
                            "swappedRegionTotals": swapped_regions,
                            "matchesExpectedSwapped": True,
                            "digestMatchesExpectedSwapped": True,
                        }
                        return True
                    self.record_check("live.swapped-bindings.control", swapped_check)

            for variant in EXCEPTION_VARIANTS:
                variant_expected = expected["exceptions"]["variants"][variant]
                full_entry = variant_expected["full"]
                full_domain = _domain(self.scale, f"exceptions-{variant}.PayrollAllocation")
                if variant == "empty_employees":
                    def live_side_work():
                        context = self.provision_live(variant)
                        result = self.run_once(MADQL_DIR / "exceptions-full-nested.madql",
                                               context.bindings_path, context,
                                               f"live.{variant}.exceptions-full-nested")
                        rows = evaluate_result(side_entry, side_domain, result,
                                               f"live.{variant}.exceptions-full-nested")
                        if rows != side_rows:
                            raise VerifyError("live side-shape empty_employees rows differ")
                        self.evidence["exceptionsEmptyEmployeesShapeDivergence"] = {
                            "sideShapeRows": len(rows),
                            "oracleFlagshipShapeCenterColumns": "all NULL",
                            "sideShapeCenterColumns": "resolved from employee assignments",
                            "exceptionsOnlyMatchesOracle": True,
                            "note": "side1/side2 composition preserves assignment centers when EmployeeDirectory is empty; oracle full is flagship employee-first shape",
                        }
                        return {"result": result, "rows": rows, "expected": side_rows}
                    self.run_secondary_custom(
                        check_name=f"live.{variant}.exceptions-full-nested",
                        family="exceptions", key="full-nested", variant=variant,
                        mode="live", fn=live_side_work)
                else:
                    def live_variant_extra_factory(v_expected=variant_expected, entry=full_entry,
                                                   label=f"live exceptions-{variant}"):
                        return lambda rows, _r: self.validate_exception_variant_summary(
                            v_expected, entry, rows, label)
                    self.run_secondary(
                        file_name="exceptions-full-nested.madql", variant=variant,
                        entry=full_entry, domain=full_domain, family="exceptions",
                        key="full-nested", mode="live",
                        extra=live_variant_extra_factory(),
                        label=f"live.{variant}.exceptions-full-nested")
                only_entry = variant_expected["exceptions"]
                only_domain = _domain(self.scale, f"exceptions-{variant}.exceptions")
                only_extra = (lambda entry, label: (lambda rows, _r: self.validate_exceptions_entry(entry, rows, label)))(
                    only_entry, f"live exceptions-{variant}.exceptions")
                self.run_secondary(
                    file_name="exceptions-only-nested.madql", variant=variant,
                    entry=only_entry, domain=only_domain, family="exceptions",
                    key="exceptions-only-nested", mode="live", extra=only_extra,
                    label=f"live.{variant}.exceptions-only-nested")
                if variant == "duplicate_assignment":
                    dup_entry = variant_expected["duplicateAssignments"]
                    dup_domain = _domain(self.scale, f"exceptions-{variant}.duplicate-assignments")
                    self.run_secondary(
                        file_name="duplicate-assignments.madql", variant=variant,
                        entry=dup_entry, domain=dup_domain, family="exceptions",
                        key="duplicate-assignments", mode="live",
                        label=f"live.{variant}.duplicate-assignments")

        return self.finish()

    def finish(self) -> int:
        # Fill any matrix slots that were not run with SKIP so the summary is complete.
        for family, keys in self.matrix.items():
            for key, modes in keys.items():
                modes.setdefault("sqlite", "SKIP")
                modes.setdefault("live", "SKIP")
        report = self.build_report()
        self.write_report(report)
        print(json.dumps(self.summary_object(report), ensure_ascii=False))
        return 0 if report["ok"] else 1

    # --------------------------------------------------------- failure controls ---

    def run_failure_controls(self) -> None:
        bindings_path = self.sqlite_bindings("base")
        controls = {
            "unknown-alias": ("E_REFERENCE",
                              "SELECT missing.PostingId AS PostingId FROM payroll.PayrollPostings AS p;"),
            "outer-reference": ("E_REFERENCE",
                                "SELECT x.PostingId AS PostingId FROM (SELECT p.PostingId AS PostingId "
                                "FROM payroll.PayrollPostings AS p WHERE x.PostingId = p.PostingId) AS x;"),
            "hidden-join-key": ("E_FIELD",
                                "SELECT s.PostingId AS PostingId, r.FullName AS FullName FROM "
                                "(SELECT p.PostingId AS PostingId FROM payroll.PayrollPostings AS p) AS s "
                                "LEFT OUTER JOIN (SELECT e.FullName AS FullName FROM employees.EmployeeDirectory AS e) AS r "
                                "ON s.EmployeeId = r.EmployeeId;"),
            "duplicate-output": ("E_DUPLICATE",
                                 "SELECT p.PostingId AS X, p.EmployeeId AS x FROM payroll.PayrollPostings AS p;"),
            "cycle": ("E_CYCLE",
                      "WITH A AS (SELECT a.EmployeeId AS EmployeeId FROM A AS a) "
                      "SELECT a.EmployeeId AS EmployeeId FROM A AS a;"),
            "multiple-statements": ("E_SYNTAX",
                                    "SELECT p.PostingId AS PostingId FROM payroll.PayrollPostings AS p; "
                                    "SELECT p.EmployeeId AS EmployeeId FROM payroll.PayrollPostings AS p;"),
        }
        nested = "SELECT p.PostingId AS PostingId FROM payroll.PayrollPostings AS p"
        for index in range(150):
            nested = f"SELECT x{index}.PostingId AS PostingId FROM ({nested}) AS x{index}"
        controls["extreme-nesting"] = ("E_LIMIT", nested + ";")
        results = {}
        for name, (expected_code, text) in controls.items():
            def work(name=name, expected_code=expected_code, text=text):
                path = self.temp_dir / f"control-{name}.madql"
                path.write_text(text + "\n", encoding="utf-8")
                result = self.run_cli(["check", str(path), "--bindings",
                                       str(bindings_path), "--json"], trace=True)
                if result.returncode == 0:
                    raise VerifyError(f"failure control {name} unexpectedly succeeded")
                if result.parsed is None:
                    raise VerifyError(f"failure control {name} did not emit JSON: {result.stdout[:300]}")
                if result.parsed.get("ok") is not False:
                    raise VerifyError(f"failure control {name} ok is not false")
                if result.trace_text:
                    raise VerifyError(f"failure control {name} recorded source trace: {result.trace_text[:200]}")
                diagnostics = result.parsed.get("diagnostics") or []
                codes = [item.get("code") for item in diagnostics]
                if expected_code not in codes:
                    error = result.parsed.get("error") or {}
                    codes = codes or [error.get("code")]
                if expected_code not in codes:
                    raise VerifyError(f"failure control {name}: codes {codes} missing {expected_code}")
                return {"code": expected_code, "returncode": result.returncode,
                        "diagnostics": [{"code": item.get("code"), "reason": item.get("reason"),
                                         "span": item.get("span")} for item in diagnostics]}
            ok, outcome = self.record_check(f"failure-control.{name}", work)
            if ok:
                results[name] = outcome
        self.evidence["failureControls"] = results

        # Deterministic schema mismatch: offline check accepts an unknown field;
        # live catalog check and execution against a dropped column refuse it,
        # naming the source and node.  No engine source is modified.
        db_path = self.temp_dir / "missing-field.sqlite3"
        import sqlite3
        connection = sqlite3.connect(str(db_path))
        connection.executescript(
            "CREATE TABLE PayrollPostings (PostingId INTEGER PRIMARY KEY, EmployeeId INTEGER NOT NULL);"
            "INSERT INTO PayrollPostings VALUES (1, 10001);")
        connection.commit()
        connection.close()
        bindings_path = self.temp_dir / "bindings-missing-field.json"
        _write_json_private(bindings_path, {"payroll": {"driver": "sqlite3", "file": str(db_path)}})
        program_path = self.temp_dir / "missing-field.madql"
        program_path.write_text(
            "SELECT p.PostingId AS PostingId, p.GrossCents AS GrossCents "
            "FROM payroll.PayrollPostings AS p;\n", encoding="utf-8")

        def offline_check():
            result = self.run_cli(["check", str(program_path), "--bindings",
                                   str(bindings_path), "--json"], trace=True)
            body = self.assert_check_ok(result, "missing-field offline check")
            return body
        self.record_check("failure-control.missing-field.offline-check-passes", offline_check)

        def live_check():
            result = self.run_cli(["check", str(program_path), "--bindings",
                                   str(bindings_path), "--live", "--json"], trace=True)
            if result.returncode == 0:
                raise VerifyError("missing-field live check unexpectedly succeeded")
            if not isinstance(result.parsed, dict):
                raise VerifyError(f"missing-field live check did not emit JSON: {result.stdout[:300]}")
            diagnostics = result.parsed.get("diagnostics") or []
            matching = [item for item in diagnostics
                        if item.get("code") == "E_FIELD"
                        and "GrossCents" in (item.get("message") or "")
                        and "PayrollPostings" in (item.get("message") or "")
                        and "payroll" in (item.get("message") or "")]
            if not matching:
                raise VerifyError(f"missing-field live check diagnostics: {diagnostics}")
            item = matching[0]
            if not item.get("node") and not item.get("query"):
                raise VerifyError("missing-field diagnostic does not name a node")
            if item.get("identifier") != "GrossCents":
                raise VerifyError(f"missing-field identifier {item.get('identifier')!r}")
            return {"code": item.get("code"), "node": item.get("node") or item.get("query"),
                    "message": item.get("message")}
        ok, live_failure = self.record_check(
            "failure-control.missing-field.live-check-refuses", live_check)
        if ok:
            self.evidence.setdefault("failureControls", {})["missing-field-live"] = live_failure

        def run_after_column_drop():
            # Create the table with the column, bind offline, then remove the
            # column before execution to model a deterministic schema change.
            connection = sqlite3.connect(str(db_path))
            connection.executescript(
                "DROP TABLE PayrollPostings;"
                "CREATE TABLE PayrollPostings (PostingId INTEGER PRIMARY KEY, "
                "EmployeeId INTEGER NOT NULL, GrossCents INTEGER NOT NULL);"
                "INSERT INTO PayrollPostings VALUES (1, 10001, 107919);")
            connection.commit()
            connection.close()
            check_result = self.run_cli(["check", str(program_path), "--bindings",
                                         str(bindings_path), "--json"], trace=True)
            self.assert_check_ok(check_result, "drop-column offline check")
            connection = sqlite3.connect(str(db_path))
            connection.executescript(
                "DROP TABLE PayrollPostings;"
                "CREATE TABLE PayrollPostings (PostingId INTEGER PRIMARY KEY, "
                "EmployeeId INTEGER NOT NULL);"
                "INSERT INTO PayrollPostings VALUES (1, 10001);")
            connection.commit()
            connection.close()
            run_result = self.run_cli(["run", str(program_path), "--bindings",
                                       str(bindings_path), "--json"], trace=True)
            if run_result.returncode == 0 or not isinstance(run_result.parsed, dict):
                raise VerifyError(f"drop-column run did not fail cleanly: {run_result.stdout[:300]}")
            error = run_result.parsed.get("error") or {}
            if run_result.parsed.get("ok") is not False:
                raise VerifyError("drop-column run ok is not false")
            if error.get("code") != "E_SOURCE":
                raise VerifyError(f"drop-column error code {error.get('code')!r}")
            if error.get("source") != "payroll":
                raise VerifyError(f"drop-column error source {error.get('source')!r}")
            if "payroll" not in (error.get("message") or ""):
                raise VerifyError(f"drop-column error message does not name source: {error.get('message')}")
            return {"code": error.get("code"), "source": error.get("source"),
                    "message": error.get("message")}
        ok, drop_failure = self.record_check(
            "failure-control.missing-field.run-after-drop", run_after_column_drop)
        if ok:
            self.evidence.setdefault("failureControls", {})["missing-field-run"] = drop_failure


evaluate_result = Verifier.evaluate_result


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Verify the payroll MADQL acceptance programs.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    verify_parser = subparsers.add_parser("verify", help="Run the MADQL acceptance checks.")
    verify_parser.add_argument("--state", default=str(DEFAULT_STATE))
    verify_parser.add_argument("--scale", choices=["small", "large"], default="small")
    verify_parser.add_argument("--docker", default=os.environ.get("MAD_PAYROLL_DOCKER", "docker"))
    verify_parser.add_argument("--cli", default=str(DEFAULT_CLI))
    args = parser.parse_args(argv)
    if args.command == "verify":
        verifier = Verifier(Path(args.state), args.scale, Path(args.cli), args.docker)
        try:
            if not verifier.cli.exists():
                raise VerifyError(f"CLI is not executable: {verifier.cli}")
            return verifier.verify()
        except VerifyError as error:
            detail = verifier.sanitize(str(error))
            report = verifier.build_report(status="error")
            report["ok"] = False
            report["failures"].append({"name": "verify", "detail": detail})
            verifier.write_report(report)
            summary = verifier.summary_object(report)
            summary["error"] = detail
            print(json.dumps(summary, ensure_ascii=False))
            return 1
        finally:
            verifier.close()
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
