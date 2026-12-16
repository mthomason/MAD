#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""MADQL acceptance verification for the payroll lab.

Runs the shipped payroll MADQL programs under `TestDatabase/payroll/madql/`
against the generated SQLite fixtures and, for the small scale, when the
disposable lab servers are reachable, against the live MySQL / PostgreSQL /
SQL Server targets.  Every observed result is compared with the independent
oracle in `expected-<scale>.json` (ordered columns, typed rows, SHA-256
digest, preview and summary totals), the direct SQLite ledger reference, or
deterministic edge-case expectations.

Additional acceptance families cover:

* the six-source, four-level shared ledger graph (`ledger-nested.madql` and
  `ledger-with.madql`) in verbose nested SELECT and WITH forms across base,
  variant, and live targets, with plan source-access and runtime shared-node
  evidence;
* a deterministic synthetic fixture exercising nested/WITH equivalence for
  NULLs, duplicate and missing matches, inner/left/right/full joins, exact
  decimals, unsafe integers, aggregates, ordering, filtering before/after
  composition, alias shadowing, and hidden order keys;
* canonical re-emission round-trips, partial-leaf failure atomicity, and a
  native-harness check that every live ledger source uses its own credential
  identity and session.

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
import sqlite3
import subprocess
import sys
import tempfile
import time
from collections import Counter
from dataclasses import dataclass
from decimal import Decimal, ROUND_HALF_UP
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

DECIMAL_COLUMNS = {
    "GrossAmount", "PeriodGrossAmount", "BudgetAmount",
    "Amount", "CreditLimit", "Factor", "WeightedAmount", "ExtraValue",
    "AmountOrZero", "PeriodAmount", "AverageAmount", "MinAmount", "MaxAmount",
}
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

LEDGER_COLUMNS = [
    "PostingId", "EmployeeId", "PayPeriod", "PeriodName", "GrossCents",
    "GrossAmount", "FullName", "HireDate", "CostCenterId", "CenterName",
    "RegionId", "RegionName", "BudgetCents", "BudgetAmount",
    "PeriodPostingRows", "PeriodGrossCents", "PeriodGrossAmount",
]
LEDGER_DETERMINISTIC_TOTALS = {
    "small": 299450090,
    "large": 149998513733,
}
EDGE_SAFE_INTEGER_LIMIT = 9007199254740991

EDGE_ENTRIES = [
    (1, 10, "2026-01", "100.10", 2, "a", 9007199254740993),
    (2, 10, "2026-01", "0.05", 3, None, -9007199254740993),
    (3, 20, "2026-02", None, 1, "b", 42),
    (4, None, "2026-01", "50.00", None, "", 0),
    (5, 99, "2026-02", "-10.25", 4, "B", None),
    (6, 10, "2026-02", "0.00", 0, "a", 1),
    (7, 30, None, "9999999999.99", 5, "c", 9223372036854775807),
    (8, 40, "2026-03", None, 2, "Z", -1),
]
EDGE_ACCOUNTS = [
    (10, "Ten", "North", "1000.00"),
    (10, "Ten Duplicate", "North", "1000.00"),
    (20, "Twenty", None, "50.00"),
    (30, "Thirty", "South", None),
    (40, "Forty", "West", "0.00"),
    (None, "No Account", None, "7.50"),
]
EDGE_RATES = [
    ("North", "1.0500"),
    ("South", "0.9500"),
    (None, "2.0000"),
]
EDGE_PERIODS = [
    ("2026-01", "January 2026"),
    ("2026-02", "February 2026"),
]
EDGE_LEFT_KEYS = [
    (1, "A", "10.00"),
    (2, "A", "20.00"),
    (3, "B", None),
    (4, None, "5.00"),
    (5, "D", "0.00"),
]
EDGE_RIGHT_KEYS = [
    ("A", "a1", 1),
    ("A", "a2", 2),
    ("B", None, 3),
    ("C", "c1", None),
    (None, "null", 9),
]
EDGE_EXTRA_KEYS = [
    ("A", "alpha", "1.25"),
    ("A", "alpha2", "1.25"),
    ("C", "gamma", None),
    ("D", "delta", "0.00"),
    (None, "none", "2.50"),
]
EDGE_SEMANTICS_COLUMNS = [
    ("EntryId", "Integer", "number"),
    ("AccountId", "Integer", "number"),
    ("Period", "String", "string"),
    ("PeriodLabel", "String", "string"),
    ("Amount", "Number", "decimal-string"),
    ("Units", "Integer", "number"),
    ("Note", "String", "string"),
    ("AccountName", "String", "string"),
    ("Region", "String", "string"),
    ("CreditLimit", "Number", "decimal-string"),
    ("Factor", "Number", "decimal-string"),
    ("WeightedAmount", "Number", "decimal-string"),
    ("EntryState", "String", "string"),
    ("NoteLabel", "String", "string"),
    ("BigCents", "Integer", "number"),
    ("PeriodRows", "Integer", "number"),
    ("DistinctAccounts", "Integer", "number"),
    ("AmountCount", "Integer", "number"),
    ("PeriodAmount", "Number", "decimal-string"),
    ("AverageAmount", "Number", "decimal-string"),
    ("MinAmount", "Number", "decimal-string"),
    ("MaxAmount", "Number", "decimal-string"),
    ("PeriodUnits", "Number", "decimal-string"),
]
EDGE_JOINS_COLUMNS = [
    ("Id", "Integer", "number"),
    ("LeftCode", "String", "string"),
    ("RightTag", "String", "string"),
    ("RightWeight", "Integer", "number"),
    ("ExtraLabel", "String", "string"),
    ("ExtraValue", "Number", "decimal-string"),
    ("AmountOrZero", "Number", "decimal-string"),
    ("JoinState", "String", "string"),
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
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_name(path.name + ".tmp")
    payload = (json.dumps(data, ensure_ascii=False, indent="\t") + "\n").encode("utf-8")
    fd = os.open(str(temporary), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        os.write(fd, payload)
        os.fchmod(fd, mode)
    finally:
        os.close(fd)
    try:
        os.replace(temporary, path)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise


def _domain(scale: str, label: str) -> str:
    return f"payroll:{recipe.RECIPE_ID}:{scale}:{label}"


def _optional(value):
    return (1, 0) if value is None else (0, value)


def _fmt_decimal(value, scale: int) -> str:
    decimal_value = value if isinstance(value, Decimal) else Decimal(str(value))
    quantum = Decimal(1).scaleb(-scale)
    rounded = decimal_value.quantize(quantum, rounding=ROUND_HALF_UP)
    text = format(rounded, "f")
    if text == "-0" or (rounded == 0 and text.startswith("-")):
        text = text[1:]
    return text


def _edge_integer_value(value):
    return None if value is None else int(value)


def _write_edge_fixture(directory: Path) -> dict:
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    alpha_path = directory / "alpha.sqlite3"
    beta_path = directory / "beta.sqlite3"
    for path in (alpha_path, beta_path):
        if path.exists():
            path.unlink()
    alpha = sqlite3.connect(str(alpha_path))
    alpha.executescript("""
CREATE TABLE Entries(
    EntryId INTEGER PRIMARY KEY,
    AccountId INTEGER,
    Period TEXT,
    Amount NUMERIC(14,2),
    Units INTEGER,
    Note TEXT,
    BigCents INTEGER
);
CREATE TABLE LeftKeys(
    Id INTEGER PRIMARY KEY,
    Code TEXT,
    Amount NUMERIC(10,2)
);
CREATE TABLE RightKeys(
    Code TEXT,
    Tag TEXT,
    Weight INTEGER
);
""")
    alpha.executemany("INSERT INTO Entries VALUES (?,?,?,?,?,?,?)", EDGE_ENTRIES)
    alpha.executemany("INSERT INTO LeftKeys VALUES (?,?,?)", EDGE_LEFT_KEYS)
    alpha.executemany("INSERT INTO RightKeys VALUES (?,?,?)", EDGE_RIGHT_KEYS)
    alpha.commit()
    alpha.close()
    beta = sqlite3.connect(str(beta_path))
    beta.executescript("""
CREATE TABLE Accounts(
    AccountId INTEGER,
    Name TEXT,
    Region TEXT,
    Credit NUMERIC(14,2)
);
CREATE TABLE Rates(
    Region TEXT,
    Factor NUMERIC(12,4)
);
CREATE TABLE Periods(
    Code TEXT,
    Label TEXT
);
CREATE TABLE ExtraKeys(
    Code TEXT,
    Label TEXT,
    Value NUMERIC(10,2)
);
""")
    beta.executemany("INSERT INTO Accounts VALUES (?,?,?,?)", EDGE_ACCOUNTS)
    beta.executemany("INSERT INTO Rates VALUES (?,?)", EDGE_RATES)
    beta.executemany("INSERT INTO Periods VALUES (?,?)", EDGE_PERIODS)
    beta.executemany("INSERT INTO ExtraKeys VALUES (?,?,?)", EDGE_EXTRA_KEYS)
    beta.commit()
    beta.close()
    return {
        "bindingData": {
            "edge_alpha": {"driver": "sqlite3", "file": str(alpha_path.resolve())},
            "edge_beta": {"driver": "sqlite3", "file": str(beta_path.resolve())},
        },
        "alphaPath": alpha_path,
        "betaPath": beta_path,
    }


def _expected_edge_columns(spec: list[tuple[str, str, str]]) -> list[dict]:
    return [{"key": key, "name": key, "type": type_name, "encoding": encoding}
            for key, type_name, encoding in spec]


def _edge_semantics_expected() -> tuple[list[tuple[str, str, str]], list[list]]:
    def parse_decimal(text):
        return None if text is None else Decimal(text)

    accounts_by_id = {}
    for account_id, name, region, credit in EDGE_ACCOUNTS:
        if account_id is not None:
            accounts_by_id.setdefault(account_id, []).append((name, region, parse_decimal(credit)))
    rates_by_region = {}
    for region, factor in EDGE_RATES:
        if region is not None and region not in rates_by_region:
            rates_by_region[region] = Decimal(factor)
    period_labels = dict(EDGE_PERIODS)

    allocated = []
    for entry_id, account_id, period, amount_text, units, note, big_cents in EDGE_ENTRIES:
        matches = []
        if account_id is not None:
            matches = accounts_by_id.get(account_id, [])
        account_rows = matches if matches else [(None, None, None)]
        for name, region, credit in account_rows:
            factor = rates_by_region.get(region) if region is not None else None
            allocated.append({
                "EntryId": entry_id,
                "AccountId": account_id,
                "Period": period,
                "Amount": parse_decimal(amount_text),
                "Units": units,
                "Note": note,
                "BigCents": big_cents,
                "Name": name,
                "Region": region,
                "Credit": credit,
                "Factor": factor,
            })

    summaries = {}
    for row in allocated:
        summaries.setdefault(row["Period"], []).append(row)
    computed_summaries = {}
    for period, group in summaries.items():
        amounts = [row["Amount"] for row in group if row["Amount"] is not None]
        distinct_accounts = len({row["AccountId"] for row in group
                                 if row["AccountId"] is not None})
        units_values = [row["Units"] for row in group if row["Units"] is not None]
        total_amount = sum(amounts, Decimal("0")) if amounts else None
        average = (total_amount / Decimal(len(amounts))) if amounts else None
        computed_summaries[period] = {
            "PeriodRows": len(group),
            "DistinctAccounts": distinct_accounts,
            "AmountCount": len(amounts),
            "PeriodAmount": _fmt_decimal(total_amount, 2) if total_amount is not None else None,
            "AverageAmount": _fmt_decimal(average, 6) if average is not None else None,
            "MinAmount": _fmt_decimal(min(amounts), 2) if amounts else None,
            "MaxAmount": _fmt_decimal(max(amounts), 2) if amounts else None,
            "PeriodUnits": sum(units_values) if units_values else None,
        }

    rows = []
    for row in sorted(allocated, key=lambda item: (
            _optional(item["Region"]),
            _optional(item["AccountId"]),
            item["EntryId"],
            _optional(item["Name"]))):
        period = row["Period"]
        summary = computed_summaries.get(period) if period is not None else None
        amount = row["Amount"]
        factor = row["Factor"]
        region = row["Region"]
        if region is None:
            state = "UNASSIGNED"
        elif factor is None:
            state = "NO_RATE"
        elif amount is None:
            state = "NO_AMOUNT"
        elif amount < 0:
            state = "NEGATIVE"
        else:
            state = "OK"
        weighted = _fmt_decimal(amount * factor, 6) if amount is not None and factor is not None else None
        rows.append([
            row["EntryId"],
            row["AccountId"],
            period,
            period_labels.get(period) if period is not None else None,
            _fmt_decimal(amount, 2) if amount is not None else None,
            row["Units"],
            row["Note"],
            row["Name"],
            region,
            _fmt_decimal(row["Credit"], 2) if row["Credit"] is not None else None,
            _fmt_decimal(factor, 4) if factor is not None else None,
            weighted,
            state,
            row["Note"] if row["Note"] is not None else "missing",
            _edge_integer_value(row["BigCents"]),
            summary["PeriodRows"] if summary else None,
            summary["DistinctAccounts"] if summary else None,
            summary["AmountCount"] if summary else None,
            summary["PeriodAmount"] if summary else None,
            summary["AverageAmount"] if summary else None,
            summary["MinAmount"] if summary else None,
            summary["MaxAmount"] if summary else None,
            summary["PeriodUnits"] if summary else None,
        ])
    return EDGE_SEMANTICS_COLUMNS, rows


def _edge_joins_expected() -> tuple[list[tuple[str, str, str]], list[list]]:
    left_rows = [(item_id, code, Decimal(amount) if amount is not None else None)
                 for item_id, code, amount in EDGE_LEFT_KEYS if code is not None]
    right_rows = [(code, tag, weight)
                  for code, tag, weight in EDGE_RIGHT_KEYS if code is not None]
    extra_rows = {}
    for code, label, value in EDGE_EXTRA_KEYS:
        if label == "alpha2":
            continue
        if code is not None:
            extra_rows.setdefault(code, []).append(
                (label, Decimal(value) if value is not None else None))

    combined = []
    matched_right = set()
    for left in left_rows:
        matches = [(index, right) for index, right in enumerate(right_rows)
                   if right[0] is not None and right[0] == left[1]]
        if matches:
            for index, right in matches:
                matched_right.add(index)
                combined.append((left, right))
        else:
            combined.append((left, None))
    for index, right in enumerate(right_rows):
        if index not in matched_right:
            combined.append((None, right))

    rows = []
    for left, right in combined:
        right_code = right[0] if right is not None else None
        extras = extra_rows.get(right_code, []) if right_code is not None else []
        if not extras:
            extras = [None]
        for extra in extras:
            left_id = left[0] if left is not None else None
            left_code = left[1] if left is not None else None
            left_amount = left[2] if left is not None else None
            right_tag = right[1] if right is not None else None
            right_weight = right[2] if right is not None else None
            extra_label = extra[0] if extra is not None else None
            extra_value = extra[1] if extra is not None else None
            amount_or_zero = left_amount if left_amount is not None else Decimal("0.00")
            if right is None or right_code is None:
                join_state = "NO_RIGHT"
            elif extra is None:
                join_state = "NO_EXTRA"
            else:
                join_state = "MATCH"
            rows.append([
                left_id,
                left_code,
                right_tag,
                right_weight,
                extra_label,
                _fmt_decimal(extra_value, 2) if extra_value is not None else None,
                _fmt_decimal(amount_or_zero, 2),
                join_state,
            ])
    rows.sort(key=lambda row: (
        _optional(row[0]),
        _optional(row[2]),
        _optional(row[4]),
        _optional(row[3]),
    ))
    return EDGE_JOINS_COLUMNS, rows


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


def provision_live_context(state: Path, cli: Path, variant: str, work_dir: Path) -> LiveContext:
    """Builds bindings + a non-secret credential map + envelopes in ``work_dir``."""
    bindings, target_map = bindings_template.build_live_bindings(state, variant)
    directory = Path(work_dir) / f"live-{_safe_name(variant)}"
    secrets = directory / "secrets"
    secrets.mkdir(parents=True, mode=0o700, exist_ok=False)
    os.chmod(directory, 0o700)
    os.chmod(secrets, 0o700)
    bindings_path = directory / "bindings.json"
    map_path = directory / "map.json"
    _write_json_private(bindings_path, bindings)
    env = os.environ.copy()
    if MESSAGES_PATH.exists():
        env["MAD_CLI_MESSAGES"] = str(MESSAGES_PATH)
    proc = subprocess.run(
        [str(cli), "credentials", "template", "--bindings", str(bindings_path),
         "--out", str(map_path), "--json"],
        capture_output=True, text=True, env=env, timeout=60, check=False)
    if proc.returncode != 0:
        raise VerifyError(f"credentials template for {variant}: exit {proc.returncode}: "
                          f"{proc.stdout[:400]} {proc.stderr[:300]}")
    try:
        receipt = json.loads(proc.stdout)
    except json.JSONDecodeError as error:
        raise VerifyError(f"credentials template for {variant} did not emit JSON: {error}") from error
    if not isinstance(receipt, dict):
        raise VerifyError(f"credentials template for {variant} emitted no object")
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
    return LiveContext(variant, bindings_path, map_path, secrets, target_map)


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
        self._ledger_reference_cache: dict[str, dict] = {}
        self._edge_fixture_result: dict | None = None

    # ------------------------------------------------------------- helpers ---

    def close(self) -> None:
        if self.temp_dir.exists():
            shutil.rmtree(self.temp_dir)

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
                creds: LiveContext | None = None, timeout: int = 120,
                extra_env: dict | None = None) -> CommandResult:
        command = [str(self.cli)] + args
        if creds is not None:
            command += ["--credential-map", str(creds.map_path),
                        "--credential-dir", str(creds.secrets_dir)]
        env = os.environ.copy()
        if MESSAGES_PATH.exists():
            env["MAD_CLI_MESSAGES"] = str(MESSAGES_PATH)
        if extra_env:
            env.update(extra_env)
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
        context = provision_live_context(self.state, self.cli, variant, self.temp_dir)
        for target in context.targets.values():
            password = target.get("password")
            if password and password not in self.secret_values:
                self.secret_values.append(password)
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

    # ------------------------------------------------- ledger/equivalence ---

    @staticmethod
    def expected_entry_from_rows(spec: list[tuple[str, str, str]], rows: list[list],
                                 domain: str) -> dict:
        columns = [item[0] for item in spec]
        return {
            "columns": columns,
            "rows": len(rows),
            "digest": recipe.rows_digest(columns, rows, domain),
            "preview": rows[:10],
            "rowsStored": True,
            "data": rows,
        }

    @staticmethod
    def assert_columns_match_spec(result: dict, spec: list[tuple[str, str, str]], label: str) -> list[dict]:
        expected = _expected_edge_columns(spec)
        actual = result.get("columns")
        if actual != expected:
            raise VerifyError(f"{label}: column metadata {actual} != expected {expected}")
        return actual

    @staticmethod
    def assert_results_equivalent(left: dict, right: dict, label: str) -> dict:
        left_columns = left.get("columns")
        right_columns = right.get("columns")
        if left_columns != right_columns:
            raise VerifyError(f"{label}: column metadata differs")
        for key in ("rowCount", "returned", "truncated"):
            if left.get(key) != right.get(key):
                raise VerifyError(f"{label}: {key} differs: {left.get(key)!r} != {right.get(key)!r}")
        left_rows = left.get("rows")
        right_rows = right.get("rows")
        if not isinstance(left_rows, list) or not isinstance(right_rows, list):
            raise VerifyError(f"{label}: result has no rows array")
        if len(left_rows) != len(right_rows):
            raise VerifyError(f"{label}: row arrays differ in length")
        if left_rows != right_rows:
            for index, (one, two) in enumerate(zip(left_rows, right_rows)):
                if one != two:
                    raise VerifyError(f"{label}: row {index} differs: {one!r} != {two!r}")
            raise VerifyError(f"{label}: rows differ")
        keys = [column.get("key") for column in left_columns or []]
        return {
            "columnsEqual": True,
            "columnCount": len(keys),
            "columnKeys": keys,
            "columns": left_columns,
            "rowsEqual": True,
            "rowCount": left.get("rowCount"),
            "rowsDigest": recipe.rows_digest(keys, left_rows, f"equivalence:{label}"),
            "rawSha256": _sha256_text(recipe.canonical_json({"columns": left_columns, "rows": left_rows})),
        }

    @staticmethod
    def plan_source_accesses(plan: dict) -> list[dict]:
        return [
            {
                "kind": stage.get("kind"),
                "nodeID": stage.get("nodeID"),
                "nodeName": stage.get("nodeName"),
                "source": stage.get("source"),
                "reads": stage.get("reads"),
                "dependencies": stage.get("dependencies"),
            }
            for stage in (plan or {}).get("stages", [])
            if stage.get("kind") in ("source-read", "synthetic-scan")
        ]

    @staticmethod
    def plan_dependents(plan: dict, shared_name: str) -> list[str]:
        shared = None
        stages = (plan or {}).get("stages", [])
        for stage in stages:
            if stage.get("nodeName") == shared_name:
                shared = stage.get("nodeID")
                break
        dependents = []
        for stage in stages:
            if stage.get("nodeName") == shared_name:
                continue
            reads = stage.get("reads") or []
            deps = stage.get("dependencies") or []
            if shared_name in reads or (shared and shared in deps):
                dependents.append(stage.get("nodeName"))
        return sorted(dependents)

    def ledger_reference(self, scale: str, variant: str) -> dict:
        cache_key = f"{scale}:{variant}"
        if cache_key in self._ledger_reference_cache:
            return self._ledger_reference_cache[cache_key]
        if scale == "large" and variant != "base":
            raise VerifyError(f"no large ledger fixture for variant {variant!r}")
        bindings = bindings_template.build_sqlite_bindings(
            self.state, scale, variant, absolute=True)
        connection = sqlite3.connect(":memory:")
        try:
            for source in ("payroll", "employees", "assignments", "centers", "periods", "budgets"):
                connection.execute(f"ATTACH DATABASE ? AS {source}",
                                   (bindings[source]["file"],))
            allocation = """
SELECT
    p.PostingId AS PostingId,
    p.EmployeeId AS EmployeeId,
    p.PayPeriod AS PayPeriod,
    p.GrossCents AS GrossCents,
    r.FullName AS FullName,
    r.HireDate AS HireDate,
    r.CostCenterId AS CostCenterId,
    r.CenterName AS CenterName,
    r.RegionId AS RegionId,
    r.RegionName AS RegionName
FROM payroll.PayrollPostings AS p
LEFT OUTER JOIN
(
    SELECT
        s.EmployeeId AS EmployeeId,
        s.FullName AS FullName,
        s.HireDate AS HireDate,
        s.CostCenterId AS CostCenterId,
        c.CenterName AS CenterName,
        c.RegionId AS RegionId,
        c.RegionName AS RegionName
    FROM
    (
        SELECT
            e.EmployeeId AS EmployeeId,
            e.FullName AS FullName,
            e.HireDate AS HireDate,
            a.CostCenterId AS CostCenterId
        FROM employees.EmployeeDirectory AS e
        LEFT OUTER JOIN assignments.EmployeeAssignment AS a
            ON e.EmployeeId = a.EmployeeId
    ) AS s
    LEFT OUTER JOIN centers.CostCenter AS c
        ON s.CostCenterId = c.CostCenterId
) AS r
    ON p.EmployeeId = r.EmployeeId
"""
            query = f"""
SELECT
    pa.PostingId,
    pa.EmployeeId,
    pa.PayPeriod,
    fp.PeriodName,
    pa.GrossCents,
    pa.FullName,
    pa.HireDate,
    pa.CostCenterId,
    pa.CenterName,
    pa.RegionId,
    pa.RegionName,
    rb.BudgetCents,
    pt.PeriodPostingRows,
    pt.PeriodGrossCents
FROM
({allocation}) AS pa
LEFT OUTER JOIN
(
    SELECT fp0.PeriodCode AS PeriodCode, fp0.PeriodName AS PeriodName
    FROM periods.FiscalPeriods AS fp0
) AS fp
    ON pa.PayPeriod = fp.PeriodCode
LEFT OUTER JOIN
(
    SELECT b0.RegionId AS RegionId, b0.PeriodCode AS PeriodCode, b0.BudgetCents AS BudgetCents
    FROM budgets.RegionalBudgets AS b0
) AS rb
    ON pa.RegionId = rb.RegionId AND pa.PayPeriod = rb.PeriodCode
LEFT OUTER JOIN
(
    SELECT
        pa2.PayPeriod AS PayPeriod,
        COUNT(*) AS PeriodPostingRows,
        SUM(pa2.GrossCents) AS PeriodGrossCents
    FROM ({allocation}) AS pa2
    GROUP BY pa2.PayPeriod
) AS pt
    ON pa.PayPeriod = pt.PayPeriod
ORDER BY
    pa.RegionId ASC NULLS LAST,
    pa.CostCenterId ASC NULLS LAST,
    pa.PostingId ASC,
    pa.EmployeeId ASC
"""
            domain = _domain(scale, f"ledger-{variant}.Ledger")
            columns = LEDGER_COLUMNS
            digest = hashlib.sha256()
            digest.update(domain.encode("utf-8"))
            digest.update(b"\n")
            digest.update(recipe.canonical_json(columns).encode("utf-8"))
            digest.update(b"\n")
            preview: list[list] = []
            stored: list[list] = []
            store_rows = True
            count = 0
            gross_total = 0
            unmatched_employee_rows = 0
            unassigned_region_rows = 0
            missing_budget_rows = 0
            zero_budget_rows = 0
            period_totals: dict = {}
            posting_ids: set[int] = set()
            duplicate_postings: list[dict] = []
            for raw in connection.execute(query):
                (posting_id, employee_id, pay_period, period_name, gross_cents,
                 full_name, hire_date, cost_center_id, center_name, region_id,
                 region_name, budget_cents, period_rows, period_gross_cents) = raw
                canonical = [
                    posting_id,
                    employee_id,
                    pay_period,
                    period_name,
                    gross_cents,
                    recipe.cents_to_amount_text(gross_cents) if gross_cents is not None else None,
                    full_name,
                    hire_date,
                    cost_center_id,
                    center_name,
                    region_id,
                    region_name,
                    budget_cents,
                    recipe.cents_to_amount_text(budget_cents) if budget_cents is not None else None,
                    period_rows,
                    int(period_gross_cents) if period_gross_cents is not None else None,
                    recipe.cents_to_amount_text(period_gross_cents)
                    if period_gross_cents is not None else None,
                ]
                digest.update(recipe.canonical_json(canonical).encode("utf-8"))
                digest.update(b"\n")
                count += 1
                if count <= 10:
                    preview.append(canonical)
                if store_rows:
                    if count <= 5000:
                        stored.append(canonical)
                    else:
                        store_rows = False
                        stored = []
                gross_total += gross_cents or 0
                posting_ids.add(posting_id)
                if full_name is None:
                    unmatched_employee_rows += 1
                if region_id is None:
                    unassigned_region_rows += 1
                if budget_cents is None:
                    missing_budget_rows += 1
                elif budget_cents == 0:
                    zero_budget_rows += 1
                group = period_totals.setdefault(pay_period, {"rows": 0, "grossCents": 0})
                group["rows"] += 1
                group["grossCents"] += gross_cents or 0
            entry = {
                "columns": columns,
                "rows": count,
                "digest": digest.hexdigest(),
                "preview": preview,
                "rowsStored": store_rows and count <= 5000,
            }
            if store_rows and count <= 5000:
                entry["data"] = stored
            deterministic = LEDGER_DETERMINISTIC_TOTALS.get(scale)
            if variant == "base" and deterministic is not None and gross_total != deterministic:
                raise VerifyError(
                    f"ledger reference {scale} base gross total {gross_total} != {deterministic}")
            duplicate_count = count - len(posting_ids)
            evidence = {
                "scale": scale,
                "variant": variant,
                "rowCount": count,
                "distinctPostingIds": len(posting_ids),
                "extraRows": duplicate_count,
                "grossTotalCents": gross_total,
                "deterministicTotalCents": deterministic if variant == "base" else None,
                "deterministicTotalMatches": (
                    deterministic is None or variant != "base" or gross_total == deterministic),
                "periodTotals": [
                    {"payPeriod": key,
                     "rows": value["rows"],
                     "grossCents": value["grossCents"],
                     "grossAmount": recipe.cents_to_amount_text(value["grossCents"])}
                    for key, value in sorted(period_totals.items(),
                                             key=lambda item: _optional_sort(item[0]))
                ],
                "unmatchedEmployeeRows": unmatched_employee_rows,
                "unassignedRegionRows": unassigned_region_rows,
                "missingBudgetRows": missing_budget_rows,
                "zeroBudgetRows": zero_budget_rows,
                "rowsStored": entry["rowsStored"],
                "digest": entry["digest"],
            }
            result = {"entry": entry, "domain": domain, "evidence": evidence}
            self._ledger_reference_cache[cache_key] = result
            return result
        finally:
            connection.close()

    def run_edge_program(self, file_name: str, bindings_path: Path,
                         expected_fn, styles: list[str], label: str) -> dict:
        spec, rows = expected_fn()
        domain = _domain(self.scale, f"edge-{label}")
        entry = self.expected_entry_from_rows(spec, rows, domain)
        outcome = self.execute_primary_program(
            file_name, bindings_path, entry, domain, styles,
            evidence_name=f"edge.{label}")
        actual_columns = outcome["result"].get("columns")
        expected_columns = _expected_edge_columns(spec)
        if actual_columns != expected_columns:
            raise VerifyError(f"edge.{label}: columns {actual_columns} != {expected_columns}")
        self.assert_columns_match_spec(outcome["result"], spec, f"edge.{label}")
        big_index = next((index for index, item in enumerate(spec) if item[0] == "BigCents"), None)
        if big_index is not None:
            for row_index, (raw_row, canonical_row) in enumerate(
                    zip(outcome["result"].get("rows") or [], rows)):
                expected_value = canonical_row[big_index]
                raw_value = raw_row[big_index]
                if expected_value is None:
                    if raw_value is not None:
                        raise VerifyError(f"edge.{label}: row {row_index} BigCents expected null")
                elif abs(int(expected_value)) > EDGE_SAFE_INTEGER_LIMIT:
                    if not isinstance(raw_value, str) or int(raw_value) != int(expected_value):
                        raise VerifyError(
                            f"edge.{label}: row {row_index} unsafe Integer not encoded as exact string: {raw_value!r}")
                elif raw_value != expected_value:
                    raise VerifyError(
                        f"edge.{label}: row {row_index} BigCents {raw_value!r} != {expected_value!r}")
        return outcome

    def shared_plan_evidence(self, label: str, nested: dict, with_out: dict,
                             shared_name: str) -> dict:
        nested_access = self.plan_source_accesses(nested["plan"])
        with_access = self.plan_source_accesses(with_out["plan"])
        with_dependents = self.plan_dependents(with_out["plan"], shared_name)
        nested_stages = (nested["plan"] or {}).get("stages", [])
        with_stages = (with_out["plan"] or {}).get("stages", [])
        shared_node_id = None
        for stage in with_stages:
            if stage.get("nodeName") == shared_name:
                shared_node_id = stage.get("nodeID")
                break
        if shared_node_id is None:
            raise VerifyError(f"{label}: WITH shared node {shared_name} not found in plan")
        if not with_dependents:
            raise VerifyError(f"{label}: WITH shared node {shared_name} has no dependents")
        if len(with_access) >= len(nested_access):
            raise VerifyError(
                f"{label}: WITH source access count {len(with_access)} is not less than nested {len(nested_access)}")
        nested_by_source = Counter(item.get("source") for item in nested_access)
        with_by_source = Counter(item.get("source") for item in with_access)
        shared_sources = {source: count for source, count in with_by_source.items()}
        evidence = {
            "label": label,
            "sharedWithNode": shared_name,
            "sharedNodeID": shared_node_id,
            "withSourceAccessCount": len(with_access),
            "nestedSourceAccessCount": len(nested_access),
            "withSourceAccessBySource": shared_sources,
            "nestedSourceAccessBySource": dict(nested_by_source),
            "withSourceAccesses": with_access,
            "nestedSourceAccesses": nested_access,
            "withStageCount": len(with_stages),
            "nestedStageCount": len(nested_stages),
            "withDependents": with_dependents,
            "rowsEqual": True,
            "canonicalDiffers": nested.get("canonical") != with_out.get("canonical"),
            "nestedCanonicalSha256": _sha256_text(nested.get("canonical") or ""),
            "withCanonicalSha256": _sha256_text(with_out.get("canonical") or ""),
            "runtimeExecutionCountObservedByCli": False,
        }
        return evidence

    def _large_csv_digest(self, path: Path, columns: list[str], domain: str,
                          int_columns: set[str], nullable_columns: set[str]) -> dict:
        if not path.exists():
            raise VerifyError(f"large CSV output missing: {path}")
        import csv as csv_module
        digest = hashlib.sha256()
        digest.update(domain.encode("utf-8"))
        digest.update(b"\n")
        digest.update(recipe.canonical_json(columns).encode("utf-8"))
        digest.update(b"\n")
        row_count = 0
        gross_total = 0
        with open(path, "r", encoding="utf-8", newline="") as handle:
            reader = csv_module.reader(handle)
            header = next(reader)
            if header != columns:
                raise VerifyError(f"large CSV header {header} != expected {columns}")
            gross_index = columns.index("GrossCents")
            for raw_row in reader:
                if len(raw_row) != len(columns):
                    raise VerifyError(f"large CSV row {row_count} has {len(raw_row)} columns")
                canonical = []
                for name, value in zip(columns, raw_row):
                    if value == "" and name in nullable_columns:
                        canonical.append(None)
                    elif name in int_columns:
                        canonical.append(int(value))
                    else:
                        canonical.append(value)
                gross_total += canonical[gross_index]
                digest.update(recipe.canonical_json(canonical).encode("utf-8"))
                digest.update(b"\n")
                row_count += 1
        return {
            "rowCount": row_count,
            "grossTotalCents": gross_total,
            "digest": digest.hexdigest(),
            "sha256": self._sha256_file(path),
            "bytes": path.stat().st_size,
        }

    @staticmethod
    def _sha256_file(path: Path) -> str:
        digest = hashlib.sha256()
        with open(path, "rb") as handle:
            while True:
                chunk = handle.read(1024 * 1024)
                if not chunk:
                    break
                digest.update(chunk)
        return digest.hexdigest()

    def verify_large(self) -> int:
        bindings_path = self.sqlite_bindings("base")
        budget_flags = [
            "--timeout-ms", "600000",
            "--max-rows", "2000000",
            "--max-bytes", str(1024 * 1024 * 1024),
            "--max-temp-bytes", str(2 * 1024 * 1024 * 1024),
        ]
        ledger_reference = self.ledger_reference("large", "base")
        flagship_entry = self.expected["flagship"]["nodes"]["PayrollAllocation"]
        flagship_columns = flagship_entry["columns"]
        flagship_domain = _domain("large", "flagship-base.PayrollAllocation")
        flagship_ints = {"PostingId", "EmployeeId", "GrossCents", "CostCenterId", "RegionId"}
        flagship_nullable = {"FullName", "HireDate", "CostCenterId", "CenterName",
                             "RegionId", "RegionName"}
        ledger_columns = LEDGER_COLUMNS
        ledger_domain = ledger_reference["domain"]
        ledger_ints = {"PostingId", "EmployeeId", "GrossCents", "CostCenterId",
                       "RegionId", "BudgetCents", "PeriodPostingRows", "PeriodGrossCents"}
        ledger_nullable = {"PeriodName", "FullName", "HireDate", "CostCenterId",
                           "CenterName", "RegionId", "RegionName", "BudgetCents",
                           "BudgetAmount", "PeriodGrossCents", "PeriodGrossAmount"}
        expected_total = LEDGER_DETERMINISTIC_TOTALS["large"]
        outcomes: dict = {}
        evidence: dict = {"large": {}, "canonical": {}}

        def run_program(label: str, program: str, styles: list[str], columns: list[str],
                        domain: str, int_columns: set[str], nullable_columns: set[str],
                        digest_expected: str, expected_rows: int) -> dict:
            program_path = MADQL_DIR / program
            check_result = self.run_cli(
                ["check", str(program_path), "--bindings", str(bindings_path), "--json"],
                trace=True)
            check_body = self.assert_check_ok(check_result, f"large {label} check")
            canonical = check_body["canonical"]
            for needle in styles:
                if needle not in canonical:
                    raise VerifyError(f"large {label}: canonical text lacks {needle!r}")
            canonical_path = self.temp_dir / f"canonical-large-{self._safe_label(label)}.madql"
            canonical_path.write_text(canonical, encoding="utf-8")
            recheck = self.assert_check_ok(
                self.run_cli(["check", str(canonical_path), "--bindings",
                              str(bindings_path), "--json"], trace=True),
                f"large {label} canonical check")
            if recheck["canonical"] != canonical:
                raise VerifyError(f"large {label}: canonical reparse changed text")
            plan_body = self.assert_plan_ok(
                self.run_cli(["plan", str(program_path), "--bindings",
                              str(bindings_path), "--json"], trace=True),
                f"large {label} plan")
            csv_path = self.temp_dir / f"large-{self._safe_label(label)}.csv"
            csv_path.unlink(missing_ok=True)
            result = self.run_cli(
                ["run", str(program_path), "--bindings", str(bindings_path),
                 "--format", "csv", "--out", str(csv_path)] + budget_flags,
                timeout=900)
            if result.returncode != 0:
                raise VerifyError(
                    f"large {label}: run exit {result.returncode}: "
                    f"{(result.stderr or result.stdout)[:500]}")
            stats = self._large_csv_digest(
                csv_path, columns, domain, int_columns, nullable_columns)
            if stats["rowCount"] != expected_rows:
                raise VerifyError(
                    f"large {label}: rowCount {stats['rowCount']} != {expected_rows}")
            if stats["grossTotalCents"] != expected_total:
                raise VerifyError(
                    f"large {label}: gross total {stats['grossTotalCents']} != {expected_total}")
            if stats["digest"] != digest_expected:
                raise VerifyError(
                    f"large {label}: digest {stats['digest']} != expected {digest_expected}")
            csv_path.unlink(missing_ok=True)
            evidence["canonical"][label] = {
                "canonicalSha256": _sha256_text(canonical), "stable": True,
            }
            return {
                "result": {"rows": [], "columns": [], "rowCount": stats["rowCount"]},
                "plan": plan_body,
                "stats": stats,
                "canonical": canonical,
            }

        def flagship_work(form: str):
            program = f"flagship-{form}.madql"
            outcome = run_program(
                f"flagship-{form}", program,
                [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"],
                flagship_columns, flagship_domain, flagship_ints, flagship_nullable,
                flagship_entry["digest"], flagship_entry["rows"])
            outcomes[f"flagship-{form}"] = outcome
            return {k: outcome["stats"][k] for k in
                    ("rowCount", "grossTotalCents", "digest", "sha256", "bytes")}

        def ledger_work(form: str):
            program = f"ledger-{form}.madql"
            outcome = run_program(
                f"ledger-{form}", program,
                [" AS ", "LEFT OUTER JOIN", "GROUP BY", "ORDER BY", " ASC"],
                ledger_columns, ledger_domain, ledger_ints, ledger_nullable,
                ledger_reference["entry"]["digest"], ledger_reference["entry"]["rows"])
            outcomes[f"ledger-{form}"] = outcome
            return {k: outcome["stats"][k] for k in
                    ("rowCount", "grossTotalCents", "digest", "sha256", "bytes")}

        def flagship_equivalence():
            nested = outcomes.get("flagship-nested")
            with_out = outcomes.get("flagship-with")
            if nested is None or with_out is None:
                raise VerifyError("large flagship outcomes missing")
            if nested["stats"]["sha256"] != with_out["stats"]["sha256"]:
                raise VerifyError("large flagship nested and WITH CSV hashes differ")
            if nested["canonical"] == with_out["canonical"]:
                raise VerifyError("large flagship nested and WITH canonical texts equal")
            return {"csvSha256Equal": True, "digest": nested["stats"]["digest"],
                    "rowCount": nested["stats"]["rowCount"],
                    "grossTotalCents": nested["stats"]["grossTotalCents"]}

        def ledger_equivalence():
            nested = outcomes.get("ledger-nested")
            with_out = outcomes.get("ledger-with")
            if nested is None or with_out is None:
                raise VerifyError("large ledger outcomes missing")
            if nested["stats"]["sha256"] != with_out["stats"]["sha256"]:
                raise VerifyError("large ledger nested and WITH CSV hashes differ")
            if nested["canonical"] == with_out["canonical"]:
                raise VerifyError("large ledger nested and WITH canonical texts equal")
            info = self.shared_plan_evidence(
                "large-ledger", nested, with_out, "PostingAllocation")
            if info["withSourceAccessCount"] != 6 or info["nestedSourceAccessCount"] != 10:
                raise VerifyError(f"large ledger source access counts {info}")
            info["csvSha256Equal"] = True
            return info

        for label, work in (("large.flagship-nested", lambda: flagship_work("nested")),
                            ("large.flagship-with", lambda: flagship_work("with")),
                            ("large.ledger-nested", lambda: ledger_work("nested")),
                            ("large.ledger-with", lambda: ledger_work("with"))):
            ok, info = self.record_check(label, work)
            if ok and info is not None:
                evidence["large"][label] = info
        for family, work in (("flagship", flagship_equivalence),
                             ("ledger", ledger_equivalence)):
            ok, info = self.record_check(f"large.{family}.nested-vs-with", work)
            if ok and info is not None:
                evidence["large"][f"{family}.nested-vs-with"] = info
        for family in ("flagship", "ledger"):
            for form in ("nested", "with"):
                passed = any(check["name"] == f"large.{family}-{form}" and check["status"] == "pass"
                             for check in self.checks)
                self.set_matrix(family, form, "sqlite", "PASS" if passed else "FAIL")
                self.set_matrix(family, form, "live", "SKIP")
        self.live_status = {"status": "skipped",
                            "reason": "live verification is bounded to the small lab scale"}
        self.record_skip("live.prerequisites", self.live_status["reason"])
        self.evidence["largeReference"] = ledger_reference["evidence"]
        self.evidence["largeSuite"] = evidence
        return self.finish()

    @staticmethod
    def _safe_label(text: str) -> str:
        return re.sub(r"[^A-Za-z0-9_.-]+", "-", text)

    def run_ledger_sqlite(self) -> dict:
        styles = [" AS ", "LEFT OUTER JOIN", "GROUP BY", "ORDER BY", " ASC"]
        reference = self.ledger_reference(self.scale, "base")
        outcomes: dict = {}
        evidence = {
            "reference": reference["evidence"],
            "deterministicTotals": dict(LEDGER_DETERMINISTIC_TOTALS),
            "variants": {},
            "shared": {},
            "equivalence": {},
        }

        def ledger_total_guard(rows, _result):
            total = sum(row[4] for row in rows if row[4] is not None)
            expected = LEDGER_DETERMINISTIC_TOTALS.get(self.scale)
            if expected is not None and total != expected:
                raise VerifyError(
                    f"ledger run {self.scale} base gross total {total} != {expected}")
            self.evidence.setdefault("ledgerTotals", {})[f"{self.scale}:base"] = total

        for form in ("nested", "with"):
            outcomes[form] = self.run_primary(
                file_name=f"ledger-{form}.madql", entry=reference["entry"],
                domain=reference["domain"], styles=styles, family="ledger",
                key=form, mode="sqlite", extra=ledger_total_guard)
        nested = outcomes.get("nested")
        with_out = outcomes.get("with")
        if nested is not None and with_out is not None:
            def equivalence():
                info = self.assert_results_equivalent(
                    nested["result"], with_out["result"], "ledger")
                info["nestedCanonicalSha256"] = _sha256_text(nested.get("canonical") or "")
                info["withCanonicalSha256"] = _sha256_text(with_out.get("canonical") or "")
                info["canonicalDiffers"] = nested.get("canonical") != with_out.get("canonical")
                if not info["canonicalDiffers"]:
                    raise VerifyError("ledger: nested and WITH canonical text unexpectedly equal")
                if not (with_out.get("canonical") or "").startswith("WITH "):
                    raise VerifyError("ledger: WITH canonical text has no WITH clause")
                if (nested.get("canonical") or "").startswith("WITH "):
                    raise VerifyError("ledger: nested canonical text unexpectedly has WITH clause")
                return info

            ok, info = self.record_check("ledger.base.nested-vs-with", equivalence)
            if ok and info is not None:
                evidence["equivalence"]["base"] = info

            def shared():
                info = self.shared_plan_evidence(
                    "ledger-base", nested, with_out, "PostingAllocation")
                if info["withSourceAccessCount"] != 6 or info["nestedSourceAccessCount"] != 10:
                    raise VerifyError(
                        f"ledger-base: unexpected source access counts {info}")
                if set(info["withDependents"]) != {"PeriodTotals", "root"}:
                    raise VerifyError(
                        f"ledger-base: shared dependents {info['withDependents']}")
                info["nestedSourceAccessBySource"] = {
                    key: value for key, value in info["nestedSourceAccessBySource"].items()
                    if key is not None
                }
                return info

            ok, info = self.record_check("ledger.base.shared-with-node", shared)
            if ok and info is not None:
                evidence["shared"]["base"] = info

        if self.scale == "small":
            for variant in BASE_VARIANTS:
                variant_reference = self.ledger_reference("small", variant)
                variant_outcomes: dict = {}
                for form in ("nested", "with"):
                    outcome = self.run_secondary(
                        file_name=f"ledger-{form}.madql", variant=variant,
                        entry=variant_reference["entry"],
                        domain=variant_reference["domain"], family="ledger",
                        key=form, mode="sqlite")
                    if outcome is not None:
                        variant_outcomes[form] = outcome

                def variant_equivalence(variant=variant, variant_outcomes=variant_outcomes):
                    nested_out = variant_outcomes.get("nested")
                    with_out = variant_outcomes.get("with")
                    if nested_out is None or with_out is None:
                        raise VerifyError(f"ledger variant {variant}: missing outcome")
                    return self.assert_results_equivalent(
                        nested_out["result"], with_out["result"],
                        f"ledger.variant-{variant}")

                ok, info = self.record_check(
                    f"ledger.variant-{variant}.nested-vs-with", variant_equivalence)
                summary = dict(variant_reference["evidence"])
                if ok and info is not None:
                    summary["nestedWithEquivalence"] = info
                evidence["variants"][variant] = summary
        self.evidence["ledger"] = evidence
        return outcomes

    def run_live_ledger_identity(self, context: LiveContext) -> None:
        harness = LIB_DIR.parent / "build" / "mad-payroll-lab-harness"
        if not harness.exists() or not os.access(harness, os.X_OK):
            self.record_skip("live.ledger.harness-identity",
                             f"native harness missing: {harness}")
            return

        def work():
            directory = self.temp_dir / "harness-ledger"
            directory.mkdir(mode=0o700, exist_ok=True)
            events_path = directory / "events.jsonl"
            output_path = directory / "output.json"
            scenario_path = directory / "scenario.json"
            out_csv = directory / "ledger.csv"
            args = [
                "run", str(MADQL_DIR / "ledger-with.madql"),
                "--bindings", str(context.bindings_path),
                "--credential-map", str(context.map_path),
                "--credential-dir", str(context.secrets_dir),
                "--format", "csv", "--out", str(out_csv),
            ]
            scenario = {
                "runId": f"madql-ledger-identity-{os.getpid()}",
                "eventsPath": str(events_path),
                "outputPath": str(output_path),
                "watchdogSeconds": 180,
                "identity": True,
                "documents": {},
                "operations": [{
                    "alias": "ledger",
                    "kind": "cli",
                    "cliArguments": args,
                    "cliEnvironment": {"MAD_CLI_MESSAGES": str(MESSAGES_PATH)},
                }],
            }
            _write_json_private(scenario_path, scenario)
            proc = subprocess.run([str(harness), str(scenario_path)],
                                  capture_output=True, text=True, timeout=210)
            if proc.returncode != 0:
                raise VerifyError(
                    f"ledger harness exited {proc.returncode}: "
                    f"{self.sanitize(proc.stderr or proc.stdout)[:400]}")
            if not output_path.exists() or not events_path.exists():
                raise VerifyError("ledger harness produced no output or events")
            raw_output_text = output_path.read_text(encoding="utf-8")
            raw_events_text = events_path.read_text(encoding="utf-8")
            for secret in self.secret_values:
                if secret and secret in raw_output_text + raw_events_text + proc.stdout + proc.stderr:
                    raise VerifyError("secret leaked into ledger harness output")
            output = json.loads(raw_output_text)
            events = [json.loads(line) for line in raw_events_text.splitlines() if line.strip()]
            operations = output.get("operations") or {}
            op = operations.get("ledger")
            if not isinstance(op, dict):
                raise VerifyError(f"ledger harness output lacks operation: {list(operations)}")
            if op.get("success") is not True or op.get("cliExitCode") != 0:
                raise VerifyError(
                    f"ledger harness CLI failed: {op.get('cliExitCode')} {op.get('errors')}")
            if not out_csv.exists() or out_csv.stat().st_size == 0:
                raise VerifyError("ledger harness CLI produced no CSV output")
            csv_lines = sum(1 for _ in open(out_csv, "rb"))
            if csv_lines != 1001:
                raise VerifyError(f"ledger harness CSV lines {csv_lines} != expected 1001")

            driver_aliases = {
                "mysql": "mysql",
                "postgres": "postgres",
                "postgresql": "postgres",
                "sqlserver": "sqlserver",
                "sql server": "sqlserver",
                "tds": "sqlserver",
            }
            matched = {}
            identities = []
            for event in events:
                if event.get("event") != "identity":
                    continue
                if event.get("alias") != "ledger":
                    continue
                driver = driver_aliases.get((event.get("driver") or "").lower())
                if driver is None:
                    continue
                if event.get("identityError"):
                    raise VerifyError(f"live identity query failed: {event.get('identityError')}")
                principal = (event.get("principal") or "").split("@")[0]
                database = event.get("database")
                session = event.get("session")
                connection = event.get("connectionString") or ""
                candidate = None
                for source in bindings_template.SOURCE_NAMES:
                    target = context.targets.get(source) or {}
                    if (driver == target.get("driver")
                            and database == target.get("database")
                            and principal == target.get("username")):
                        candidate = source
                        break
                if candidate is None:
                    raise VerifyError(
                        f"unexpected live identity driver={driver} principal={principal} "
                        f"database={database}")
                if candidate in matched:
                    raise VerifyError(
                        f"credential identity for source {candidate} observed more than once")
                matched[candidate] = session
                identities.append({
                    "source": candidate,
                    "driver": driver,
                    "principal": principal,
                    "database": database,
                    "session": session,
                    "port": int(context.targets[candidate]["port"]),
                    "connectionStringPresent": bool(connection),
                })
            expected_sources = set(bindings_template.SOURCE_NAMES)
            if set(matched) != expected_sources:
                raise VerifyError(
                    f"live ledger identities {sorted(matched)} != expected {sorted(expected_sources)}")
            sessions = [item["session"] for item in identities]
            if len(set(sessions)) != len(identities):
                raise VerifyError(f"duplicate live sessions across sources: {sessions}")
            principals = {item["principal"] for item in identities}
            if len(principals) != len(identities):
                raise VerifyError(f"live sources shared a principal: {sorted(principals)}")
            evidence = {
                "sources": sorted(matched),
                "identities": sorted(identities, key=lambda item: item["source"]),
                "distinctPrincipals": len(principals),
                "distinctSessions": len(set(sessions)),
                "csvLines": csv_lines,
                "csvBytes": out_csv.stat().st_size,
                "driverCount": len({item["driver"] for item in identities}),
            }
            self.evidence["liveLedgerIdentity"] = evidence
            return evidence

        self.record_check("live.ledger.harness-identity", work)

    def run_ledger_live(self, base_ctx: LiveContext) -> None:
        styles = [" AS ", "LEFT OUTER JOIN", "GROUP BY", "ORDER BY", " ASC"]
        reference = self.ledger_reference("small", "base")
        outcomes: dict = {}
        evidence: dict = {}

        def guard(rows, _result):
            total = sum(row[4] for row in rows if row[4] is not None)
            expected = LEDGER_DETERMINISTIC_TOTALS["small"]
            if total != expected:
                raise VerifyError(f"live ledger base gross total {total} != {expected}")

        for form in ("nested", "with"):
            outcomes[form] = self.run_primary(
                file_name=f"ledger-{form}.madql", entry=reference["entry"],
                domain=reference["domain"], styles=styles, family="ledger",
                key=form, mode="live", creds=base_ctx, extra=guard,
                label=f"live.base.ledger-{form}")
        nested = outcomes.get("nested")
        with_out = outcomes.get("with")
        if nested is not None and with_out is not None:
            def equivalence():
                return self.assert_results_equivalent(
                    nested["result"], with_out["result"], "live.ledger")
            ok, info = self.record_check("live.ledger.base.nested-vs-with", equivalence)
            if ok and info is not None:
                evidence["baseNestedWithEquivalence"] = info
        if nested is not None and with_out is not None:
            def shared():
                info = self.shared_plan_evidence(
                    "live-ledger-base", nested, with_out, "PostingAllocation")
                if info["withSourceAccessCount"] != 6 or info["nestedSourceAccessCount"] != 10:
                    raise VerifyError(f"live ledger source access counts {info}")
                return info
            ok, info = self.record_check("live.ledger.base.shared-with-node", shared)
            if ok and info is not None:
                evidence["baseShared"] = info

        for variant in BASE_VARIANTS:
            variant_reference = self.ledger_reference("small", variant)
            outcome = self.run_secondary(
                file_name="ledger-nested.madql", variant=variant,
                entry=variant_reference["entry"], domain=variant_reference["domain"],
                family="ledger", key="nested", mode="live",
                label=f"live.{variant}.ledger-nested")
            if variant in FLAGSHIP_WITH_VARIANTS:
                with_outcome = self.run_secondary(
                    file_name="ledger-with.madql", variant=variant,
                    entry=variant_reference["entry"], domain=variant_reference["domain"],
                    family="ledger", key="with", mode="live",
                    label=f"live.{variant}.ledger-with")
                if outcome is not None and with_outcome is not None:
                    def variant_equivalence(variant=variant, outcome=outcome,
                                            with_outcome=with_outcome):
                        return self.assert_results_equivalent(
                            outcome["result"], with_outcome["result"],
                            f"live.ledger.{variant}")
                    ok, info = self.record_check(
                        f"live.ledger.variant-{variant}.nested-vs-with", variant_equivalence)
                    if ok and info is not None:
                        evidence.setdefault("variantEquivalence", {})[variant] = info
        evidence["identity"] = self.evidence.get("liveLedgerIdentity")
        self.evidence.setdefault("ledger", {})["live"] = evidence
        self.run_live_ledger_identity(base_ctx)

    def _run_edge_inline(self, name: str, text: str, bindings_path: Path,
                         spec: list[tuple[str, str, str]], rows: list[list],
                         styles: list[str]) -> dict:
        path = self.temp_dir / "edge" / f"{name}.madql"
        path.write_text(text, encoding="utf-8")
        domain = _domain(self.scale, f"edge-{name}")
        entry = self.expected_entry_from_rows(spec, rows, domain)
        outcome = self.execute_primary_program(
            path, bindings_path, entry, domain, styles, evidence_name=f"edge.{name}")
        actual = outcome["result"].get("columns")
        expected = _expected_edge_columns(spec)
        if actual != expected:
            raise VerifyError(f"edge.{name}: columns {actual} != {expected}")
        return outcome

    def run_edge_checks(self) -> None:
        fixture_dir = self.temp_dir / "edge"
        fixture = _write_edge_fixture(fixture_dir)
        bindings_path = fixture_dir / "bindings.json"
        _write_json_private(bindings_path, fixture["bindingData"])
        specs = [
            ("edge-semantics", _edge_semantics_expected,
             [" AS ", "LEFT OUTER JOIN", "GROUP BY", "ORDER BY", " ASC"]),
            ("edge-joins", _edge_joins_expected,
             [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]),
        ]
        outcomes: dict = {}
        for base, expected_fn, styles in specs:
            for form in ("nested", "with"):
                check_name = f"edge.{base}-{form}.madql"

                def work(base=base, expected_fn=expected_fn, styles=styles, form=form):
                    return self.run_edge_program(
                        f"{base}-{form}.madql", bindings_path, expected_fn, styles,
                        f"{base}-{form}")

                ok, outcome = self.record_check(check_name, work)
                self.set_matrix("edge", base, "sqlite", "PASS" if ok else "FAIL")
                if ok and outcome is not None:
                    outcomes[(base, form)] = outcome
        evidence = {"programs": {}, "equivalence": {}, "shared": {}}
        for base, _expected_fn, _styles in specs:
            nested = outcomes.get((base, "nested"))
            with_out = outcomes.get((base, "with"))
            if nested is None or with_out is None:
                continue

            def equivalence(nested=nested, with_out=with_out, base=base):
                info = self.assert_results_equivalent(
                    nested["result"], with_out["result"], f"edge.{base}")
                info["nestedCanonicalSha256"] = _sha256_text(nested.get("canonical") or "")
                info["withCanonicalSha256"] = _sha256_text(with_out.get("canonical") or "")
                info["canonicalDiffers"] = nested.get("canonical") != with_out.get("canonical")
                if not info["canonicalDiffers"]:
                    raise VerifyError(f"edge.{base}: nested and WITH canonical text unexpectedly equal")
                return info

            ok, info = self.record_check(f"edge.{base}.nested-vs-with", equivalence)
            if ok and info is not None:
                evidence["equivalence"][base] = info
            evidence["programs"][base] = {
                "columns": nested["result"].get("columns"),
                "rowCount": nested["result"].get("rowCount"),
                "nestedCanonicalSha256": _sha256_text(nested.get("canonical") or ""),
                "withCanonicalSha256": _sha256_text(with_out.get("canonical") or ""),
            }
            if base == "edge-semantics":
                def shared():
                    result = self.shared_plan_evidence(
                        "edge-semantics", nested, with_out, "Allocated")
                    if result["withSourceAccessCount"] != 4 or result["nestedSourceAccessCount"] != 7:
                        raise VerifyError(
                            f"edge-semantics: unexpected source access counts {result}")
                    if set(result["withDependents"]) != {"PeriodSummary", "root"}:
                        raise VerifyError(
                            f"edge-semantics: shared dependents {result['withDependents']}")
                    return result
                ok, info = self.record_check("edge.semantics.shared-with-node", shared)
                if ok and info is not None:
                    evidence["shared"]["edge-semantics"] = info
        self._run_edge_filter_checks(bindings_path, evidence)
        self._run_edge_alias_order_checks(bindings_path, evidence)
        self.evidence["edge"] = evidence

    def _run_edge_filter_checks(self, bindings_path: Path, evidence: dict) -> None:
        preserved_spec = [("Id", "Integer", "number"),
                          ("Amount", "Number", "decimal-string"),
                          ("Tag", "String", "string")]
        preserved_rows = [
            [1, "10.00", "a1"], [1, "10.00", "a2"],
            [2, "20.00", "a1"], [2, "20.00", "a2"],
            [3, None, None],
        ]
        before_nested = """SELECT
    l.Id AS Id,
    l.Amount AS Amount,
    r.Tag AS Tag
FROM
(
    SELECT l0.Id AS Id, l0.Code AS Code, l0.Amount AS Amount
    FROM edge_alpha.LeftKeys AS l0
    WHERE l0.Code <> 'D'
) AS l
LEFT OUTER JOIN
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
) AS r
    ON l.Code = r.Code
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        before_with = """WITH LeftFiltered AS
(
    SELECT l0.Id AS Id, l0.Code AS Code, l0.Amount AS Amount
    FROM edge_alpha.LeftKeys AS l0
    WHERE l0.Code <> 'D'
),
RightRows AS
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
)
SELECT
    l.Id AS Id,
    l.Amount AS Amount,
    r.Tag AS Tag
FROM LeftFiltered AS l
LEFT OUTER JOIN RightRows AS r
    ON l.Code = r.Code
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        after_nested = """SELECT
    l.Id AS Id,
    l.Amount AS Amount,
    r.Tag AS Tag
FROM
(
    SELECT l0.Id AS Id, l0.Code AS Code, l0.Amount AS Amount
    FROM edge_alpha.LeftKeys AS l0
) AS l
LEFT OUTER JOIN
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
) AS r
    ON l.Code = r.Code
WHERE l.Code <> 'D'
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        after_with = """WITH LeftRows AS
(
    SELECT l0.Id AS Id, l0.Code AS Code, l0.Amount AS Amount
    FROM edge_alpha.LeftKeys AS l0
),
RightRows AS
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
)
SELECT
    l.Id AS Id,
    l.Amount AS Amount,
    r.Tag AS Tag
FROM LeftRows AS l
LEFT OUTER JOIN RightRows AS r
    ON l.Code = r.Code
WHERE l.Code <> 'D'
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        styles = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        preserved_outcomes = {}
        for name, text in (("filter-before-nested", before_nested),
                           ("filter-before-with", before_with),
                           ("filter-after-nested", after_nested),
                           ("filter-after-with", after_with)):
            def work(name=name, text=text):
                return self._run_edge_inline(
                    name, text, bindings_path, preserved_spec, preserved_rows, styles)
            ok, outcome = self.record_check(f"edge.{name}", work)
            self.set_matrix("edge", "filter-preserved", "sqlite", "PASS" if ok else "FAIL")
            if ok and outcome is not None:
                preserved_outcomes[name] = outcome

        def preserved_equivalence():
            names = list(preserved_outcomes)
            if len(names) != 4:
                raise VerifyError(f"filter preserved outcomes missing: {names}")
            baseline = preserved_outcomes["filter-before-nested"]["result"]
            for name in names[1:]:
                self.assert_results_equivalent(
                    baseline, preserved_outcomes[name]["result"],
                    f"edge.filter-preserved.{name}")
            return {"cases": sorted(names), "rowsEqual": True,
                    "rowCount": baseline.get("rowCount"),
                    "rows": baseline.get("rows")}
        ok, info = self.record_check("edge.filter-before-after-preserved.equivalent",
                                     preserved_equivalence)
        if ok and info is not None:
            evidence["filterPreserved"] = info

        nullable_spec = [("Id", "Integer", "number"), ("Tag", "String", "string")]
        nullable_before_rows = [
            [1, "a1"], [1, "a2"], [2, "a1"], [2, "a2"],
            [3, None], [4, None], [5, None],
        ]
        nullable_after_rows = [[1, "a1"], [1, "a2"], [2, "a1"], [2, "a2"]]
        nullable_before = """SELECT l.Id AS Id, r.Tag AS Tag
FROM
(
    SELECT l0.Id AS Id, l0.Code AS Code FROM edge_alpha.LeftKeys AS l0
) AS l
LEFT OUTER JOIN
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
    WHERE r0.Tag IS NOT NULL
) AS r
    ON l.Code = r.Code
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        nullable_after = """SELECT l.Id AS Id, r.Tag AS Tag
FROM
(
    SELECT l0.Id AS Id, l0.Code AS Code FROM edge_alpha.LeftKeys AS l0
) AS l
LEFT OUTER JOIN
(
    SELECT r0.Code AS Code, r0.Tag AS Tag
    FROM edge_alpha.RightKeys AS r0
) AS r
    ON l.Code = r.Code
WHERE r.Tag IS NOT NULL
ORDER BY l.Id ASC, r.Tag ASC NULLS LAST;
"""
        nullable_styles = [" AS ", "LEFT OUTER JOIN", "ORDER BY", " ASC"]
        nullable_outcomes = {}
        for name, text, rows in (
                ("filter-nullable-before", nullable_before, nullable_before_rows),
                ("filter-nullable-after", nullable_after, nullable_after_rows)):
            def work(name=name, text=text, rows=rows):
                return self._run_edge_inline(
                    name, text, bindings_path, nullable_spec, rows, nullable_styles)
            ok, outcome = self.record_check(f"edge.{name}", work)
            self.set_matrix("edge", "filter-nullable", "sqlite", "PASS" if ok else "FAIL")
            if ok and outcome is not None:
                nullable_outcomes[name] = outcome

        def nullable_difference():
            before = nullable_outcomes.get("filter-nullable-before")
            after = nullable_outcomes.get("filter-nullable-after")
            if before is None or after is None:
                raise VerifyError("nullable filter outcomes missing")
            if before["result"].get("rows") == after["result"].get("rows"):
                raise VerifyError("nullable-side filter before and after unexpectedly equal")
            return {
                "beforeRows": before["result"].get("rows"),
                "afterRows": after["result"].get("rows"),
                "beforeRowCount": before["result"].get("rowCount"),
                "afterRowCount": after["result"].get("rowCount"),
                "nullExtendedPreservedBefore": True,
            }
        ok, info = self.record_check("edge.filter-before-after-nullable.differ",
                                     nullable_difference)
        if ok and info is not None:
            evidence["filterNullable"] = info

    def _run_edge_alias_order_checks(self, bindings_path: Path, evidence: dict) -> None:
        shadow_spec = [("Id", "Integer", "number"),
                       ("Amount", "Number", "decimal-string")]
        shadow_rows = [
            [1, "10.00"], [2, "20.00"], [3, None], [4, "5.00"], [5, "0.00"],
        ]
        shadow_text = """SELECT x.Id AS Id, x.Amount AS Amount
FROM
(
    SELECT x.Id AS Id, x.Amount AS Amount
    FROM
    (
        SELECT x0.Id AS Id, x0.Amount AS Amount
        FROM edge_alpha.LeftKeys AS x0
    ) AS x
) AS x
ORDER BY x.Id ASC;
"""
        hidden_order_spec = [("Code", "String", "string")]
        hidden_order_rows = [["A"], ["A"], [None], ["D"], ["B"]]
        hidden_order_text = """SELECT t.Code AS Code
FROM
(
    SELECT t0.Id AS Id, t0.Code AS Code, t0.Amount AS Amount
    FROM edge_alpha.LeftKeys AS t0
) AS t
ORDER BY t.Amount DESC NULLS LAST, t.Id ASC;
"""
        cases = [
            ("alias-shadowing", shadow_text, shadow_spec, shadow_rows,
             [" AS ", "ORDER BY", " ASC"]),
            ("hidden-order-key", hidden_order_text, hidden_order_spec, hidden_order_rows,
             [" AS ", "ORDER BY", " DESC"]),
        ]
        results = {}
        for name, text, spec, rows, styles in cases:
            def work(name=name, text=text, spec=spec, rows=rows, styles=styles):
                return self._run_edge_inline(name, text, bindings_path, spec, rows, styles)
            ok, outcome = self.record_check(f"edge.{name}", work)
            self.set_matrix("edge", name, "sqlite", "PASS" if ok else "FAIL")
            if ok and outcome is not None:
                results[name] = {
                    "rowCount": outcome["result"].get("rowCount"),
                    "rows": outcome["result"].get("rows"),
                    "columns": outcome["result"].get("columns"),
                }
        if results:
            evidence["aliasAndOrder"] = results

    def run_volatile_shared_check(self) -> None:
        directory = self.temp_dir / "volatile"
        directory.mkdir(mode=0o700, exist_ok=True)
        db_path = directory / "volatile.sqlite3"
        connection = sqlite3.connect(str(db_path))
        connection.executescript("""
CREATE TABLE Tokens(Id INTEGER PRIMARY KEY, Label TEXT);
INSERT INTO Tokens VALUES (1, 'a'), (2, 'b'), (3, 'c');
CREATE VIEW Volatile AS
    SELECT Id, Label, hex(randomblob(8)) AS Token FROM Tokens;
""")
        connection.commit()
        connection.close()
        bindings_path = directory / "bindings.json"
        _write_json_private(bindings_path, {
            "volatile": {"driver": "sqlite3", "file": str(db_path.resolve())},
        })
        with_text = """WITH Shared AS
(
    SELECT v.Id AS Id, v.Token AS Token
    FROM volatile.Volatile AS v
)
SELECT
    a.Id AS Id,
    a.Token AS LeftToken,
    b.Token AS RightToken
FROM Shared AS a
INNER JOIN Shared AS b
    ON a.Id = b.Id AND a.Token = b.Token
ORDER BY a.Id ASC;
"""
        nested_text = """SELECT
    a.Id AS Id,
    a.Token AS LeftToken,
    b.Token AS RightToken
FROM
(
    SELECT v.Id AS Id, v.Token AS Token
    FROM volatile.Volatile AS v
) AS a
INNER JOIN
(
    SELECT v.Id AS Id, v.Token AS Token
    FROM volatile.Volatile AS v
) AS b
    ON a.Id = b.Id AND a.Token = b.Token
ORDER BY a.Id ASC;
"""

        def work():
            with_path = directory / "shared-with.madql"
            nested_path = directory / "shared-nested.madql"
            with_path.write_text(with_text, encoding="utf-8")
            nested_path.write_text(nested_text, encoding="utf-8")
            with_check = self.run_cli(["check", str(with_path), "--bindings",
                                       str(bindings_path), "--json"], trace=True)
            self.assert_check_ok(with_check, "volatile with check")
            nested_check = self.run_cli(["check", str(nested_path), "--bindings",
                                         str(bindings_path), "--json"], trace=True)
            self.assert_check_ok(nested_check, "volatile nested check")
            with_canonical = self.temp_dir / "volatile" / "with-canonical.madql"
            with_canonical.write_text(with_check.parsed["canonical"], encoding="utf-8")
            with_recheck = self.run_cli(["check", str(with_canonical), "--bindings",
                                         str(bindings_path), "--json"], trace=True)
            body = self.assert_check_ok(with_recheck, "volatile with canonical check")
            if body["canonical"] != with_check.parsed["canonical"]:
                raise VerifyError("volatile with canonical reparse changed text")
            with_result = self.run_once(with_path, bindings_path, None, "volatile with")
            nested_result = self.run_once(nested_path, bindings_path, None, "volatile nested")
            with_rows = with_result.get("rows") or []
            nested_rows = nested_result.get("rows") or []
            if len(with_rows) != 3:
                raise VerifyError(f"volatile with shared node returned {len(with_rows)} rows, expected 3")
            for row in with_rows:
                if row[1] != row[2]:
                    raise VerifyError(f"volatile with shared node tokens differ: {row}")
            if len(nested_rows) != 0:
                raise VerifyError(
                    f"volatile nested repeated definition unexpectedly matched {len(nested_rows)} rows")
            with_plan = self.assert_plan_ok(
                self.run_cli(["plan", str(with_path), "--bindings", str(bindings_path), "--json"],
                             trace=True), "volatile with plan")
            nested_plan = self.assert_plan_ok(
                self.run_cli(["plan", str(nested_path), "--bindings", str(bindings_path), "--json"],
                             trace=True), "volatile nested plan")
            with_access = self.plan_source_accesses(with_plan)
            nested_access = self.plan_source_accesses(nested_plan)
            if len(with_access) != 1 or len(nested_access) != 2:
                raise VerifyError(
                    f"volatile source accesses with={len(with_access)} nested={len(nested_access)}")
            trace = self.run_cli(["run", str(with_path), "--bindings", str(bindings_path),
                                  "--json"], trace=True).trace_text
            evidence = {
                "withSourceAccessCount": len(with_access),
                "nestedSourceAccessCount": len(nested_access),
                "withSourceAccesses": with_access,
                "nestedSourceAccesses": nested_access,
                "withMatchedRows": len(with_rows),
                "nestedMatchedRows": len(nested_rows),
                "withTokensEqual": all(row[1] == row[2] for row in with_rows),
                "withCanonicalStable": True,
                "sourceOpenTrace": trace.strip().splitlines(),
                "runtimeProof": (
                    "The SQLite source view evaluates randomblob(8) per read; the shared WITH "
                    "node materializes one read so both consumers see equal tokens. Repeating "
                    "the derived definition produces two independent reads whose tokens do not match."),
            }
            self.evidence["runtimeSharedExecution"] = evidence
            return evidence
        self.record_check("runtime.with-shared-node-single-read", work)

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
        observed_type = (column_meta or {}).get("type")
        observed_encoding = (column_meta or {}).get("encoding")
        if observed_type == "Number":
            if observed_encoding != "decimal-string" or not isinstance(value, str):
                raise VerifyError(f"{label}: row {row_index} {column}: Number value {value!r} is not a decimal string")
            if kind == "decimal":
                return cls.format_decimal(value, int(spec.get("scale") or 0), label, column)
            if kind == "int":
                if not re.fullmatch(r"[+-]?\d+", value):
                    raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not an integer-valued decimal")
                return int(value)
            if kind == "str":
                return value
            raise VerifyError(f"{label}: row {row_index} {column}: Number metadata does not match {kind}")
        if observed_type == "Integer":
            if observed_encoding != "number":
                raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a JSON Integer")
            if isinstance(value, str):
                if not re.fullmatch(r"[+-]?\d+", value) or abs(int(value)) <= EDGE_SAFE_INTEGER_LIMIT:
                    raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a JSON Integer")
                value = int(value)
            elif isinstance(value, bool) or not isinstance(value, int):
                raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a JSON Integer")
            if kind not in ("int", None):
                raise VerifyError(f"{label}: row {row_index} {column}: Integer metadata does not match {kind}")
            return value
        if observed_type == "Boolean":
            if observed_encoding != "boolean" or not isinstance(value, bool):
                raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a JSON Boolean")
            if kind not in ("bool", None):
                raise VerifyError(f"{label}: row {row_index} {column}: Boolean metadata does not match {kind}")
            return value
        if observed_type in ("String", "Text", "Date", "Time", "Timestamp"):
            if not isinstance(value, str):
                raise VerifyError(f"{label}: row {row_index} {column}: {value!r} is not a JSON string")
            if kind not in ("str", None):
                raise VerifyError(f"{label}: row {row_index} {column}: string metadata does not match {kind}")
            return value
        if kind == "other" or kind is None:
            raise VerifyError(f"{label}: row {row_index} {column}: unsupported metadata {observed_type!r}")
        raise VerifyError(f"{label}: row {row_index} {column}: metadata {observed_type!r} does not match {kind}")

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
        specs = cls.column_specs(entry)
        allowed_meta = {
            "int": {("Integer", "number"), ("Number", "decimal-string")},
            "bool": {("Boolean", "boolean")},
            "decimal": {("Number", "decimal-string")},
            "str": {("String", "string"), ("Text", "string"), ("Date", "string"),
                    ("Time", "string"), ("Timestamp", "string")},
        }
        encodings = {"Integer": "number", "Number": "decimal-string",
                     "Boolean": "boolean", "String": "string", "Text": "string",
                     "Date": "string", "Time": "string", "Timestamp": "string",
                     "Binary": "base64"}
        for column, spec in zip(columns, specs):
            if not isinstance(column, dict):
                raise VerifyError(f"{label}: column metadata is not an object")
            observed_type = column.get("type")
            observed_encoding = column.get("encoding")
            if observed_type not in encodings:
                raise VerifyError(f"{label}: column {column.get('key')} has unresolved type {observed_type!r}")
            if observed_encoding != encodings[observed_type]:
                raise VerifyError(
                    f"{label}: column {column.get('key')} encoding {observed_encoding!r} "
                    f"does not match type {observed_type!r}")
            allowed = allowed_meta.get(spec.get("kind"))
            if allowed is not None and (observed_type, observed_encoding) not in allowed:
                raise VerifyError(
                    f"{label}: column {column.get('key')} metadata ({observed_type}, {observed_encoding}) "
                    f"does not match expected kind {spec.get('kind')}")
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
                "ledger": report["evidence"].get("ledger"),
                "edge": report["evidence"].get("edge"),
                "runtimeSharedExecution": report["evidence"].get("runtimeSharedExecution"),
                "liveLedgerIdentity": report["evidence"].get("liveLedgerIdentity"),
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
        if self.scale == "large":
            return self.verify_large()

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
            "fixtureScale": self.scale,
            "sqliteVerifiedRows": directory_entry["rows"],
            "liveNote": ("live MADQL verification is bounded to the small scale; the "
                         "300024-row live MySQL run is not part of this run"),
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

            for variant in EXCEPTION_VARIANTS:
                variant_expected = expected["exceptions"]["variants"][variant]
                full_entry = variant_expected["full"]
                full_domain = _domain(self.scale, f"exceptions-{variant}.PayrollAllocation")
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

        # -------------------------------------------- nested equivalence ---
        self.run_ledger_sqlite()
        self.run_edge_checks()
        self.run_volatile_shared_check()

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

            self.run_ledger_live(base_ctx)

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
            code = error.get("code")
            message = error.get("message") or ""
            if code == "E_FIELD":
                # SQLite runs bind against the live catalog: a column removed
                # after the offline check is refused before execution with the
                # field diagnostic naming source, table and field.
                if error.get("reason") != "unknown_field":
                    raise VerifyError(f"drop-column error reason {error.get('reason')!r}")
                for expected in ("payroll", "PayrollPostings", "GrossCents"):
                    if expected not in message:
                        raise VerifyError(
                            f"drop-column error message lacks {expected!r}: {message}")
                return {"code": code, "reason": error.get("reason"), "message": message}
            if code != "E_SOURCE":
                raise VerifyError(f"drop-column error code {code!r}")
            if error.get("source") != "payroll":
                raise VerifyError(f"drop-column error source {error.get('source')!r}")
            if "payroll" not in message:
                raise VerifyError(f"drop-column error message does not name source: {message}")
            return {"code": code, "source": error.get("source"), "message": message}
        ok, drop_failure = self.record_check(
            "failure-control.missing-field.run-after-drop", run_after_column_drop)
        if ok:
            self.evidence.setdefault("failureControls", {})["missing-field-run"] = drop_failure

        self.run_partial_leaf_failure()

    def run_partial_leaf_failure(self) -> None:
        directory = self.temp_dir / "partial-leaf"
        directory.mkdir(mode=0o700, exist_ok=True)
        alpha_path = directory / "alpha.sqlite3"
        beta_path = directory / "beta.sqlite3"
        alpha = sqlite3.connect(str(alpha_path))
        alpha.executescript("""
CREATE TABLE AlphaRows(Id INTEGER PRIMARY KEY, Name TEXT);
INSERT INTO AlphaRows VALUES (1, 'one'), (2, 'two');
""")
        alpha.commit()
        alpha.close()
        beta = sqlite3.connect(str(beta_path))
        beta.executescript("""
CREATE TABLE BetaRows(Id INTEGER PRIMARY KEY, Label TEXT);
INSERT INTO BetaRows VALUES (1, 'left');
""")
        beta.commit()
        beta.close()
        bindings_path = directory / "bindings.json"
        _write_json_private(bindings_path, {
            "alpha": {"driver": "sqlite3", "file": str(alpha_path.resolve())},
            "beta": {"driver": "sqlite3", "file": str(beta_path.resolve())},
        })
        program_path = directory / "partial-leaf.madql"
        program_path.write_text(
            "SELECT a.Id AS Id, a.Name AS Name, b.Label AS Label FROM alpha.AlphaRows AS a "
            "LEFT OUTER JOIN beta.MissingRows AS b ON a.Id = b.Id ORDER BY a.Id ASC;\n",
            encoding="utf-8")
        output_path = directory / "partial-output.csv"
        temp_root = directory / "tmp"
        temp_root.mkdir(mode=0o700, exist_ok=True)

        def work():
            check_result = self.run_cli(["check", str(program_path), "--bindings",
                                         str(bindings_path), "--json"], trace=True)
            self.assert_check_ok(check_result, "partial-leaf offline check")
            result = self.run_cli(
                ["run", str(program_path), "--bindings", str(bindings_path),
                 "--format", "csv", "--out", str(output_path)],
                trace=True, extra_env={"TMPDIR": str(temp_root)})
            if result.returncode == 0:
                raise VerifyError("partial-leaf run unexpectedly succeeded")
            text = (result.stdout or "") + "\n" + (result.stderr or "")
            if output_path.exists():
                raise VerifyError("partial-leaf failure left a partial output file")
            leftovers = [entry.name for entry in temp_root.iterdir()
                         if entry.name.startswith("mad-run-")]
            if leftovers:
                raise VerifyError(f"partial-leaf failure left workspace files: {leftovers}")
            if "beta" not in text:
                raise VerifyError(f"partial-leaf error did not name failing source beta: {text[:300]}")
            if "MissingRows" not in text and "E_SOURCE" not in text and "source" not in text.lower():
                raise VerifyError(f"partial-leaf error lacks source detail: {text[:300]}")
            trace_lines = result.trace_text.strip().splitlines()
            evidence = {
                "exitCode": result.returncode,
                "namedFailingSource": "beta",
                "outputAbsent": not output_path.exists(),
                "workspaceLeftovers": leftovers,
                "sourceOpenTrace": trace_lines,
                "errorPreview": self.sanitize(text.strip())[:300],
            }
            self.evidence.setdefault("failureControls", {})["partial-leaf"] = evidence
            return evidence

        self.record_check("failure-control.partial-leaf", work)


evaluate_result = Verifier.evaluate_result


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Verify the payroll MADQL acceptance programs.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    verify_parser = subparsers.add_parser("verify", help="Run the MADQL acceptance checks.")
    verify_parser.add_argument("--state", default=str(DEFAULT_STATE))
    verify_parser.add_argument("--scale", choices=["small", "large"], default="small")
    verify_parser.add_argument("--docker", default=os.environ.get("MAD_PAYROLL_DOCKER", "docker"))
    verify_parser.add_argument("--cli", default=str(DEFAULT_CLI))
    large_parser = subparsers.add_parser(
        "large-live", help="Run the opt-in large-scale live MADQL and document checks.")
    large_parser.add_argument("--state", default=str(DEFAULT_STATE))
    large_parser.add_argument("--cli", default=str(DEFAULT_CLI))
    large_parser.add_argument("--harness",
                              default=str(LIB_DIR.parent / "build" / "mad-payroll-lab-harness"))
    large_parser.add_argument("--docker", default=os.environ.get("MAD_PAYROLL_DOCKER", "docker"))
    large_parser.add_argument("--out", default=None)
    large_parser.add_argument("--skip-document", action="store_true")
    large_parser.add_argument("--skip-madql", action="store_true")
    large_parser.add_argument("--skip-overlap", action="store_true")
    args = parser.parse_args(argv)
    if args.command == "large-live":
        import payroll_large  # noqa: PLC0415
        large_args = ["run", "--state", args.state, "--cli", args.cli,
                      "--harness", args.harness, "--docker", args.docker]
        if args.out:
            large_args += ["--out", args.out]
        if args.skip_document:
            large_args.append("--skip-document")
        if args.skip_madql:
            large_args.append("--skip-madql")
        if args.skip_overlap:
            large_args.append("--skip-overlap")
        return payroll_large.main(large_args)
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
