#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0D3B verified-result delivery acceptance tests (CLI and serve).

Synthetic receipt-v3 publications are provisioned by a test-only compiled
harness (`MADVerifiedDeliveryHarness`) into an isolated fixture cache using
production owner-private storage.  The harness supplies independently declared
verification evidence and invokes the real CLI parser/handlers/serve session
through `MADCLIMainWithVerifiedDeliveryProvider`.  The released public `mad`
binary is tested separately and must keep refusing ordinary v3 receipts.

Every expected row, column order, count, total, byte sequence and error mapping
is computed independently in Python; nothing is read back from the
implementation under test.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from decimal import Decimal
from pathlib import Path

PASS = 0
FAIL = 0
SKIP = 0

SENTINEL = b"pre-existing destination sentinel\n"

# Plain report dataset: null, exact decimal (scale 2), unsafe integer, Unicode,
# empty string, CSV quoting and negative values.
ROWS = [
    (1, "North", "alpha", 5, "1250.00", "first"),
    (2, "North", "Caf\u00e9 \u65e5\u672c", -2, "-40.25", None),
    (3, "North", "A's \"quote\",comma", 0, "100.00", "second"),
    (4, "South", "", 10, "500.00", "swap-a"),
    (5, "South", "Z\u00fcrich", -3, "99999999999999999999.99", "large-decimal"),
    (9007199254740993, "East", "omega", 7, "0.00", "unsafe-int"),
]
PLAIN_LOGICAL_ORDER = ["amount", "entry_id", "label", "note", "qty", "region"]
PLAIN_KEYS = [
    '"ledger0"."amount"', '"ledger0"."entry_id"', '"ledger0"."label"',
    '"ledger0"."note"', '"ledger0"."qty"', '"ledger0"."region"',
]
PLAIN_PROGRAM = (
    "MADQL 1;\nSOURCE ledger;\nQUERY ledger ON ledger AS\n"
    "  SELECT l.amount, l.entry_id, l.label, l.note, l.qty, l.region "
    "FROM ledger AS l ORDER BY l.entry_id ASC;\nROOT ledger;\n"
)
PLAIN_PARAM_PROGRAM = (
    "PARAMETER minimum INTEGER;\n"
    "SELECT l.amount AS amount, l.entry_id AS entry_id, l.label AS label, "
    "l.note AS note, l.qty AS qty, l.region AS region "
    "FROM ledger AS l WHERE l.entry_id >= :minimum ORDER BY l.entry_id ASC;\n"
)
PLAIN_SCHEMA = """
    CREATE TABLE ledger(
        entry_id INTEGER PRIMARY KEY, region TEXT, label TEXT, qty INTEGER,
        amount TEXT MAD_DECIMAL(12,2) NOT NULL, note TEXT);
"""

# Composed fixture literal datasets by document query role.
COMPOSED_ROLES = {
    "invoices": {
        "columns": ['"amounts0"."amount"', '"amounts0"."id"'],
        "rows": [("1250.00", 1), ("-40.25", 2), (None, 3), ("100.00", 9007199254740993)],
    },
    "rates": {
        "columns": ['"amounts0"."amount"', '"amounts0"."id"'],
        "rows": [("2.00", 1), ("3.00", 2), ("4.00", 3), ("5.00", 4)],
    },
    "inventory": {
        "columns": ['"amounts0"."amount"', '"amounts0"."id"'],
        "rows": [(5, 1), (-2, 2), (10, 3), (1, 4)],
    },
    "invoice_rates": {
        "columns": ["id", "invoice_amount", "rate_amount"],
        "rows": [(1, "100.00", "2.00"), (2, "250.00", "3.00"), (3, "50.00", "4.00"),
                 (4, "1234.56", "5.00")],
    },
    "joined": {
        "columns": ["id", "invoice_amount", "rate_amount", "stock_amount"],
        "rows": [(1, "100.00", "2.00", 5), (2, "250.00", "3.00", -2),
                 (3, "50.00", "4.00", 10), (4, "1234.56", "5.00", 1)],
    },
}
COMPOSED_QUERIES = {
    "invoices": "MADQL 1;\nSOURCE invoices;\nQUERY q ON invoices AS\n"
                "  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
    "rates": "MADQL 1;\nSOURCE rates;\nQUERY q ON rates AS\n"
             "  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
    "inventory": "MADQL 1;\nSOURCE inventory;\nQUERY q ON inventory AS\n"
                 "  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
}
COMPOSED_MANIFEST = {
    "version": 1,
    "inputs": {"invoices": "invoices.mad", "rates": "rates.mad", "inventory": "inventory.mad"},
    "nodes": [
        {"name": "invoice_rates", "left": "invoices", "right": "rates", "kind": "left",
         "on": [{"leftKey": "id", "rightKey": "id"}],
         "outputs": [
             {"input": "invoices", "key": "id", "as": "id"},
             {"input": "invoices", "key": "amount", "as": "invoice_amount"},
             {"input": "rates", "key": "amount", "as": "rate_amount"}]},
        {"name": "joined", "left": "invoice_rates", "right": "inventory", "kind": "left",
         "on": [{"leftKey": "id", "rightKey": "id"}],
         "outputs": [
             {"input": "invoice_rates", "key": "id", "as": "id"},
             {"input": "invoice_rates", "key": "invoice_amount", "as": "invoice_amount"},
             {"input": "invoice_rates", "key": "rate_amount", "as": "rate_amount"},
             {"input": "inventory", "key": "amount", "as": "stock_amount"}]},
    ],
    "root": "joined",
}

CONTEXT_KEY = "2" * 64
CONTEXT_BINDING = "3" * 64
SOURCE_DIGEST = "4" * 64
DEFINITION_DIGEST = "1" * 64


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:1800]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


def canonical_json(value) -> str:
    if isinstance(value, str):
        out = ['"']
        for ch in value:
            cp = ord(ch)
            if ch == '"':
                out.append('\\"')
            elif ch == "\\":
                out.append("\\\\")
            elif cp == 8:
                out.append("\\b")
            elif cp == 9:
                out.append("\\t")
            elif cp == 10:
                out.append("\\n")
            elif cp == 12:
                out.append("\\f")
            elif cp == 13:
                out.append("\\r")
            elif cp < 0x20:
                out.append(f"\\u{cp:04x}")
            else:
                out.append(ch)
        out.append('"')
        return "".join(out)
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, list):
        return "[" + ",".join(canonical_json(item) for item in value) + "]"
    if isinstance(value, dict):
        return "{" + ",".join(
            canonical_json(key) + ":" + canonical_json(value[key]) for key in sorted(value)
        ) + "}"
    raise TypeError(type(value))


def receipt_file_bytes(receipt: dict) -> bytes:
    payload = canonical_json(receipt).encode("utf-8")
    digest = hashlib.sha256(b"MAD-RECEIPT-METADATA-V3\n" + payload).hexdigest()
    receipt["metadataSha256"] = digest
    return (canonical_json(receipt) + "\n").encode("utf-8")


def normalize_decimal(text: str) -> str:
    return format(Decimal(text), ".2f")


def expected_plain_rows(rows=None):
    src = rows if rows is not None else ROWS
    ordered = sorted((dict(zip(["entry_id", "region", "label", "qty", "amount", "note"], r))
                      for r in src), key=lambda r: r["entry_id"])
    result = []
    for row in ordered:
        if row["amount"] is not None:
            row["amount"] = normalize_decimal(row["amount"])
        result.append(row)
    return result


def expected_plain_machine_rows(rows=None):
    out = []
    for r in expected_plain_rows(rows):
        entry_id = r["entry_id"]
        if entry_id > 9007199254740991 or entry_id < -9007199254740991:
            entry_id = str(entry_id)
        out.append([
            r["amount"], entry_id, r["label"],
            r["note"], r["qty"], r["region"],
        ])
    return out


def csv_field(value) -> str:
    text = "" if value is None else str(value)
    if any(ch in text for ch in ',"\r\n'):
        return '"' + text.replace('"', '""') + '"'
    return text


def expected_csv_bytes(keys, rows):
    lines = [",".join(csv_field(k) for k in keys)]
    for row in rows:
        lines.append(",".join(csv_field(v) for v in row))
    return ("\r\n".join(lines) + "\r\n").encode("utf-8")


def expected_plain_exact_rows(rows=None):
    out = []
    for r in expected_plain_rows(rows):
        entry_id = r["entry_id"]
        if entry_id > 9007199254740991 or entry_id < -9007199254740991:
            entry_id = str(entry_id)
        out.append({
            '"ledger0"."amount"': r["amount"],
            '"ledger0"."entry_id"': entry_id,
            '"ledger0"."label"': r["label"],
            '"ledger0"."note"': r["note"],
            '"ledger0"."qty"': r["qty"],
            '"ledger0"."region"': r["region"],
        })
    return out


class Mad:
    def __init__(self, binary: Path):
        self.binary = Path(binary).resolve()
        messages = self.binary.parent / "Resources" / "Messages.json"
        if not messages.is_file():
            candidate = self.binary.parent.parent / "share" / "mad" / "messages" / "Messages.json"
            if candidate.is_file():
                messages = candidate
            else:
                repo = Path(__file__).resolve().parents[1] / "Resources" / "Messages.json"
                messages = repo if repo.is_file() else None
        self.messages = messages

    def env(self, home: Path) -> dict:
        home.mkdir(parents=True, exist_ok=True)
        (home / "tmp").mkdir(exist_ok=True)
        (home / "Library" / "Caches").mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.update({
            "HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(home / "tmp"), "TMP": str(home / "tmp"), "TEMP": str(home / "tmp"),
            "NO_COLOR": "1", "MAD_LOCALE": "en",
        })
        if os.name == "nt":
            win_home = home.resolve()
            for sub in ("AppData/Local", "AppData/Roaming", "Library/Caches",
                        "GNUstep/Library/Caches", "GNUstep/Library/ApplicationSupport", "recovery"):
                (win_home / sub).mkdir(parents=True, exist_ok=True)
            drive, tail = os.path.splitdrive(str(win_home))
            env.update({
                "HOME": str(win_home), "CFFIXED_USER_HOME": str(win_home),
                "USERPROFILE": str(win_home), "HOMEDRIVE": drive, "HOMEPATH": tail,
                "APPDATA": str(win_home / "AppData" / "Roaming"),
                "LOCALAPPDATA": str(win_home / "AppData" / "Local"),
                "TMPDIR": str(win_home / "tmp"), "TMP": str(win_home / "tmp"), "TEMP": str(win_home / "tmp"),
                "MAD_RECOVERY_DIR": str(win_home / "recovery"),
            })
        if self.messages is not None:
            env["MAD_CLI_MESSAGES"] = str(self.messages)
        return env

    def run(self, args, cwd: Path, home: Path, timeout: int = 180, text: bool = True):
        return subprocess.run([str(self.binary), *args], cwd=str(cwd), env=self.env(home),
                              input="" if text else b"", capture_output=True, text=text, timeout=timeout)


class Harness(Mad):
    def __init__(self, binary: Path):
        super().__init__(binary)


def run_json(proc):
    try:
        return json.loads(proc.stdout)
    except Exception:
        return {"__raw__": proc.stdout[:1000], "__stderr__": proc.stderr[:500]}


# ---------------------------------------------------------------------------
# Fixture publication builder
# ---------------------------------------------------------------------------

TYPE_CODE_TO_TOKEN = {
    0: "MADDataTypeBit", 1: "MADDataTypeBlob", 2: "MADDataTypeDate", 3: "MADDataTypeDateTime",
    5: "MADDataTypeFloat", 6: "MADDataTypeGeometry", 7: "MADDataTypeImage", 8: "MADDataTypeInteger",
    9: "MADDataTypeNumber", 10: "MADDataTypeSet", 11: "MADDataTypeString", 12: "MADDataTypeTime",
    13: "MADDataTypeTimeStamp", 14: "MADDataTypeYear", 15: "MADDataTypeUnknown", 16: "MADDataTypeDecimal",
    17: "MADDataTypeDouble", 18: "MADDataTypeEnum", 19: "MADDataTypeInt24", 20: "MADDataTypeLong",
    21: "MADDataTypeLongLong", 22: "MADDataTypeVarChar", 23: "MADDataTypeShort", 24: "MADDataTypeNull",
}
TYPE_TOKEN_ENCODING = {
    "MADDataTypeBit": "boolean", "MADDataTypeBlob": "base64", "MADDataTypeImage": "base64",
    "MADDataTypeGeometry": "base64", "MADDataTypeFloat": "decimal-string", "MADDataTypeDouble": "decimal-string",
    "MADDataTypeNumber": "decimal-string", "MADDataTypeInteger": "number", "MADDataTypeLong": "number",
    "MADDataTypeLongLong": "number", "MADDataTypeShort": "number", "MADDataTypeInt24": "number",
    "MADDataTypeYear": "number", "MADDataTypeDecimal": "decimal-string", "MADDataTypeString": "string",
    "MADDataTypeVarChar": "string", "MADDataTypeSet": "string", "MADDataTypeEnum": "string",
    "MADDataTypeDate": "string", "MADDataTypeTime": "string", "MADDataTypeTimeStamp": "string",
    "MADDataTypeDateTime": "string", "MADDataTypeUnknown": "string", "MADDataTypeNull": "string",
}


def logical_suffix(identifier: str) -> str:
    return identifier.split(".")[-1].strip('"')


class Fixture:
    def __init__(self, mad: Mad, work: Path, name: str, composed: bool = False,
                 rows=ROWS, large_rows: int = 0, parameterized: bool = False):
        self.mad = mad
        self.parameterized = parameterized
        self.genuine_parameter_digest = None
        self.genuine_parameter_fingerprint = None
        self.case = (work / name).resolve()
        if self.case.exists():
            shutil.rmtree(self.case)
        self.case.mkdir(parents=True)
        self.composed = composed
        self.rows = rows
        self.large_rows = large_rows
        self.home = self.case / "home"
        (self.home / "tmp").mkdir(parents=True)
        (self.home / "Library" / "Caches").mkdir(parents=True)
        self.doc = self.case / ("Composed.mad" if composed else "Doc.mad")
        self.cache = None
        self.genuine_receipt = None
        self.query_ids_by_name = {}
        self.root_query_id = None
        self.publication_counter = 0
        if composed:
            self._author_composed()
        elif large_rows:
            self._author_large()
        else:
            self._author_plain()
        self.refresh()
        self._locate_cache()
        self._read_genuine_entries()

    def env(self):
        return self.mad.env(self.home)

    def run(self, args, timeout=180):
        proc = subprocess.run([str(self.mad.binary), *args], cwd=str(self.case), env=self.env(),
                              input="", capture_output=True, text=True, timeout=timeout)
        return proc

    def json(self, args, timeout=180):
        proc = self.run([*args, "--json"], timeout=timeout)
        return proc, run_json(proc)

    def _capture_save(self, source_name, source_db, program_text):
        bindings = {source_name: {"driver": "sqlite3", "file": source_db.name}}
        (self.case / f"{source_name}-bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
        program = self.case / f"{source_name}.madql"
        program.write_text(program_text, encoding="utf-8")
        schema = self.case / f"{source_name}-schema.json"
        doc = self.case / f"{source_name}.mad"
        proc = self.run(["sources", "capture", "--bindings", bindings_path(source_name, self.case),
                         "--source", source_name, "--out", schema.name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"capture failed: {proc.stdout} {proc.stderr}")
        proc = self.run(["madql", "save", program.name, "--bindings", bindings_path(source_name, self.case),
                         "--snapshot", schema.name, "--out", doc.name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"madql save failed: {proc.stdout} {proc.stderr}")
        return doc

    def _author_plain(self):
        source = self.case / "ledger.sqlite3"
        con = sqlite3.connect(source)
        con.executescript(PLAIN_SCHEMA)
        con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", self.rows)
        con.commit()
        con.close()
        self.source = source
        bindings = {"ledger": {"driver": "sqlite3", "file": source.name}}
        (self.case / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
        program_text = PLAIN_PARAM_PROGRAM if self.parameterized else PLAIN_PROGRAM
        (self.case / "program.madql").write_text(program_text, encoding="utf-8")
        proc = self.run(["sources", "capture", "--bindings", "bindings.json", "--source", "ledger",
                         "--out", "schema.json", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"plain capture failed: {proc.stdout} {proc.stderr}")
        proc = self.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                         "--snapshot", "schema.json", "--out", self.doc.name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"plain save failed: {proc.stdout} {proc.stderr}")

    def _author_large(self):
        source = self.case / "ledger.sqlite3"
        con = sqlite3.connect(source)
        con.executescript(PLAIN_SCHEMA)
        rows = []
        for i in range(1, self.large_rows + 1):
            label = f"label-{i:05d}-" + "x" * 96
            note = f"note-{i:05d}"
            rows.append((i, "North" if i % 2 else "South", label, i % 7, f"{i}.00", note))
        self.large_expected_rows = rows
        self.rows = rows
        con.executemany("INSERT INTO ledger VALUES (?,?,?,?,?,?)", rows)
        con.commit()
        con.close()
        self.source = source
        bindings = {"ledger": {"driver": "sqlite3", "file": source.name}}
        (self.case / "bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
        (self.case / "program.madql").write_text(PLAIN_PROGRAM, encoding="utf-8")
        proc = self.run(["sources", "capture", "--bindings", "bindings.json", "--source", "ledger",
                         "--out", "schema.json", "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"large capture failed: {proc.stdout} {proc.stderr}")
        proc = self.run(["madql", "save", "program.madql", "--bindings", "bindings.json",
                         "--snapshot", "schema.json", "--out", self.doc.name, "--json"])
        if proc.returncode != 0:
            raise RuntimeError(f"large save failed: {proc.stdout} {proc.stderr}")

    def _author_composed(self):
        sources = {
            "invoices": ("invoices", "CREATE TABLE invoices(id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(12,2));",
                         [(1, "100.00"), (2, "250.00"), (3, "50.00")]),
            "rates": ("rates", "CREATE TABLE rates(id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(12,2));",
                      [(1, "2.00"), (2, "3.00"), (3, "4.00")]),
            "inventory": ("inventory", "CREATE TABLE inventory(id INTEGER PRIMARY KEY, amount INTEGER);",
                          [(1, 5), (2, -2), (3, 10)]),
        }
        for role, (table, ddl, rows) in sources.items():
            db = self.case / f"{role}.sqlite3"
            con = sqlite3.connect(db)
            con.executescript(ddl.replace(f"CREATE TABLE {table}", "CREATE TABLE amounts"))
            con.executemany("INSERT INTO amounts VALUES (?,?)", rows)
            con.commit()
            con.close()
            bindings = {role: {"driver": "sqlite3", "file": db.name}}
            (self.case / f"{role}-bindings.json").write_text(json.dumps(bindings), encoding="utf-8")
            program = self.case / f"{role}.madql"
            program.write_text(COMPOSED_QUERIES[role], encoding="utf-8")
            schema = self.case / f"{role}-schema.json"
            doc = self.case / f"{role}.mad"
            proc = self.run(["sources", "capture", "--bindings", bindings_path(role, self.case),
                             "--source", role, "--out", schema.name, "--json"])
            if proc.returncode != 0:
                raise RuntimeError(f"compose capture failed: {proc.stdout} {proc.stderr}")
            proc = self.run(["madql", "save", program.name, "--bindings", bindings_path(role, self.case),
                             "--snapshot", schema.name, "--out", doc.name, "--json"])
            if proc.returncode != 0:
                raise RuntimeError(f"compose save failed: {proc.stdout} {proc.stderr}")
        (self.case / "compose.json").write_text(json.dumps(COMPOSED_MANIFEST, indent=2), encoding="utf-8")
        for cmd in (["compose", "check", "compose.json"],
                    ["compose", "build", "compose.json", "--out", self.doc.name]):
            proc = self.run([*cmd, "--json"])
            if proc.returncode != 0:
                raise RuntimeError(f"{cmd} failed: {proc.stdout} {proc.stderr}")
        inspect = self.run(["inspect", self.doc.name, "--json"])
        data = run_json(inspect)
        for query in (data.get("document") or {}).get("queries", []):
            self.query_ids_by_name[query.get("name")] = query.get("id")
        self.root_query_id = self.query_ids_by_name.get("joined")

    def refresh(self):
        args = ["refresh", self.doc.name]
        if getattr(self, "parameterized", False):
            args += ["--param", "minimum=1"]
        proc, payload = self.json(args)
        if proc.returncode != 0 or not payload.get("ok"):
            raise RuntimeError(f"refresh failed: {proc.stdout} {proc.stderr}")
        if self.composed:
            proc, inspected = self.json(["inspect", self.doc.name])
            for query in (inspected.get("document") or {}).get("queries", []):
                self.query_ids_by_name[query.get("name")] = query.get("id")
            self.root_query_id = self.query_ids_by_name.get("joined")

    def _locate_cache(self):
        proc, inspected = self.json(["inspect", self.doc.name])
        cache_path = (inspected.get("cache") or {}).get("path")
        if isinstance(cache_path, str) and cache_path:
            candidate = Path(cache_path).parent
            if (candidate / "generation.json").is_file():
                self.cache = candidate
                self.genuine_receipt = json.loads((candidate / "generation.json").read_text(encoding="utf-8"))
                return
        raise RuntimeError(f"no genuine cache found: {inspected}")

    def _read_genuine_entries(self):
        r = self.genuine_receipt
        if getattr(self, "parameterized", False):
            self.genuine_parameter_digest = r.get("parameterDeclarationDigest")
            self.genuine_parameter_fingerprint = r.get("parameterValueFingerprint")
        self.genuine_entries = {}
        root_dir = self._template_entry("0", r)
        self.genuine_entries["0"] = root_dir
        for key, node in sorted((r.get("nodes") or {}).items(), key=lambda kv: int(kv[0])):
            self.genuine_entries[str(key)] = self._template_entry(str(key), node)

    def _template_entry(self, qid, manifest_entry):
        with open(self.cache / manifest_entry["columnMapFile"], "rb") as handle:
            map_plist = plistlib.load(handle)
        template_dir = self.case / "template-rows"
        template_dir.mkdir(exist_ok=True)
        template_row = template_dir / f"q{qid}.maddb"
        shutil.copyfile(self.cache / manifest_entry["rowFile"], template_row)
        return {
            "qid": qid,
            "map": map_plist,
            "rowFile": template_row,
            "columns": manifest_entry["columns"],
            "rowCount": manifest_entry["rowCount"],
        }

    def cleanup_cache(self):
        if self.cache is not None and self.cache.exists():
            shutil.rmtree(self.cache, ignore_errors=True)

    def role_for_query(self, qid: str):
        if qid == "0":
            return "joined" if self.composed else None
        for name, value in self.query_ids_by_name.items():
            if str(value) == str(qid):
                return name
        return None

    def _logical_rows_for_entry(self, qid, variant, zero, rows_by_role=None):
        if zero:
            return []
        if not self.composed:
            return expected_plain_rows(self.rows)
        role = self.role_for_query(qid)
        if rows_by_role is not None and role in rows_by_role:
            override = rows_by_role[role]
            if override and isinstance(override[0], dict):
                return [dict(row) for row in override]
            literal = COMPOSED_ROLES.get(role)
            if literal is None:
                return None
            suffixes = [logical_suffix(c) for c in literal["columns"]]
            return [dict(zip(suffixes, row)) for row in override]
        literal = COMPOSED_ROLES.get(role)
        if literal is None:
            # Reuse genuine template rows for unexpected roles.
            return None
        return [dict(zip([logical_suffix(c) for c in literal["columns"]], row))
                for row in literal["rows"]]

    def _copy_template_rows(self, entry):
        map_plist = entry["map"]
        physical = map_plist["columnKeys"]
        con = sqlite3.connect(f"file:{entry['rowFile']}?mode=ro", uri=True)
        old_tag = map_plist["tag"]
        rows = con.execute(f'SELECT {",".join(chr(34)+p+chr(34) for p in physical)} FROM "t{old_tag}"').fetchall()
        con.close()
        return [dict(zip([map_plist["columns"][p]["identifier"] for p in physical], row)) for row in rows]

    def _build_entry_files(self, entry, generation, tag, staging, row_dicts,
                           declared_count_override=None, sql_type_override=None,
                           extra_row_count=0):
        map_plist = dict(entry["map"])
        physical = list(map_plist["columnKeys"])
        old_tag = map_plist["tag"]
        physical_to_identifier = {p: map_plist["columns"][p]["identifier"] for p in physical}
        identifiers = [physical_to_identifier[p] for p in physical]
        row_path = staging / f"{generation}.maddb"
        shutil.copyfile(entry["rowFile"], row_path)
        old_table = f"t{old_tag}"
        con = sqlite3.connect(str(row_path))
        pragma_info = con.execute(f'PRAGMA table_info("{old_table}")').fetchall()
        sql_types = {row[1]: row[2] for row in pragma_info}
        if row_dicts is None:
            row_dicts = self._copy_template_rows(entry)

        def value_for(row, ident):
            if ident in row:
                return row[ident]
            suffix = logical_suffix(ident)
            if suffix in row:
                return row[suffix]
            return None

        insert_values = [[value_for(row, ident) for ident in identifiers]
                         for row in row_dicts]
        for i in range(extra_row_count):
            base = dict(zip(identifiers, insert_values[0]))
            chosen = None
            for ident in identifiers:
                if logical_suffix(ident) in ("entry_id", "id") and isinstance(base.get(ident), int):
                    chosen = ident
                    break
            if chosen is None:
                for ident in identifiers:
                    if isinstance(base.get(ident), int):
                        chosen = ident
                        break
            if chosen is None:
                chosen = identifiers[0]
            if isinstance(base.get(chosen), int):
                base[chosen] = base[chosen] + 100000 + i
            else:
                base[chosen] = f"extra{i}"
            insert_values.append([base.get(ident) for ident in identifiers])
        if sql_type_override is not None:
            target_suffix_or_ident, new_type = sql_type_override
            new_physical = []
            rebuilt_types = []
            for p in physical:
                ident = physical_to_identifier[p]
                sql_type = sql_types.get(p) or "TEXT"
                if ident == target_suffix_or_ident or logical_suffix(ident) == target_suffix_or_ident:
                    sql_type = new_type
                new_physical.append(f'"{p}"')
                rebuilt_types.append(f'"{p}" {sql_type}')
            con.execute(f'CREATE TABLE "rebuilt_result" ({", ".join(rebuilt_types)})')
            placeholders = ",".join("?" for _ in physical)
            con.executemany(f'INSERT INTO "rebuilt_result" VALUES ({placeholders})', insert_values)
            con.execute(f'DROP TABLE "{old_table}"')
            con.execute(f'ALTER TABLE "rebuilt_result" RENAME TO "{old_table}"')
        else:
            con.execute(f'DELETE FROM "{old_table}"')
            if insert_values:
                placeholders = ",".join("?" for _ in physical)
                cols_sql = ",".join(f'"{p}"' for p in physical)
                con.executemany(f'INSERT INTO "{old_table}" ({cols_sql}) VALUES ({placeholders})',
                                insert_values)
        con.execute(f'ALTER TABLE "{old_table}" RENAME TO "t{tag}"')
        con.commit()
        con.close()
        row_bytes = row_path.read_bytes()
        declared_count = declared_count_override if declared_count_override is not None else len(row_dicts)
        map_plist["tag"] = tag
        map_plist["urlFastCache"] = row_path.name
        map_plist["rowCounter"] = declared_count
        map_plist["madPublication"] = {
            "schema": "mad-publication-map-marker-v1",
            "publicationId": self.current_pub_id,
            "entryGeneration": generation,
            "queryIdentifier": entry["qid"],
            "receiptVersion": 3,
        }
        map_bytes = plistlib.dumps(map_plist, fmt=plistlib.FMT_BINARY)
        map_path = staging / f"{generation}.mdcache"
        map_path.write_bytes(map_bytes)
        cols = []
        for p in physical:
            c = map_plist["columns"][p]
            token = TYPE_CODE_TO_TOKEN[c["type"]]
            col = {"key": c["identifier"], "type": token, "encoding": TYPE_TOKEN_ENCODING[token]}
            if token in ("MADDataTypeDecimal", "MADDataTypeNumber") and int(c.get("dataPercision", 0)) > 0:
                col["scale"] = int(c["dataPercision"])
            cols.append(col)
        integrity = {
            "rowFileSha256": hashlib.sha256(row_bytes).hexdigest(),
            "rowFileBytes": len(row_bytes),
            "columnMapSha256": hashlib.sha256(map_bytes).hexdigest(),
            "columnMapBytes": len(map_bytes),
        }
        return {
            "generation": generation,
            "queryIdentifier": entry["qid"],
            "rowFile": row_path.name,
            "columnMapFile": map_path.name,
            "rowCount": declared_count,
            "columns": cols,
            "integrity": integrity,
        }

    def build_publication(self, variant="healthy", destination=None, evidence_overrides=None,
                          options_overrides=None, binding=None, document_sha_override=None,
                          interlocks=None, projection=None, zero=None,
                          definition_digest=None, sources=None, context_key=None,
                          context_binding=None, published_at=None, executed_at=None,
                          required_node_identifiers=None, derive_evidence=False,
                          trusted_context=None, evidence_extra=None,
                          omit_node_qids=None, extra_receipt_fields=None,
                          rows_by_role=None):
        self.publication_counter += 1
        staging = (destination or self.case / f"publication-{variant}-{self.publication_counter}").resolve()
        if staging.exists():
            shutil.rmtree(staging)
        staging.mkdir(parents=True)
        self.current_pub_id = str(uuid.uuid4())
        self.current_def_digest = definition_digest or DEFINITION_DIGEST
        context_key = context_key or CONTEXT_KEY
        context_binding = context_binding or CONTEXT_BINDING
        doc_sha = hashlib.sha256(self.doc.read_bytes()).hexdigest()
        now = int(time.time())
        if published_at is None:
            published_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 60))
        if executed_at is None:
            executed_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 360))
        zero_flag = (variant == "zero") if zero is None else zero
        entries = {}
        tag_counter = 6100 + self.publication_counter * 20
        is_composed_entries = list(self.genuine_entries.keys())
        if not self.composed:
            is_composed_entries = ["0"]
        for index, qid in enumerate(is_composed_entries):
            template = self.genuine_entries[qid]
            generation = str(uuid.uuid4()).lower()
            row_dicts = self._logical_rows_for_entry(qid, variant, zero_flag, rows_by_role)
            if variant == "bad_cell" and qid == "0" and row_dicts is not None and len(row_dicts) >= 2:
                row_dicts = [dict(row) for row in row_dicts]
                row_dicts[1]["qty"] = "oops"
            if variant == "wrong_count_digest" and qid == "0":
                literal_count = len(self.rows if not self.composed else COMPOSED_ROLES["joined"]["rows"])
                entries[qid] = self._build_entry_files(
                    template, generation, tag_counter + index, staging, row_dicts,
                    declared_count_override=literal_count, extra_row_count=1)
            elif variant == "wrong_schema_digest" and qid == "0":
                entries[qid] = self._build_entry_files(
                    template, generation, tag_counter + index, staging, row_dicts,
                    sql_type_override=('"ledger0"."amount"', "INTEGER") if not self.composed
                    else ("invoice_amount", "INTEGER"))
            else:
                entries[qid] = self._build_entry_files(
                    template, generation, tag_counter + index, staging, row_dicts)
        root_entry = entries["0"]
        node_entries = {}
        for qid, entry in entries.items():
            if qid == "0":
                continue
            node = dict(entry)
            node["queryIdentifier"] = qid
            node_entries[qid] = node
        if omit_node_qids:
            omit_set = {str(qid) for qid in omit_node_qids}
            node_entries = {qid: entry for qid, entry in node_entries.items() if qid not in omit_set}
        capabilities = [
            "content-integrity-sha-256", "execution-context-binding-v1",
            "execution-definition-digest-v1", "publication-associations-v1",
            "receipt-metadata-sha-256", "row-storage-mad-sqlite-result-v1",
        ]
        receipt_sources = sources if sources is not None else [{
            "driver": "sqlite3",
            "identity": {
                "scheme": "MAD-SOURCE-IDENTITY-V1", "algorithm": "hmac-sha256",
                "keyId": context_key, "digest": SOURCE_DIGEST,
            },
        }]
        receipt = {
            "version": 3,
            "publication": {"state": "committed"},
            "publicationId": self.current_pub_id,
            "queryIdentifier": "0",
            "publishedAt": published_at,
            "execution": {"id": str(uuid.uuid4()), "executedAt": executed_at},
            "documentRevisionSha256": doc_sha,
            "executionDefinition": {"scheme": "MAD-EXECUTION-DEFINITION-V1", "digest": self.current_def_digest},
            "executionContext": {
                "scheme": "MAD-EXECUTION-CONTEXT-V1", "scope": "user-local",
                "keyId": context_key, "binding": context_binding,
            },
            "rowStorage": {"format": "mad-sqlite-result", "version": 1},
            "requiredCapabilities": capabilities,
            "integrityAlgorithm": "sha-256",
            "sources": receipt_sources,
            "generation": root_entry["generation"],
            "rowFile": root_entry["rowFile"],
            "columnMapFile": root_entry["columnMapFile"],
            "rowCount": root_entry["rowCount"],
            "columns": root_entry["columns"],
            "integrity": root_entry["integrity"],
            "nodes": node_entries,
        }
        if extra_receipt_fields:
            receipt.update(extra_receipt_fields)
        if self.parameterized:
            receipt["parameter"] = {
                "declarationDigest": self.genuine_parameter_digest,
                "valueFingerprint": dict(self.genuine_parameter_fingerprint),
            }
        receipt_bytes = receipt_file_bytes(receipt)
        (staging / "generation.json").write_bytes(receipt_bytes)

        def update_receipt_integrity():
            nonlocal receipt_bytes
            payload = dict(receipt)
            payload.pop("metadataSha256", None)
            data = receipt_file_bytes(payload)
            receipt.update(payload)
            receipt_bytes = data
            (staging / "generation.json").write_bytes(data)

        if variant in ("same_count_damage", "damaged_root", "damaged_node"):
            target_qid = "0"
            if variant == "damaged_node":
                if not self.composed:
                    target_qid = "0"
                else:
                    target_qid = self._node_qid_for_role("invoices")
            target_entry = entries[target_qid]
            row_path = staging / target_entry["rowFile"]
            con = sqlite3.connect(str(row_path))
            table = f"t{tag_counter + list(entries.keys()).index(target_qid)}"
            if self.composed:
                if target_qid == "0":
                    col_ident, new_value = "invoice_amount", "101.00"
                else:
                    col_ident, new_value = logical_suffix(COMPOSED_ROLES["invoices"]["columns"][0]), "1251.00"
                # Find physical key for identifier.
                physical = self._physical_for_identifier(staging / target_entry["columnMapFile"], col_ident)
                con.execute(f'UPDATE "{table}" SET "{physical}" = ? WHERE rowid = 1', (new_value,))
            else:
                physical = self._physical_for_identifier(staging / target_entry["columnMapFile"],
                                                         '"ledger0"."label"')
                con.execute(f'UPDATE "{table}" SET "{physical}" = ? WHERE rowid = 1', ("alphX",))
            con.commit()
            con.close()
            damaged_bytes = row_path.read_bytes()
            if len(damaged_bytes) != target_entry["integrity"]["rowFileBytes"]:
                raise RuntimeError(f"{variant}: in-place mutation changed row file length")
            if variant == "same_count_damage" and not self.composed:
                pass

        files = []
        for path in sorted(staging.iterdir()):
            if path.is_file():
                files.append({"name": path.name, "source": str(path)})
        self.current_staging = staging
        self.current_entries = entries
        self.current_receipt = receipt
        self.current_published_at = published_at

        evidence_sources = [{
            "driver": source["driver"],
            "identityScheme": source["identity"]["scheme"],
            "identityAlgorithm": source["identity"]["algorithm"],
            "identityKeyId": source["identity"]["keyId"],
            "identityDigest": source["identity"]["digest"],
        } for source in receipt_sources]
        if derive_evidence:
            evidence = {"deriveFromDocument": True}
        else:
            evidence = {
                "executionDefinitionDigest": self.current_def_digest,
                "executionContextKeyId": context_key,
                "executionContextBinding": context_binding,
                "sources": evidence_sources,
                "requiredNodeIdentifiers": (sorted(required_node_identifiers, key=lambda x: int(x))
                                            if required_node_identifiers is not None
                                            else sorted(node_entries.keys(), key=lambda x: int(x))),
                "parameterDeclared": bool(self.parameterized),
                "parameterDeclarationDigest": self.genuine_parameter_digest if self.parameterized else None,
                "parameterValueFingerprint": (dict(self.genuine_parameter_fingerprint)
                                              if self.parameterized else None),
                "currentDocumentRevision": doc_sha,
            }
        if evidence_extra:
            for key, value in evidence_extra.items():
                if value is None:
                    evidence.pop(key, None)
                else:
                    evidence[key] = value
        if evidence_overrides:
            for key, value in evidence_overrides.items():
                if value is None:
                    evidence[key] = None
                else:
                    evidence[key] = value
        options = {
            "publicationId": self.current_pub_id,
            "selectedQueryIdentifiers": ["0"],
            "verificationDepth": "metadata-only",
            "adapter": "automatic",
        }
        if options_overrides:
            options.update(options_overrides)
        spec = {
            "document": str(self.doc),
            "documentSha256": document_sha_override or doc_sha,
            "provision": {"files": files},
            "evidence": evidence,
            "options": options,
            "binding": binding or ({
                "parameterDeclarationDigest": self.genuine_parameter_digest,
                "normalizedParameterValues": {"minimum": 1},
            } if self.parameterized else {
                "parameterDeclarationDigest": None,
                "normalizedParameterValues": None,
            }),
        }
        if trusted_context is not None:
            spec["trustedContext"] = trusted_context
        if interlocks:
            spec["interlocks"] = interlocks
        if projection is not None:
            spec["projection"] = projection
        spec_path = self.case / f"spec-{variant}-{self.publication_counter}.json"
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        return {
            "spec": spec_path,
            "staging": staging,
            "receipt": receipt,
            "entries": entries,
            "node_entries": node_entries,
            "published_at": published_at,
            "executed_at": executed_at,
            "publication_id": self.current_pub_id,
            "doc_sha": doc_sha,
            "files": files,
            "evidence": evidence,
        }

    def _node_qid_for_role(self, role):
        for name, value in self.query_ids_by_name.items():
            if name == role:
                return str(value)
        raise RuntimeError(f"no query role {role}")

    def _physical_for_identifier(self, map_path: Path, suffix_or_identifier: str):
        with open(map_path, "rb") as handle:
            plist = plistlib.load(handle)
        for physical in plist["columnKeys"]:
            ident = plist["columns"][physical]["identifier"]
            if ident == suffix_or_identifier or logical_suffix(ident) == suffix_or_identifier:
                return physical
        raise RuntimeError(f"no physical column for {suffix_or_identifier}")

    def run_harness(self, harness: Harness, spec: Path, report: Path, args,
                    timeout: int = 180, stdin_text=None, expect_ok=True):
        proc = subprocess.run(
            [str(harness.binary), "--spec", str(spec), "--report", str(report), "--", *args],
            cwd=str(self.case), env=harness.env(self.home), input=stdin_text,
            capture_output=True, text=True, timeout=timeout)
        if not expect_ok and proc.returncode == 0:
            pass
        report_data = {}
        try:
            report_data = json.loads(Path(report).read_text(encoding="utf-8"))
        except Exception:
            pass
        return proc, report_data

    def provision_only(self, harness: Harness, spec: Path, report: Path):
        proc = subprocess.run(
            [str(harness.binary), "--spec", str(spec), "--report", str(report), "--provision-only"],
            cwd=str(self.case), env=harness.env(self.home), capture_output=True, text=True, timeout=120)
        return proc, report_data(report)


def bindings_path(role, case: Path) -> str:
    return f"{role}-bindings.json"


def report_data(path: Path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except Exception:
        return {}


class ServeHarnessSession:
    def __init__(self, fixture: Fixture, harness: Harness, spec: Path, report: Path):
        self.fixture = fixture
        self.harness = harness
        self.spec = spec
        self.report = report
        self.proc = None
        self.next_id = 1
        self.stderr_lines = []

    def _drain(self):
        try:
            for line in self.proc.stderr:
                self.stderr_lines.append(line)
                if len(self.stderr_lines) > 200:
                    del self.stderr_lines[:100]
        except Exception:
            pass

    def __enter__(self):
        self.proc = subprocess.Popen(
            [str(self.harness.binary), "--spec", str(self.spec), "--report", str(self.report), "--", "serve"],
            cwd=str(self.fixture.case), env=self.harness.env(self.fixture.home),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        threading.Thread(target=self._drain, daemon=True).start()
        return self

    def __exit__(self, *exc):
        try:
            if self.proc is not None and self.proc.poll() is None:
                self.proc.stdin.write(json.dumps({"id": 999999, "method": "shutdown", "params": {}}) + "\n")
                self.proc.stdin.flush()
                self.proc.wait(timeout=15)
        except Exception:
            pass
        finally:
            if self.proc is not None and self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait(timeout=5)

    def request(self, method, params, req_id=None):
        if req_id is None:
            req_id = self.next_id
            self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": req_id, "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            return {"__empty__": "".join(self.stderr_lines)[:800]}
        try:
            return json.loads(line)
        except Exception:
            return {"__raw__": line[:800]}

    def open(self, path):
        return self.request("open", {"path": str(path)})

    def node_result(self, handle, query=None, summary=False, exact=False):
        params = {"handle": handle, "summary": summary}
        if query is not None:
            params["query"] = query
        if exact:
            params["exact"] = True
        return self.request("node-result", params)

    def export(self, handle, fmt="csv", query=None, generation=None, path=None):
        params = {"handle": handle, "format": fmt}
        if query is not None:
            params["query"] = query
        if generation is not None:
            params["generation"] = generation
        if path is not None:
            params["path"] = str(path)
        return self.request("export", params)


def handle_record(report: dict, index: int = 0):
    handles = report.get("handles") or []
    return handles[index] if index < len(handles) else {}


def check_cleanup(name: str, report: dict, index: int = 0):
    if not isinstance(report, dict) or "handles" not in report:
        check(name, False, report)
        return False
    handles = report.get("handles") or []
    if not handles:
        return True
    ok = True
    for rec in handles:
        if not (isinstance(rec, dict) and rec.get("isClosed") is True
                and rec.get("hasActivePins") is False
                and rec.get("activeLeaseCount") == 0
                and rec.get("leasedConnectionCount") == 0
                and rec.get("pendingConnectionCount") == 0
                and rec.get("snapshotDirectoryExists") is False):
            ok = False
            break
    check(name, ok, handles)
    return ok


# ---------------------------------------------------------------------------
# Sections
# ---------------------------------------------------------------------------

def section_projection(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "A-plain")
    projection_steps = [
        {"op": "metadata", "query": "0"},
        {"op": "raw-metadata", "query": "0"},
        {"op": "structure", "query": "0", "fresh": False},
        {"op": "metadata", "query": "0"},
        {"op": "consume", "query": "0", "fresh": True},
        {"op": "metadata", "query": "0"},
        {"op": "raw-metadata", "query": "0"},
        {"op": "consume", "query": "0", "fresh": False},
        {"op": "structure", "query": "0", "fresh": False},
        {"op": "close"},
    ]
    healthy = f.build_publication("healthy", projection=projection_steps)
    report = f.case / "projection-healthy.json"
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(healthy["spec"]), "--report", str(report), "--projection"],
        cwd=str(f.case), env=harness.env(f.home), capture_output=True, text=True, timeout=180)
    data = report_data(report)
    steps = (data.get("projection") or {}).get("steps", [])
    check("A projection run succeeds", proc.returncode == 0 and len(steps) >= 10,
          {"rc": proc.returncode, "report": data, "stderr": proc.stderr[:500]})
    if len(steps) >= 10:
        meta, raw_meta, structure, meta_after, consume = steps[:5]
        meta_after_consume, raw_meta_after, consume_reuse, structure_reuse = steps[5:9]
        check("A metadata projection is declared-only and does no work",
              meta.get("declaredRowCount") == 6 and meta.get("observedRowCount") is None
              and meta.get("structureState") == "unobserved"
              and meta.get("contentVerificationState") == "unchecked"
              and meta.get("declaredOnly") is True and meta.get("structurallyAvailable") is False
              and meta.get("contentVerified") is False and meta.get("mayConsumeRows") is False
              and meta.get("reusedCurrentVerification") is False
              and meta.get("totalsBefore") == meta.get("totalsAfter"),
              meta)
        check("A raw metadata observation carries declared count and unknown observed count",
              raw_meta.get("entry", {}).get("declaredRowCount") == 6
              and raw_meta.get("entry", {}).get("observedRowCount") is None
              and raw_meta.get("structurallyAvailable") is False
              and raw_meta.get("mayConsumeRows") is False, raw_meta)
        check("A cold structural observation establishes observed count and content",
              structure.get("observedRowCount") == 6 and structure.get("declaredRowCount") == 6
              and structure.get("structureState") == "valid"
              and structure.get("contentVerificationState") == "verified"
              and structure.get("structurallyAvailable") is True
              and structure.get("mayConsumeRows") is False
              and structure.get("rowConsumptionRefusalReason") == "inspection_only"
              and structure.get("reusedCurrentVerification") is False
              and structure.get("rowBytesHashedDuringObservation", 0) > 0,
              structure)
        check("A metadata projection after structure/consume remains declared-only (no relabeling)",
              meta_after.get("observedRowCount") is None and meta_after_consume.get("observedRowCount") is None
              and meta_after.get("structureState") == "unobserved"
              and meta_after.get("contentVerificationState") == "unchecked"
              and meta_after.get("declaredOnly") is True
              and meta_after_consume.get("structureState") == "unobserved"
              and meta_after_consume.get("contentVerificationState") == "unchecked"
              and meta_after_consume.get("declaredOnly") is True
              and meta_after_consume.get("mayConsumeRows") is False
              and meta_after.get("totalsBefore") == meta_after.get("totalsAfter")
              and meta_after_consume.get("totalsBefore") == meta_after_consume.get("totalsAfter"),
              {"meta_after": meta_after, "meta_after_consume": meta_after_consume})
        raw_entry = raw_meta_after.get("entry", {})
        check("A raw metadata observation after consume exposes only retained facts",
              raw_entry.get("observedRowCount") == 6
              and raw_entry.get("structureState") == "valid"
              and raw_entry.get("contentVerificationState") == "verified"
              and raw_entry.get("mayConsumeRows") is False
              and raw_meta_after.get("rowBytesHashedDuringObservation") == 0
              and raw_meta_after.get("snapshotBytesCopiedDuringObservation") == 0,
              raw_meta_after)
        check("A fresh consume observation verifies and permits rows",
              consume.get("mayConsumeRows") is True and consume.get("observedRowCount") == 6
              and consume.get("contentVerified") is True
              and consume.get("failureError") is None
              and consume.get("rowBytesHashedDuringObservation", 0) > 0
              and consume.get("reusedCurrentVerification") is False,
              consume)
        check("A reused consume/structure observation performs no new hash",
              consume_reuse.get("mayConsumeRows") is True
              and consume_reuse.get("reusedCurrentVerification") is True
              and consume_reuse.get("rowBytesHashedDuringObservation") == 0
              and consume_reuse.get("snapshotBytesCopiedDuringObservation") == 0
              and consume_reuse.get("totalsBefore") == consume_reuse.get("totalsAfter")
              and structure_reuse.get("structurallyAvailable") is True
              and structure_reuse.get("reusedCurrentVerification") is True
              and structure_reuse.get("rowBytesHashedDuringObservation") == 0
              and structure_reuse.get("totalsBefore") == structure_reuse.get("totalsAfter"),
              {"consume_reuse": consume_reuse, "structure_reuse": structure_reuse})
    check_cleanup("A projection handle cleans up", data)
    f.cleanup_cache()

    # Empty result: unknown observed vs observed zero.
    z = Fixture(mad, work, "A-zero")
    zero_projection = [
        {"op": "metadata", "query": "0"},
        {"op": "structure", "query": "0", "fresh": False},
        {"op": "consume", "query": "0", "fresh": True},
        {"op": "metadata", "query": "0"},
        {"op": "close"},
    ]
    zero_pub = z.build_publication("zero", projection=zero_projection)
    zreport = z.case / "projection-zero.json"
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(zero_pub["spec"]), "--report", str(zreport), "--projection"],
        cwd=str(z.case), env=harness.env(z.home), capture_output=True, text=True, timeout=180)
    zd = report_data(zreport)
    zsteps = (zd.get("projection") or {}).get("steps", [])
    check("A-zero projection run succeeds", proc.returncode == 0 and len(zsteps) >= 4,
          {"rc": proc.returncode, "report": zd})
    if len(zsteps) >= 4:
        zm, zs, zc, zma = zsteps[:4]
        check("A-zero declared 0 is distinct from unknown observed count",
              zm.get("declaredRowCount") == 0 and zm.get("observedRowCount") is None, zm)
        check("A-zero structural observation reports observed zero",
              zs.get("observedRowCount") == 0 and zs.get("declaredRowCount") == 0
              and zs.get("structurallyAvailable") is True, zs)
        check("A-zero consume permits rows with observed zero",
              zc.get("mayConsumeRows") is True and zc.get("observedRowCount") == 0, zc)
        check("A-zero metadata after consume still reports unknown observed count",
              zma.get("observedRowCount") is None and zma.get("declaredRowCount") == 0, zma)
    check_cleanup("A-zero projection handle cleans up", zd)
    # CLI zero row result/summary/inspect/export
    zs_proc, zs_json = z.run_harness(harness, zero_pub["spec"], z.case / "zero-sum.json",
                                     ["result", z.doc.name, "--summary", "--json"])
    summary = json.loads(zs_proc.stdout or "{}")
    check("A-zero CLI summary reports rowCount 0 and verified structure",
          zs_proc.returncode == 0 and summary.get("rowCount") == 0
          and summary.get("verification") == {"structure": "verified", "rows": "not-read", "content": "verified"},
          {"rc": zs_proc.returncode, "out": zs_proc.stdout[:500], "err": zs_proc.stderr[:300]})
    zr_proc, _ = z.run_harness(harness, zero_pub["spec"], z.case / "zero-rows.json",
                               ["result", z.doc.name, "--json"])
    zr = json.loads(zr_proc.stdout or "{}") if zr_proc.returncode == 0 else {}
    check("A-zero CLI result returns no rows", zr_proc.returncode == 0 and zr.get("rows") == []
          and zr.get("rowCount") == 0 and zr.get("returned") == 0,
          {"rc": zr_proc.returncode, "out": zr_proc.stdout[:400]})
    zcsv = z.case / "zero.csv"
    ze_proc, _ = z.run_harness(harness, zero_pub["spec"], z.case / "zero-export.json",
                               ["export", z.doc.name, "--cached", "--format", "csv", "--out", str(zcsv)])
    expected_zero_csv = expected_csv_bytes(PLAIN_KEYS, [])
    check("A-zero CSV export writes the header only",
          ze_proc.returncode == 0 and zcsv.exists() and zcsv.read_bytes() == expected_zero_csv,
          {"rc": ze_proc.returncode, "bytes": zcsv.read_bytes() if zcsv.exists() else None})
    z.cleanup_cache()


def section_cli_result_export(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "B-plain")
    pub = f.build_publication("healthy")
    expected_machine = expected_plain_machine_rows()
    expected_rows = expected_plain_rows()

    # Summary
    proc, report = f.run_harness(harness, pub["spec"], f.case / "summary.json",
                                 ["result", f.doc.name, "--summary", "--json"])
    payload = json.loads(proc.stdout or "{}")
    expected_columns = [
        {"key": '"ledger0"."amount"', "name": "amount", "type": "Number", "encoding": "decimal-string"},
        {"key": '"ledger0"."entry_id"', "name": "entry_id", "type": "Integer", "encoding": "number"},
        {"key": '"ledger0"."label"', "name": "label", "type": "String", "encoding": "string"},
        {"key": '"ledger0"."note"', "name": "note", "type": "String", "encoding": "string"},
        {"key": '"ledger0"."qty"', "name": "qty", "type": "Integer", "encoding": "number"},
        {"key": '"ledger0"."region"', "name": "region", "type": "String", "encoding": "string"},
    ]
    check("B summary matches independent columns, count and verified state",
          proc.returncode == 0 and payload.get("rowCount") == len(ROWS)
          and [{"key": c["key"], "name": c["name"], "type": c["type"], "encoding": c["encoding"]}
               for c in payload.get("columns", [])] == expected_columns
          and payload.get("generation") == pub["receipt"]["generation"]
          and payload.get("verification") == {"structure": "verified", "rows": "not-read", "content": "verified"}
          and "rows" not in payload,
          {"rc": proc.returncode, "payload": payload})
    check_cleanup("B summary cleans up", report)

    # Verified inspect reports the observed count, generation, published time and honest state.
    insp_proc, insp_report = f.run_harness(harness, pub["spec"], f.case / "inspect-ok.json",
                                           ["inspect", f.doc.name, "--json"])
    inspected = json.loads(insp_proc.stdout or "{}")
    insp_cache = inspected.get("cache") or {}
    check("B verified inspect reports available observed rows and verified state",
          insp_proc.returncode == 0 and insp_cache.get("available") is True
          and insp_cache.get("rowCount") == 6
          and insp_cache.get("generation") == pub["receipt"]["generation"]
          and insp_cache.get("publishedAt") == pub["published_at"]
          and insp_cache.get("verification") == {
              "structure": "verified", "rows": "not-read", "content": "verified"},
          {"rc": insp_proc.returncode, "inspected": inspected})
    check_cleanup("B verified inspect cleans up", insp_report)

    # JSON rows + exact values
    proc, report = f.run_harness(harness, pub["spec"], f.case / "rows.json",
                                 ["result", f.doc.name, "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("B result JSON rows match literal independent values",
          proc.returncode == 0 and payload.get("rows") == expected_machine
          and payload.get("rowCount") == 6 and payload.get("returned") == 6
          and payload.get("truncated") is False
          and payload.get("generation") == pub["receipt"]["generation"],
          {"rc": proc.returncode, "rows": payload.get("rows")})
    check_cleanup("B rows cleans up", report)

    # limit/offset/columns
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "slice.json",
                            ["result", f.doc.name, "--json", "--offset", "1", "--limit", "2"])
    sliced = json.loads(proc.stdout or "{}")
    check("B result limit/offset returns the exact slice and truncation flag",
          proc.returncode == 0 and sliced.get("rows") == expected_machine[1:3]
          and sliced.get("returned") == 2 and sliced.get("rowCount") == 6
          and sliced.get("truncated") is True, {"payload": sliced})
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "cols.json",
                            ["result", f.doc.name, "--json", "--columns", '"ledger0"."region","ledger0"."entry_id"'])
    cols = json.loads(proc.stdout or "{}")
    check("B result --columns preserves projection order",
          proc.returncode == 0
          and [c["key"] for c in cols.get("columns", [])] == ['"ledger0"."region"', '"ledger0"."entry_id"']
          and cols.get("rows") == [[r[5], r[1]] for r in expected_machine],
          {"payload": cols})

    # CSV stdout streaming and file export
    proc = subprocess.run([str(harness.binary), "--spec", str(pub["spec"]),
                           "--report", str(f.case / "csv-stdout.json"), "--",
                           "result", f.doc.name, "--format", "csv"],
                          cwd=str(f.case), env=harness.env(f.home), input="",
                          capture_output=True, timeout=180)
    expected_csv = expected_csv_bytes(PLAIN_KEYS, expected_machine)
    check("B result CSV stdout bytes match independent CSV",
          proc.returncode == 0 and proc.stdout == expected_csv,
          {"rc": proc.returncode, "out": proc.stdout[:400], "expected": expected_csv[:200]})
    proc = subprocess.run([str(harness.binary), "--spec", str(pub["spec"]),
                           "--report", str(f.case / "ndjson-stdout.json"), "--",
                           "result", f.doc.name, "--format", "ndjson"],
                          cwd=str(f.case), env=harness.env(f.home), input="",
                          capture_output=True, timeout=180)
    nd_lines = [json.loads(line) for line in proc.stdout.decode("utf-8").splitlines() if line.strip()]
    check("B result NDJSON stdout streams schema, exact rows and end record",
          proc.returncode == 0 and len(nd_lines) == 8
          and nd_lines[0].get("type") == "schema"
          and [c["key"] for c in nd_lines[0].get("columns", [])] == PLAIN_KEYS
          and [rec.get("values") for rec in nd_lines[1:7]] == expected_machine
          and nd_lines[7] == {"type": "end", "ok": True, "returned": 6,
                              "rowCount": 6, "truncated": False},
          {"rc": proc.returncode, "lines": nd_lines[:9], "stderr": proc.stderr[:200]})
    csv_file = f.case / "result.csv"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "csv-file.json",
                                 ["result", f.doc.name, "--format", "csv", "--out", str(csv_file)])
    check("B result CSV file matches independent CSV",
          proc.returncode == 0 and csv_file.exists() and csv_file.read_bytes() == expected_csv,
          {"rc": proc.returncode, "stderr": proc.stderr[:300]})
    check_cleanup("B CSV file cleans up", report)

    # Export CSV, JSON, exact JSON, text; compare with ordinary v1/v2 same fixture.
    ordinary = Fixture(mad, work, "B-ordinary")
    ordinary_csv = ordinary.case / "ordinary.csv"
    op = ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "csv", "--out", str(ordinary_csv)])
    if op.returncode != 0:
        raise RuntimeError(f"ordinary export failed: {op.stdout} {op.stderr}")
    verify_csv = f.case / "verify.csv"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "export-csv.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(verify_csv)])
    check("B export CSV file matches independent bytes and ordinary fixture bytes",
          proc.returncode == 0 and verify_csv.exists()
          and verify_csv.read_bytes() == expected_csv
          and verify_csv.read_bytes() == ordinary_csv.read_bytes(),
          {"rc": proc.returncode, "stderr": proc.stderr[:300]})
    check_cleanup("B export CSV cleans up", report)

    ordinary_exact = ordinary.case / "ordinary-exact.json"
    op = ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "json", "--exact",
                       "--out", str(ordinary_exact)])
    if op.returncode != 0:
        raise RuntimeError(f"ordinary exact export failed: {op.stdout} {op.stderr}")
    verify_exact = f.case / "verify-exact.json"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "export-exact.json",
                                 ["export", f.doc.name, "--cached", "--format", "json", "--exact",
                                  "--out", str(verify_exact)])
    exact_obj = json.loads(verify_exact.read_text(encoding="utf-8")) if verify_exact.exists() else {}
    check("B exact JSON export has literal typed values and mad.report/2 metadata",
          proc.returncode == 0 and exact_obj.get("format") == "mad.report/2"
          and exact_obj.get("rows") == expected_plain_exact_rows()
          and [c["key"] for c in exact_obj.get("columns", [])] == PLAIN_KEYS,
          {"rc": proc.returncode, "exact": exact_obj})
    check("B exact JSON export bytes match ordinary writer output",
          proc.returncode == 0 and verify_exact.exists() and ordinary_exact.exists()
          and verify_exact.read_bytes() == ordinary_exact.read_bytes(),
          {"verified": verify_exact.read_bytes()[:200] if verify_exact.exists() else None,
           "ordinary": ordinary_exact.read_bytes()[:200] if ordinary_exact.exists() else None})
    check_cleanup("B exact export cleans up", report)

    ordinary_json = ordinary.case / "ordinary.json"
    ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "json", "--out", str(ordinary_json)])
    verify_json = f.case / "verify.json"
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "export-json.json",
                            ["export", f.doc.name, "--cached", "--format", "json", "--out", str(verify_json)])
    check("B legacy JSON export bytes match ordinary writer output",
          proc.returncode == 0 and verify_json.exists() and ordinary_json.exists()
          and verify_json.read_bytes() == ordinary_json.read_bytes(),
          {"rc": proc.returncode})

    ordinary_text = ordinary.case / "ordinary.txt"
    ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "text",
                  "--out", str(ordinary_text)])
    verify_text = f.case / "verify.txt"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "export-text.json",
                                 ["export", f.doc.name, "--cached", "--format", "text",
                                  "--out", str(verify_text)])
    check("B text export bytes match ordinary writer output",
          proc.returncode == 0 and verify_text.exists() and ordinary_text.exists()
          and verify_text.read_bytes() == ordinary_text.read_bytes()
          and len(verify_text.read_bytes()) > 0,
          {"rc": proc.returncode, "stderr": proc.stderr[:200]})
    check_cleanup("B text export cleans up", report)

    # Invalid arguments / contract comparisons (ordinary vs verified).
    def invocation_result(fixture, harness_obj, spec, args):
        if harness_obj is None:
            proc = fixture.run(args)
            payload = run_json(proc) if "--json" in args else {}
            return proc.returncode, proc.stdout, proc.stderr, payload
        proc, _ = fixture.run_harness(harness_obj, spec, fixture.case / "inv.json", args)
        payload = run_json(proc) if "--json" in args else {}
        return proc.returncode, proc.stdout, proc.stderr, payload

    bad_args = [
        ["result", "DOC", "--format", "xml", "--json"],
        ["result", "DOC", "--format", "csv", "--vertical", "--json"],
        ["result", "DOC", "--columns", "nope", "--json"],
        ["result", "DOC", "--limit", "abc", "--json"],
        ["export", "DOC", "--cached", "--format", "nope", "--out", "x.out", "--json"],
    ]
    for index, template in enumerate(bad_args):
        args = [a.replace("DOC", f.doc.name) for a in template]
        v_rc, v_out, v_err, v_payload = invocation_result(f, harness, pub["spec"], args)
        o_args = [a.replace("DOC", ordinary.doc.name) for a in template]
        o_rc, o_out, o_err, o_payload = invocation_result(ordinary, None, None, o_args)
        v_err_obj = v_payload.get("error", {}) if isinstance(v_payload, dict) else {}
        o_err_obj = o_payload.get("error", {}) if isinstance(o_payload, dict) else {}
        check(f"B invalid argument case {index + 1} matches ordinary contract",
              v_rc == o_rc and v_rc != 0
              and v_err_obj.get("code") == o_err_obj.get("code"),
              {"verified": (v_rc, v_err_obj), "ordinary": (o_rc, o_err_obj)})

    # --max-age-seconds and --generation
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "age-ok.json",
                            ["result", f.doc.name, "--summary", "--json", "--max-age-seconds", "3600"])
    check("B max-age accepts a fresh verified publication", proc.returncode == 0)
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "age-stale.json",
                            ["result", f.doc.name, "--summary", "--json", "--max-age-seconds", "1"])
    stale = json.loads(proc.stdout or "{}")
    check("B max-age refuses a stale verified publication with E_STALE",
          proc.returncode == 4 and stale.get("error", {}).get("code") == "E_STALE", stale)
    gen = pub["receipt"]["generation"]
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "gen-ok.json",
                            ["result", f.doc.name, "--summary", "--json", "--generation", gen])
    check("B reviewed generation matching the pinned entry succeeds", proc.returncode == 0)
    wrong_gen = "12345678-1234-4123-8123-123456789012"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "gen-bad.json",
                                 ["result", f.doc.name, "--json", "--generation", wrong_gen])
    payload = json.loads(proc.stdout or "{}")
    check("B wrong reviewed generation refuses before output",
          proc.returncode == 4 and payload.get("ok") is False
          and payload.get("error", {}).get("code") == "E_GENERATION" and "rows" not in payload,
          payload)
    check_cleanup("B generation refusal cleans up", report)
    reviewed_out = f.case / "reviewed.csv"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "reviewed-export.json",
                                 ["export", f.doc.name, "--format", "csv",
                                  "--generation", gen, "--out", str(reviewed_out)])
    check("B reviewed generation export matches independent CSV",
          proc.returncode == 0 and reviewed_out.exists()
          and reviewed_out.read_bytes() == expected_csv,
          {"rc": proc.returncode, "stderr": proc.stderr[:200]})
    check_cleanup("B reviewed export cleans up", report)
    check("B saved document bytes unchanged after all verified reads/exports",
          hashlib.sha256(f.doc.read_bytes()).hexdigest() == pub["doc_sha"])
    ordinary.cleanup_cache()
    f.cleanup_cache()


def section_refusals(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "C-plain")

    def verify_refusal(label, variant, *, extra_spec=None, expect_inspect_available=False,
                       unavailable=False, extra_check=None):
        pub = f.build_publication(variant, **(extra_spec or {}))
        # Make the source unavailable: delivery must never contact a provider.
        source = f.case / "ledger.sqlite3"
        backup = f.case / "ledger.offline"
        if source.exists():
            source.rename(backup)
        try:
            proc, report = f.run_harness(harness, pub["spec"], f.case / f"{variant}-result.json",
                                         ["result", f.doc.name, "--json"])
            payload = json.loads(proc.stdout or "{}")
            out_file = f.case / f"{variant}-out.bin"
            out_file.write_bytes(SENTINEL)
            proc_exp, report_exp = f.run_harness(harness, pub["spec"], f.case / f"{variant}-export.json",
                                                 ["export", f.doc.name, "--cached", "--format", "csv",
                                                  "--out", str(out_file)])
            staging = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
            inspect_result = f.run_harness(harness, pub["spec"], f.case / f"{variant}-inspect.json",
                                           ["inspect", f.doc.name, "--json"])
            inspect_payload = json.loads(inspect_result[0].stdout or "{}")
            cache = inspect_payload.get("cache") or {}
            ok = (proc.returncode == 4 and payload.get("ok") is False
                  and payload.get("error", {}).get("code") == "E_GENERATION"
                  and "rows" not in payload
                  and proc_exp.returncode == 4
                  and out_file.read_bytes() == SENTINEL and not staging
                  and inspect_result[0].returncode == 0
                  and cache.get("available") is False and cache.get("rowCount") is None
                  and cache.get("verification") == {
                      "structure": "unavailable" if unavailable else "invalid",
                      "rows": "not-read", "content": "not-checked"}
                  and bool(cache.get("detail")))
            if unavailable:
                ok = ok and cache.get("verification", {}).get("structure") == "unavailable"
            check(label + ": result/export refuse with E_GENERATION/4, zero output, sentinel preserved",
                  ok, {"result": (proc.returncode, payload),
                       "export": (proc_exp.returncode, proc_exp.stdout[:200], proc_exp.stderr[:200]),
                       "inspect": cache, "staging": staging})
            check_cleanup(label + " refusal cleans up", report)
            if extra_check:
                extra_check(pub, proc, payload, inspect_payload)
        finally:
            if backup.exists():
                backup.rename(source)

    # Matching digest with wrong SQLite count and wrong schema
    verify_refusal("C wrong count with matching digest", "wrong_count_digest")
    verify_refusal("C wrong schema with matching digest", "wrong_schema_digest")
    # Same-count content damage
    verify_refusal("C same-count content damage", "same_count_damage")

    # Missing / mismatched evidence
    verify_refusal("C missing definition evidence", "healthy", unavailable=True,
                   extra_spec={"evidence_overrides": {"executionDefinitionDigest": None}})
    verify_refusal("C mismatched definition evidence", "healthy", unavailable=True,
                   extra_spec={"evidence_overrides": {"executionDefinitionDigest": "9" * 64}})
    verify_refusal("C mismatched context evidence", "healthy", unavailable=True,
                   extra_spec={"evidence_overrides": {"executionContextBinding": "8" * 64}})
    verify_refusal("C mismatched source evidence", "healthy",
                   extra_spec={"evidence_overrides": {"sources": [{
                       "driver": "sqlite3", "identityScheme": "MAD-SOURCE-IDENTITY-V1",
                       "identityAlgorithm": "hmac-sha256", "identityKeyId": CONTEXT_KEY,
                       "identityDigest": "7" * 64,
                   }]}})
    verify_refusal("C missing required node evidence", "healthy",
                   extra_spec={"evidence_overrides": {"requiredNodeIdentifiers": ["12"]}})
    verify_refusal("C wrong expected publication", "healthy", unavailable=True,
                   extra_spec={"options_overrides": {"publicationId": str(uuid.uuid4())}})
    verify_refusal("C wrong expected generation", "healthy", unavailable=True,
                   extra_spec={"options_overrides": {"expectedGenerations": {"0": str(uuid.uuid4())}}})
    verify_refusal("C document identity changed", "healthy", unavailable=True,
                   extra_spec={"document_sha_override": "a" * 64})
    verify_refusal("C mismatched parameter binding evidence", "healthy", unavailable=True,
                   extra_spec={"binding": {"parameterDeclarationDigest": "b" * 64,
                                           "normalizedParameterValues": {"x": 1}}})

    # Wrong reviewed generation on a second valid publication: preserve sentinel and no fallback.
    pub_a = f.build_publication("healthy")
    pub_b = f.build_publication("healthy")
    sentinel = f.case / "wrong-gen-sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    proc, report = f.run_harness(harness, pub_a["spec"], f.case / "wrong-gen.json",
                                 ["export", f.doc.name, "--format", "csv",
                                  "--generation", pub_b["receipt"]["generation"],
                                  "--out", str(sentinel)])
    payload = json.loads(proc.stdout or "{}") if proc.stdout.strip().startswith("{") else {}
    check("C generation from another publication refuses without substitution",
          proc.returncode == 4 and sentinel.read_bytes() == SENTINEL
          and not [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")],
          {"rc": proc.returncode, "out": proc.stdout[:400], "err": proc.stderr[:300]})
    check_cleanup("C wrong-generation refusal cleans up", report)

    # Successful offline delivery with the source removed.
    pub = f.build_publication("healthy")
    source = f.case / "ledger.sqlite3"
    backup = f.case / "ledger.offline"
    source.rename(backup)
    try:
        proc, report = f.run_harness(harness, pub["spec"], f.case / "offline-ok.json",
                                     ["result", f.doc.name, "--json"])
        payload = json.loads(proc.stdout or "{}")
        check("C verified delivery works offline without source contact",
              proc.returncode == 0 and payload.get("rows") == expected_plain_machine_rows(),
              {"rc": proc.returncode, "payload": payload})
        check_cleanup("C offline success cleans up", report)
    finally:
        backup.rename(source)

    # Configured adapter checks
    for adapter in ("automatic", "descriptor", "snapshot"):
        pub = f.build_publication("healthy", options_overrides={"adapter": adapter})
        proc, report = f.run_harness(harness, pub["spec"], f.case / f"adapter-{adapter}.json",
                                     ["result", f.doc.name, "--summary", "--json"])
        if adapter == "descriptor":
            if sys.platform.startswith(("linux", "win32")):
                check("C unsupported descriptor adapter refuses controlled",
                      proc.returncode == 4 and json.loads(proc.stdout or "{}").get("error", {}).get("code") == "E_GENERATION",
                      {"rc": proc.returncode, "out": proc.stdout[:300]})
            else:
                check("C descriptor adapter delivers summary",
                      proc.returncode == 0, {"rc": proc.returncode, "out": proc.stdout[:300], "err": proc.stderr[:300]})
        else:
            check(f"C {adapter} adapter delivers summary", proc.returncode == 0,
                  {"rc": proc.returncode, "out": proc.stdout[:300], "err": proc.stderr[:300]})
        check_cleanup(f"C {adapter} adapter cleans up", report)
    f.cleanup_cache()


def section_destinations_stdout(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "D-plain")

    # Successful atomic replacement of an existing sentinel
    pub = f.build_publication("healthy")
    dest = f.case / "replace.csv"
    dest.write_bytes(SENTINEL)
    proc, report = f.run_harness(harness, pub["spec"], f.case / "replace.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(dest)])
    check("D successful file export atomically replaces destination",
          proc.returncode == 0 and dest.read_bytes() == expected_csv_bytes(PLAIN_KEYS, expected_plain_machine_rows())
          and not [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")],
          {"rc": proc.returncode, "bytes": dest.read_bytes()[:200]})
    check_cleanup("D replace export cleans up", report)

    # Destination collision protection
    dest2 = f.case / "collision.csv"
    dest2.write_bytes(SENTINEL)
    proc, report = f.run_harness(harness, pub["spec"], f.case / "clobber.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv",
                                  "--out", str(dest2), "--no-clobber", "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("D no-clobber preserves destination with E_CONFLICT",
          proc.returncode == 7 and payload.get("error", {}).get("code") == "E_CONFLICT"
          and dest2.read_bytes() == SENTINEL, payload)
    check_cleanup("D no-clobber cleans up", report)

    # Document destination refused
    doc_before = f.doc.read_bytes()
    proc, report = f.run_harness(harness, pub["spec"], f.case / "docdest.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv",
                                  "--out", str(f.doc), "--json"])
    check("D export destination equal to document refused preserving document",
          proc.returncode != 0 and f.doc.read_bytes() == doc_before, {"rc": proc.returncode})
    check_cleanup("D document destination cleans up", report)

    # Cancellation during initial verified consumption: zero data, sentinel, no staging, E_CANCELLED
    cancel_pub = f.build_publication("healthy", interlocks=[
        {"stage": "row_open_before_hash", "after": 1, "action": "cancel"}])
    for args_label, args_factory in (
        ("export file", lambda p: ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(p)]),
        ("result file", lambda p: ["result", f.doc.name, "--format", "csv", "--out", str(p)]),
    ):
        dest = f.case / f"cancel-{args_label.replace(' ', '-')}.csv"
        dest.write_bytes(SENTINEL)
        proc, report = f.run_harness(harness, cancel_pub["spec"], f.case / "cancel.json",
                                     args_factory(dest))
        staging = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
        check(f"D cancellation on {args_label} preserves sentinel and exits nonzero",
              proc.returncode == 130 and dest.read_bytes() == SENTINEL and not staging
              and proc.stdout.strip() == "",
              {"rc": proc.returncode, "stdout": proc.stdout[:200], "stderr": proc.stderr[:200],
               "staging": staging})
        check_cleanup(f"D cancellation on {args_label} cleans up", report)
    # Cancellation JSON envelope
    proc, _ = f.run_harness(harness, cancel_pub["spec"], f.case / "cancel-json.json",
                            ["result", f.doc.name, "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("D cancellation emits structured E_CANCELLED without rows",
          proc.returncode == 130 and payload.get("ok") is False
          and payload.get("error", {}).get("code") == "E_CANCELLED" and "rows" not in payload,
          {"rc": proc.returncode, "payload": payload})

    # Late read failure (after one row) preserving file destinations for result and export
    late_pub = f.build_publication("healthy", interlocks=[
        {"stage": "enumerator_next_locked", "after": 2, "action": "invalidate"}])
    for label, args_factory in (
        ("result", lambda p: ["result", f.doc.name, "--format", "csv", "--out", str(p)]),
        ("export", lambda p: ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(p)]),
    ):
        dest = f.case / f"late-{label}.csv"
        dest.write_bytes(SENTINEL)
        proc, report = f.run_harness(harness, late_pub["spec"], f.case / f"late-{label}.json",
                                     args_factory(dest))
        staging = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
        check(f"D late read failure on {label} file preserves sentinel, no staging, nonzero exit",
              proc.returncode == 5 and dest.read_bytes() == SENTINEL and not staging,
              {"rc": proc.returncode, "stderr": proc.stderr[:300], "staging": staging,
               "dest": dest.read_bytes()[:200]})
        check_cleanup(f"D late read failure on {label} cleans up", report)

    # Late failure to a new destination leaves no destination
    new_dest = f.case / "does-not-exist.csv"
    proc, _ = f.run_harness(harness, late_pub["spec"], f.case / "late-new.json",
                            ["result", f.doc.name, "--format", "csv", "--out", str(new_dest)])
    check("D late read failure does not create a new destination",
          proc.returncode == 5 and not new_dest.exists()
          and not [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")],
          {"rc": proc.returncode})

    # JSON stdout spooling: no partial success payload on late failure
    proc, report = f.run_harness(harness, late_pub["spec"], f.case / "late-json-stdout.json",
                                 ["result", f.doc.name, "--json"])
    try:
        late_payload = json.loads(proc.stdout)
    except Exception:
        late_payload = {"__raw__": proc.stdout[:500]}
    check("D JSON stdout late failure emits one error envelope and no rows",
          proc.returncode == 5 and late_payload.get("ok") is False
          and "rows" not in late_payload
          and late_payload.get("error", {}).get("code") == "E_OUTPUT",
          {"rc": proc.returncode, "payload": late_payload})
    check_cleanup("D JSON stdout late failure cleans up", report)

    # NDJSON stdout small result: schema record, rows before failure, terminal error record
    proc, _ = f.run_harness(harness, late_pub["spec"], f.case / "late-ndjson.json",
                            ["result", f.doc.name, "--format", "ndjson"])
    lines = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
    row_records = [rec for rec in lines if rec.get("type") == "row"]
    error_records = [rec for rec in lines if rec.get("type") == "error"]
    expected_records = expected_plain_machine_rows()
    check("D NDJSON stdout late failure reports accurate rows and terminal error",
          proc.returncode == 5 and len(lines) >= 2 and lines[0].get("type") == "schema"
          and len(row_records) >= 1 and len(error_records) == 1
          and [rec["values"] for rec in row_records] == expected_records[:len(row_records)]
          and error_records[0].get("ok") is False
          and error_records[0].get("returned") == len(row_records)
          and proc.stderr.strip() != b"",
          {"rc": proc.returncode, "records": lines[:5], "stderr": proc.stderr[:200]})

    # Late cell decode failure: verification succeeds, row conversion fails after the first row.
    bad_pub = f.build_publication("bad_cell")
    for label, args_factory in (
        ("result", lambda p: ["result", f.doc.name, "--format", "csv", "--out", str(p)]),
        ("export", lambda p: ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(p)]),
    ):
        dest = f.case / f"decode-{label}.csv"
        dest.write_bytes(SENTINEL)
        proc, report = f.run_harness(harness, bad_pub["spec"], f.case / f"decode-{label}.json",
                                     args_factory(dest))
        staging = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
        check(f"D late decode failure on {label} preserves sentinel, no staging, nonzero exit",
              proc.returncode == 5 and dest.read_bytes() == SENTINEL and not staging,
              {"rc": proc.returncode, "stdout": proc.stdout[:200], "stderr": proc.stderr[:200],
               "staging": staging, "dest": dest.read_bytes()[:200]})
        check_cleanup(f"D late decode failure on {label} cleans up", report)
    proc, report = f.run_harness(harness, bad_pub["spec"], f.case / "decode-json.json",
                                 ["result", f.doc.name, "--json"])
    decode_payload = json.loads(proc.stdout or "{}")
    check("D late decode failure emits structured E_OUTPUT without partial rows",
          proc.returncode == 5 and decode_payload.get("ok") is False
          and decode_payload.get("error", {}).get("code") == "E_OUTPUT"
          and "rows" not in decode_payload, decode_payload)
    check_cleanup("D late decode cleanup", report)

    # Large streaming stdout: already emitted CSV bytes cannot be recalled; nonzero exit.
    large = Fixture(mad, work, "D-large", large_rows=3500)
    large_pub = large.build_publication("healthy", interlocks=[
        {"stage": "enumerator_next_locked", "after": 2000, "action": "invalidate"}])
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(large_pub["spec"]),
         "--report", str(large.case / "large-csv.json"), "--",
         "result", large.doc.name, "--format", "csv"],
        cwd=str(large.case), env=harness.env(large.home), input="",
        capture_output=True, timeout=300)
    large_rows_machine = []
    for r in expected_plain_rows([(i, "North" if i % 2 else "South", f"label-{i:05d}-" + "x" * 96,
                                   i % 7, f"{i}.00", f"note-{i:05d}") for i in range(1, 3501)]):
        large_rows_machine.append([r["amount"], r["entry_id"], r["label"], r["note"], r["qty"], r["region"]])
    full_large_csv = expected_csv_bytes(PLAIN_KEYS, large_rows_machine)
    partial = proc.stdout
    complete_lines = partial.split(b"\r\n")
    emitted_rows = 0
    if complete_lines and complete_lines[-1] == b"":
        complete_lines = complete_lines[:-1]
    header_bytes = ",".join(csv_field(k) for k in PLAIN_KEYS).encode("utf-8")
    valid_partial = bool(complete_lines) and complete_lines[0] == header_bytes
    if valid_partial:
        expected_lines = full_large_csv.split(b"\r\n")
        for idx, line in enumerate(complete_lines):
            if idx >= len(expected_lines) or line != expected_lines[idx]:
                valid_partial = False
                break
        emitted_rows = len(complete_lines) - 1
    check("D large CSV stdout late failure emits accurate partial rows then a nonzero error",
          proc.returncode == 5 and 0 < emitted_rows < 3500
          and len(partial) > 0 and partial != full_large_csv
          and valid_partial and proc.stderr.strip() != b"",
          {"rc": proc.returncode, "emitted_rows": emitted_rows, "bytes": len(partial),
           "stderr": proc.stderr[:200], "valid_partial": valid_partial})
    check_cleanup("D large CSV late failure cleans up", report_data(large.case / "large-csv.json"))
    large.cleanup_cache()
    f.cleanup_cache()


def section_composed_and_serve(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "E-composed", composed=True)
    pub = f.build_publication("healthy")
    invoice_qid = str(f.query_ids_by_name["invoices"])
    joined_qid = str(f.query_ids_by_name["joined"])
    root_gen = pub["receipt"]["generation"]
    node_gen = pub["entries"][invoice_qid]["generation"]
    # Independent expectations for root joined and node invoices.
    expected_root_machine = [list(r) for r in COMPOSED_ROLES["joined"]["rows"]]
    expected_root_exact = [[r[0], normalize_decimal(r[1]), normalize_decimal(r[2]), r[3]]
                           for r in COMPOSED_ROLES["joined"]["rows"]]
    expected_root_legacy = [
        [r[0], float(Decimal(r[1])) if Decimal(r[1]) % 1 else int(Decimal(r[1])),
         float(Decimal(r[2])) if Decimal(r[2]) % 1 else int(Decimal(r[2])), r[3]]
        for r in COMPOSED_ROLES["joined"]["rows"]
    ]
    expected_root_rows = [{"id": r[0], "invoice_amount": normalize_decimal(r[1]),
                           "rate_amount": normalize_decimal(r[2]), "stock_amount": r[3]}
                          for r in COMPOSED_ROLES["joined"]["rows"]]
    expected_node_machine = []
    expected_node_legacy = []
    expected_node_exact = []
    for amount, ident in COMPOSED_ROLES["invoices"]["rows"]:
        amt = normalize_decimal(amount) if amount is not None else None
        out_id = str(ident) if isinstance(ident, int) and abs(ident) > 9007199254740991 else ident
        expected_node_machine.append([amt, out_id])
        legacy_amount = None if amount is None else (float(Decimal(amount)) if Decimal(amount) % 1 else int(Decimal(amount)))
        expected_node_legacy.append([legacy_amount, ident])
        expected_node_exact.append([amt, out_id])
    expected_node_rows = [{"amount": normalize_decimal(a) if a is not None else None, "id": i}
                          for a, i in COMPOSED_ROLES["invoices"]["rows"]]

    proc, report = f.run_harness(harness, pub["spec"], f.case / "root-sum.json",
                                 ["result", f.doc.name, "--root", "--summary", "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("E composed root summary has distinct columns/count/generation",
          proc.returncode == 0 and payload.get("rowCount") == 4
          and [c["key"] for c in payload.get("columns", [])] == ["id", "invoice_amount", "rate_amount", "stock_amount"]
          and payload.get("generation") == root_gen, payload)
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "root-rows.json",
                            ["result", f.doc.name, "--root", "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("E composed root rows match literal independent values",
          proc.returncode == 0 and payload.get("rows") == expected_root_machine
          and payload.get("generation") == root_gen,
          {"rc": proc.returncode, "rows": payload.get("rows")})
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "node-sum.json",
                            ["result", f.doc.name, "--query", invoice_qid, "--summary", "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("E composed node summary matches literal columns/generation",
          proc.returncode == 0 and payload.get("rowCount") == 4
          and [c["key"] for c in payload.get("columns", [])] == ['"amounts0"."amount"', '"amounts0"."id"']
          and payload.get("generation") == node_gen, payload)
    proc, _ = f.run_harness(harness, pub["spec"], f.case / "node-rows.json",
                            ["result", f.doc.name, "--query", invoice_qid, "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("E composed node rows match literal independent values",
          proc.returncode == 0 and payload.get("rows") == expected_node_machine
          and payload.get("generation") == node_gen, {"rows": payload.get("rows")})
    check_cleanup("E composed root/node CLI cleans up", report)

    # Unchecked sibling: projection metadata/structure for root does not verify node.
    proj_pub = f.build_publication("healthy", projection=[
        {"op": "metadata", "query": "0"},
        {"op": "raw-metadata", "query": "0"},
        {"op": "structure", "query": "0", "fresh": False},
        {"op": "entry", "query": invoice_qid},
        {"op": "metadata", "query": invoice_qid},
        {"op": "consume", "query": invoice_qid, "fresh": True},
        {"op": "entry", "query": invoice_qid},
        {"op": "close"},
    ])
    proj_report = f.case / "sibling-projection.json"
    proc = subprocess.run(
        [str(harness.binary), "--spec", str(proj_pub["spec"]), "--report", str(proj_report), "--projection"],
        cwd=str(f.case), env=harness.env(f.home), capture_output=True, text=True, timeout=180)
    pd = report_data(proj_report)
    steps = (pd.get("projection") or {}).get("steps", [])
    check("E sibling projection run succeeds", proc.returncode == 0 and len(steps) >= 7,
          {"rc": proc.returncode, "report": pd})
    if len(steps) >= 7:
        node_entry_after_root = steps[3].get("entry", {})
        node_meta = steps[4]
        node_consume = steps[5]
        node_entry_after = steps[6].get("entryAfter", {})
        check("E unchecked sibling inherits no verified trust from root",
              node_entry_after_root.get("structureState") == "unobserved"
              and node_entry_after_root.get("contentVerificationState") == "unchecked"
              and node_entry_after_root.get("rowContentVerified") is False
              and node_meta.get("declaredRowCount") == 4
              and node_meta.get("observedRowCount") is None
              and node_meta.get("declaredOnly") is True
              and node_meta.get("mayConsumeRows") is False,
              {"entry": node_entry_after_root, "meta": node_meta})
        check("E sibling verifies independently on explicit consume",
              node_consume.get("mayConsumeRows") is True
              and node_consume.get("observedRowCount") == 4
              and node_entry_after.get("contentVerificationState") == "verified",
              {"consume": node_consume, "entry": node_entry_after})
    check_cleanup("E sibling projection cleans up", pd)

    # Damaged node: healthy root still delivers, node refuses independently.
    damaged_node_pub = f.build_publication("damaged_node")
    proc_root, rep_root = f.run_harness(harness, damaged_node_pub["spec"], f.case / "damaged-node-root.json",
                                        ["result", f.doc.name, "--root", "--json"])
    root_payload = json.loads(proc_root.stdout or "{}")
    proc_node, rep_node = f.run_harness(harness, damaged_node_pub["spec"], f.case / "damaged-node-node.json",
                                        ["result", f.doc.name, "--query", invoice_qid, "--json"])
    node_payload = json.loads(proc_node.stdout or "{}")
    check("E damaged node does not poison healthy root",
          proc_root.returncode == 0 and root_payload.get("rows") == expected_root_machine, root_payload)
    check("E damaged node fails independently with E_GENERATION and no rows",
          proc_node.returncode == 4 and node_payload.get("ok") is False
          and node_payload.get("error", {}).get("code") == "E_GENERATION" and "rows" not in node_payload,
          node_payload)
    check_cleanup("E damaged-node root cleans up", rep_root)
    check_cleanup("E damaged-node node cleans up", rep_node)

    # Damaged root: healthy node remains independently deliverable.
    damaged_root_pub = f.build_publication("damaged_root")
    proc_root, _ = f.run_harness(harness, damaged_root_pub["spec"], f.case / "damaged-root-root.json",
                                 ["result", f.doc.name, "--root", "--json"])
    proc_node, rep_node = f.run_harness(harness, damaged_root_pub["spec"], f.case / "damaged-root-node.json",
                                        ["result", f.doc.name, "--query", invoice_qid, "--json"])
    node_payload = json.loads(proc_node.stdout or "{}")
    root_err = json.loads(proc_root.stdout or "{}")
    check("E damaged root refuses and healthy node remains deliverable",
          proc_root.returncode == 4 and root_err.get("error", {}).get("code") == "E_GENERATION"
          and proc_node.returncode == 0 and node_payload.get("rows") == expected_node_machine,
          {"root": root_err, "node": node_payload})
    check_cleanup("E damaged-root node cleans up", rep_node)

    # Serve session: root/node summary, rows, exact, reviewed export, error then valid request.
    dest = f.case / "serve-reviewed.csv"
    with ServeHarnessSession(f, harness, pub["spec"], f.case / "serve-report.json") as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        root_sum = serve.node_result(handle, summary=True)
        root_rows = serve.node_result(handle)
        root_exact = serve.node_result(handle, exact=True)
        node_sum = serve.node_result(handle, query=int(invoice_qid), summary=True)
        node_rows = serve.node_result(handle, query=int(invoice_qid))
        node_exact = serve.node_result(handle, query=int(invoice_qid), exact=True)
        reviewed = serve.export(handle, fmt="json", query=int(invoice_qid), generation=node_gen)
        dest.write_bytes(SENTINEL)
        wrong = serve.export(handle, fmt="csv", query=int(invoice_qid),
                             generation=root_gen, path=dest)
        good_after = serve.node_result(handle, query=int(invoice_qid), summary=True)
        closed = serve.request("close", {"handle": handle})
        shutdown = serve.request("shutdown", {})
    rsum = root_sum.get("result") or {}
    rrows = root_rows.get("result") or {}
    rexact = root_exact.get("result") or {}
    nsum = node_sum.get("result") or {}
    nrows = node_rows.get("result") or {}
    nexact = node_exact.get("result") or {}
    check("E serve open and root summary/rows/exact are honest and exact",
          opened.get("ok") is True and root_sum.get("ok") is True
          and rsum.get("rowCount") == 4 and rsum.get("rows") == []
          and rsum.get("generation") == root_gen and rsum.get("publishedAt") == pub["published_at"]
          and rsum.get("verification") == {"structure": "verified", "rows": "not-read", "content": "verified"}
          and root_rows.get("ok") is True and rrows.get("rows") == expected_root_legacy
          and rrows.get("verification") == {"structure": "verified", "rows": "read", "content": "verified"}
          and root_exact.get("ok") is True and rexact.get("valueEncoding") == "exact"
          and rexact.get("rows") == expected_root_exact
          and all("encoding" in c for c in rexact.get("columns", [])),
          {"open": opened, "sum": root_sum, "rows": root_rows, "exact": root_exact})
    check("E serve node summary/rows/exact match literal values",
          node_sum.get("ok") is True and nsum.get("rowCount") == 4 and nsum.get("rows") == []
          and nsum.get("generation") == node_gen
          and node_rows.get("ok") is True and nrows.get("rows") == expected_node_legacy
          and node_exact.get("ok") is True and nexact.get("rows") == expected_node_exact
          and nexact.get("valueEncoding") == "exact",
          {"sum": node_sum, "rows": node_rows, "exact": node_exact})
    reviewed_result = reviewed.get("result") or {}
    reviewed_data = json.loads(reviewed_result.get("data") or "{}") if reviewed.get("ok") else {}
    check("E serve reviewed data export returns verified bytes with generation/publishedAt",
          reviewed.get("ok") is True and reviewed_result.get("format") == "json"
          and reviewed_result.get("generation") == node_gen
          and reviewed_result.get("publishedAt") == pub["published_at"]
          and reviewed_data.get("format") == "mad.report/1"
          and reviewed_data.get("query", {}).get("rowCount") == 4,
          {"reviewed": reviewed})
    check("E serve wrong reviewed generation yields one structured error and preserves destination",
          wrong.get("ok") is False and wrong.get("error", {}).get("code") == 4
          and "result" not in wrong and dest.read_bytes() == SENTINEL, wrong)
    check("E serve valid request after failed request in same session",
          good_after.get("ok") is True and (good_after.get("result") or {}).get("generation") == node_gen,
          good_after)
    check("E serve close/shutdown succeed", closed.get("ok") is True and shutdown.get("ok") is True,
          {"close": closed, "shutdown": shutdown})
    check_cleanup("E serve session handle cleans up", report_data(f.case / "serve-report.json"))

    # Previously successful request cannot authorize a damaged selection; sibling stays valid.
    probe_pub = f.build_publication("healthy", options_overrides={"verificationDepth": "content-verified"})
    probe_report = f.case / "serve-damage-report.json"
    with ServeHarnessSession(f, harness, probe_pub["spec"], probe_report) as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        first = serve.node_result(handle)
        early = report_data(probe_report)
        snapshot_dir = handle_record(early).get("snapshotDirectoryURL")
        adapter = handle_record(early).get("adapterUsed")
        damaged_snapshot = False
        snapshot_protected = False
        probe_gen = probe_pub["receipt"]["generation"]
        if snapshot_dir:
            snap_file = Path(snapshot_dir) / f"{probe_gen}.maddb"
            if snap_file.exists():
                raw = bytearray(snap_file.read_bytes())
                raw[min(256, len(raw) - 1)] ^= 0xFF
                try:
                    snap_file.write_bytes(bytes(raw))
                    damaged_snapshot = True
                except OSError:
                    snapshot_protected = True
        if not damaged_snapshot and not snapshot_protected:
            row_file = f.cache / probe_pub["receipt"]["rowFile"]
            raw = bytearray(row_file.read_bytes())
            raw[min(256, len(raw) - 1)] ^= 0xFF
            row_file.write_bytes(bytes(raw))
        second = serve.node_result(handle)
        node_after = serve.node_result(handle, query=int(invoice_qid))
        serve.request("close", {"handle": handle})
    second_safe = (second.get("ok") is False
                   and second.get("error", {}).get("code") == 4 and "result" not in second)
    second_unchanged_a = (second.get("ok") is True
                          and (second.get("result") or {}).get("generation") == probe_gen
                          and (second.get("result") or {}).get("rows") == expected_root_legacy)
    check("E previously successful serve request cannot authorize damaged root selection",
          first.get("ok") is True and (first.get("result") or {}).get("rows") == expected_root_legacy
          and (second_safe if (damaged_snapshot or not snapshot_dir) else second_unchanged_a),
          {"adapter": adapter, "damaged_snapshot": damaged_snapshot,
           "snapshot_protected": snapshot_protected, "first_ok": first.get("ok"), "second": second})
    check("E damaged root leaves independently valid sibling usable in same session",
          node_after.get("ok") is True
          and (node_after.get("result") or {}).get("rows") == expected_node_legacy,
          node_after)
    check_cleanup("E damaged-survey handle cleans up", report_data(probe_report))

    # Replacement B after pinning never returns B as A (A or explicit refusal).
    replace_pub = f.build_publication("healthy")
    with ServeHarnessSession(f, harness, replace_pub["spec"], f.case / "serve-replace-report.json") as serve:
        opened = serve.open(f.doc)
        handle = (opened.get("result") or {}).get("handle")
        first = serve.node_result(handle)
        # Build B bytes for the original row pathname by in-place replacement.
        replacement_dir = f.case / "replacement-b"
        replacement_dir.mkdir(exist_ok=True)
        b_spec = f.build_publication("healthy", destination=replacement_dir)
        # Note: build_publication rewrote the cache? It only staged files; cache untouched.
        row_file = f.cache / replace_pub["receipt"]["rowFile"]
        # B bytes at same pathname with different content (same class of file): use B's row db
        b_receipt = b_spec["receipt"]
        b_row = b_spec["staging"] / b_receipt["rowFile"]
        b_map_path = b_spec["staging"] / b_receipt["columnMapFile"]
        with open(b_map_path, "rb") as map_handle:
            b_map = plistlib.load(map_handle)
        b_physical = f._physical_for_identifier(b_map_path, "invoice_amount")
        b_con = sqlite3.connect(str(b_row))
        b_table = b_con.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' LIMIT 1"
        ).fetchone()[0]
        b_con.execute(f'UPDATE "{b_table}" SET "{b_physical}" = ? WHERE rowid = 1', ("999.00",))
        b_con.commit()
        b_con.close()
        b_bytes = b_row.read_bytes()
        try:
            row_file.write_bytes(b_bytes)
        except Exception:
            pass
        second = serve.node_result(handle)
        serve.request("close", {"handle": handle})
    second_result = second.get("result") or {}
    second_rows = second_result.get("rows") or []
    no_b_values = "999.00" not in str(second_rows) and "999" not in str(second_rows)
    check("E replacement B is never returned as verified A",
          first.get("ok") is True and (first.get("result") or {}).get("rows") == expected_root_legacy
          and (second.get("ok") is False
               or (second_result.get("generation") == replace_pub["receipt"]["generation"]
                   and second_rows == expected_root_legacy and no_b_values)),
          {"first_ok": first.get("ok"), "second": second})
    check_cleanup("E replacement session cleans up", report_data(f.case / "serve-replace-report.json"))
    f.cleanup_cache()


def section_compatibility(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "F-plain")
    pub = f.build_publication("healthy")
    doc_before = f.doc.read_bytes()
    # Provision through the test-only harness, then use the unmodified public mad.
    proc, prov_report = f.provision_only(harness, pub["spec"], f.case / "provision.json")
    provisioned_files = set((prov_report.get("provisioning") or {}).get("files") or [])
    expected_files = {"generation.json", pub["receipt"]["rowFile"], pub["receipt"]["columnMapFile"]}
    check("F test-only harness provisioning succeeds",
          proc.returncode == 0 and provisioned_files == expected_files,
          {"rc": proc.returncode, "report": prov_report, "stderr": proc.stderr[:300]})
    # Public mad refuses v3 on result/summary/export/inspect/serve.
    res = f.run(["result", f.doc.name, "--json"])
    res_payload = run_json(res)
    summ = f.run(["result", f.doc.name, "--summary", "--json"])
    summ_payload = run_json(summ)
    insp = f.run(["inspect", f.doc.name, "--json"])
    insp_payload = run_json(insp)
    cache = insp_payload.get("cache") or {}
    dest = f.case / "public-sentinel.csv"
    dest.write_bytes(SENTINEL)
    exp = f.run(["export", f.doc.name, "--cached", "--format", "csv", "--out", str(dest)])
    check("F ordinary public mad still refuses v3 result/summary with E_GENERATION/4",
          res.returncode == 4 and res_payload.get("ok") is False
          and res_payload.get("error", {}).get("code") == "E_GENERATION"
          and summ.returncode == 4 and summ_payload.get("error", {}).get("code") == "E_GENERATION",
          {"result": res_payload, "summary": summ_payload})
    check("F ordinary public mad still reports v3 cache unavailable/invalid",
          insp.returncode == 0 and cache.get("available") is False
          and cache.get("verification") == {"structure": "invalid", "rows": "not-read", "content": "not-checked"}
          and bool(cache.get("detail")), cache)
    check("F ordinary public mad export refuses preserving sentinel",
          exp.returncode == 4 and dest.read_bytes() == SENTINEL
          and not [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")],
          {"rc": exp.returncode, "stderr": exp.stderr[:200]})
    # Real unmodified public mad serve session: open succeeds, node-result refuses
    with subprocess.Popen([str(mad.binary), "serve"], cwd=str(f.case), env=mad.env(f.home),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, bufsize=1) as serve_proc:
        serve_proc.stdin.write(json.dumps({"id": 1, "method": "open", "params": {"path": str(f.doc)}}) + "\n")
        serve_proc.stdin.flush()
        open_line = serve_proc.stdout.readline()
        open_obj = json.loads(open_line) if open_line.strip() else {}
        handle_id = (open_obj.get("result") or {}).get("handle")
        serve_proc.stdin.write(json.dumps({"id": 2, "method": "node-result",
                                           "params": {"handle": handle_id, "summary": True}}) + "\n")
        serve_proc.stdin.flush()
        error_line = serve_proc.stdout.readline()
        error_obj = json.loads(error_line) if error_line.strip() else {}
        serve_proc.stdin.write(json.dumps({"id": 3, "method": "shutdown", "params": {}}) + "\n")
        serve_proc.stdin.flush()
        shutdown_line = serve_proc.stdout.readline()
        shutdown_obj = json.loads(shutdown_line) if shutdown_line.strip() else {}
        serve_proc.wait(timeout=30)
    check("F ordinary public mad serve refuses v3 node-result with structured error",
          open_obj.get("ok") is True and error_obj.get("ok") is False
          and error_obj.get("error", {}).get("code") == 4
          and "result" not in error_obj and shutdown_obj.get("ok") is True,
          {"open": open_obj, "error": error_obj, "shutdown": shutdown_obj})
    check("F public refusal leaves the saved document unchanged", f.doc.read_bytes() == doc_before)

    # Ordinary v1/v2 compatibility remains intact (genuine refreshed fixture).
    ordinary = Fixture(mad, work, "F-ordinary")
    o_sum = ordinary.json(["result", ordinary.doc.name, "--summary"])
    o_rows = ordinary.json(["result", ordinary.doc.name])
    o_inspect = ordinary.json(["inspect", ordinary.doc.name])
    o_cache = (o_inspect[1].get("cache") or {})
    expected_machine = expected_plain_machine_rows()
    check("F ordinary v1/v2 result and summary remain unchanged",
          o_rows[1].get("rows") == expected_machine
          and o_sum[1].get("verification") == {"structure": "verified", "rows": "not-read", "content": "not-checked"}
          and o_cache.get("available") is True
          and o_cache.get("verification") == {"structure": "verified", "rows": "not-read", "content": "not-checked"},
          {"rows": o_rows[1].get("rows"), "summary": o_sum[1], "inspect": o_cache})
    ordinary.cleanup_cache()
    f.cleanup_cache()


def section_parameterized(mad: Mad, harness: Harness, work: Path):
    f = Fixture(mad, work, "G-param", parameterized=True)
    pub = f.build_publication("healthy")
    expected_machine = expected_plain_machine_rows()
    param_keys = ["amount", "entry_id", "label", "note", "qty", "region"]
    expected_csv = expected_csv_bytes(param_keys, expected_machine)
    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-ok.json",
                                 ["result", f.doc.name, "--json", "--param", "minimum=1"])
    payload = json.loads(proc.stdout or "{}")
    check("G matching CLI parameter binding reads the verified rows",
          proc.returncode == 0 and payload.get("rows") == expected_machine
          and payload.get("rowCount") == 6
          and [c["key"] for c in payload.get("columns", [])] == param_keys,
          {"rc": proc.returncode, "payload": payload})
    check_cleanup("G parameterized success cleans up", report)

    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-wrong.json",
                                 ["result", f.doc.name, "--json", "--param", "minimum=2"])
    payload = json.loads(proc.stdout or "{}")
    check("G mismatched CLI parameter binding refuses before output",
          proc.returncode == 4 and payload.get("ok") is False
          and payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in payload, payload)
    check_cleanup("G mismatched parameter refusal cleans up", report)

    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-missing.json",
                                 ["result", f.doc.name, "--json"])
    payload = json.loads(proc.stdout or "{}")
    check("G missing required CLI parameter refuses before output",
          proc.returncode != 0 and payload.get("ok") is False and "rows" not in payload,
          payload)
    check_cleanup("G missing parameter refusal cleans up", report)

    dest = f.case / "param.csv"
    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-export.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv",
                                  "--param", "minimum=1", "--out", str(dest)])
    check("G matching CLI parameter binding exports exact CSV",
          proc.returncode == 0 and dest.exists() and dest.read_bytes() == expected_csv,
          {"rc": proc.returncode, "stderr": proc.stderr[:200]})
    check_cleanup("G parameterized export cleans up", report)

    bad_dest = f.case / "param-bad.csv"
    bad_dest.write_bytes(SENTINEL)
    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-export-bad.json",
                                 ["export", f.doc.name, "--cached", "--format", "csv",
                                  "--param", "minimum=2", "--out", str(bad_dest)])
    check("G mismatched CLI parameter export preserves sentinel",
          proc.returncode == 4 and bad_dest.read_bytes() == SENTINEL,
          {"rc": proc.returncode, "stdout": proc.stdout[:200], "stderr": proc.stderr[:200]})
    check_cleanup("G mismatched parameter export cleans up", report)

    proc, report = f.run_harness(harness, pub["spec"], f.case / "param-inspect.json",
                                 ["inspect", f.doc.name, "--json"])
    inspected = json.loads(proc.stdout or "{}")
    cache = inspected.get("cache") or {}
    check("G inspect keeps the parameterized-cache unavailable contract",
          proc.returncode == 0 and cache.get("available") is False
          and "parameterized" in str(cache.get("detail", "")), cache)
    check_cleanup("G parameterized inspect cleans up", report)

    # Serve binds the session's declared parameter values to the verified delivery.
    with ServeHarnessSession(f, harness, pub["spec"], f.case / "param-serve.json") as serve:
        bad_open = serve.request("open", {"path": str(f.doc), "params": {"minimum": 2}})
        bad_handle = (bad_open.get("result") or {}).get("handle")
        bad_result = serve.node_result(bad_handle, exact=True)
        good_open = serve.request("open", {"path": str(f.doc), "params": {"minimum": 1}})
        good_handle = (good_open.get("result") or {}).get("handle")
        good_result = serve.node_result(good_handle, exact=True)
        if bad_handle is not None:
            serve.request("close", {"handle": bad_handle})
        if good_handle is not None:
            serve.request("close", {"handle": good_handle})
        serve.request("shutdown", {})
    good_payload = good_result.get("result") or {}
    check("G serve open with matching parameter binding delivers exact rows",
          good_open.get("ok") is True and good_result.get("ok") is True
          and good_payload.get("rows") == expected_machine
          and good_payload.get("verification") == {
              "structure": "verified", "rows": "read", "content": "verified"},
          {"open": good_open, "result": good_result})
    check("G serve open with incompatible parameter binding refuses results",
          bad_result.get("ok") is False and bad_result.get("error", {}).get("code") == 4
          and "result" not in bad_result,
          {"open": bad_open, "result": bad_result})
    check_cleanup("G parameterized serve cleans up", report_data(f.case / "param-serve.json"))

    # Evidence declaring a different parameter fingerprint refuses metadata open.
    wrong_fp = dict(pub["receipt"]["parameter"]["valueFingerprint"])
    wrong_fp["digest"] = "6" * 64
    fp_pub = f.build_publication("healthy",
                                 evidence_overrides={"parameterValueFingerprint": wrong_fp})
    proc, report = f.run_harness(harness, fp_pub["spec"], f.case / "param-fp-bad.json",
                                 ["result", f.doc.name, "--json", "--param", "minimum=1"])
    payload = json.loads(proc.stdout or "{}")
    check("G mismatched parameter value-fingerprint evidence refuses before output",
          proc.returncode == 4 and payload.get("error", {}).get("code") == "E_GENERATION"
          and "rows" not in payload, payload)
    check_cleanup("G fingerprint refusal cleans up", report)
    check("G parameterized saved document unchanged",
          hashlib.sha256(f.doc.read_bytes()).hexdigest() == pub["doc_sha"])
    f.cleanup_cache()


def section_serve_request_binding(mad: Mad, harness: Harness, work: Path):
    """H: every verified serve read/export validates the request against the trusted binding."""
    f = Fixture(mad, work, "H-serve-binding", parameterized=True)
    pub = f.build_publication("healthy")
    expected_machine = expected_plain_machine_rows()
    param_keys = ["amount", "entry_id", "label", "note", "qty", "region"]
    expected_csv = expected_csv_bytes(param_keys, expected_machine)
    sentinel = f.case / "sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    report_path = f.case / "serve-request-bind-report.json"
    with ServeHarnessSession(f, harness, pub["spec"], report_path) as serve:
        opened = serve.request("open", {"path": str(f.doc), "params": {"minimum": 1}})
        handle = (opened.get("result") or {}).get("handle")
        initial = serve.request("node-result", {"handle": handle, "exact": True})
        initial_payload = initial.get("result") or {}
        generation = initial_payload.get("generation")
        r41 = serve.request("node-result", {"handle": handle, "params": {"minimum": 2}, "exact": True}, req_id=41)
        r42 = serve.request("node-result", {"handle": handle, "parameterValues": {"minimum": 2}, "summary": True}, req_id=42)
        r43 = serve.request("export", {"handle": handle, "format": "csv", "generation": generation,
                                       "parameters": {"minimum": 2}, "path": "sentinel.csv"}, req_id=43)
        r44 = serve.request("export", {"handle": handle, "format": "csv",
                                       "parameters": {"minimum": 2}}, req_id=44)
        r45 = serve.request("node-result", {"handle": handle, "params": {"minimum": 1},
                                            "parameters": {"minimum": 1}, "exact": True}, req_id=45)
        r46 = serve.request("node-result", {"handle": handle, "params": ["minimum", 1], "exact": True}, req_id=46)
        r47 = serve.request("export", {"handle": handle, "format": "csv", "generation": generation,
                                       "params": {"minimum": 2}, "path": "sentinel.csv"}, req_id=47)
        matching_params = serve.request("node-result", {"handle": handle, "params": {"minimum": 1}, "exact": True})
        omitted_rows = serve.request("node-result", {"handle": handle, "exact": True})
        inline_ok = serve.request("export", {"handle": handle, "format": "csv"})
        export_matching = serve.request("export", {"handle": handle, "format": "csv", "generation": generation,
                                                   "parameters": {"minimum": 1}})
        closed = serve.request("close", {"handle": handle})
        shutdown = serve.request("shutdown", {})

    def refused(resp, req_id):
        return (resp.get("id") == req_id and resp.get("ok") is False
                and (resp.get("error") or {}).get("code") == 4
                and "result" not in resp and bool((resp.get("error") or {}).get("message")))

    inline_result = inline_ok.get("result") or {}
    export_result = export_matching.get("result") or {}
    debris = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
    check("H serve open and initial verified exact read return all six literal rows",
          opened.get("ok") is True and initial.get("ok") is True
          and initial_payload.get("rows") == expected_machine
          and initial_payload.get("rowCount") == 6 and len(generation or "") > 0,
          {"open": opened, "initial": initial})
    check("H changed request params alias refuses before row output (id41)",
          refused(r41, 41), r41)
    check("H changed request parameterValues alias refuses summary (id42)",
          refused(r42, 42), r42)
    check("H changed request parameters alias refuses reviewed export preserving sentinel (id43)",
          refused(r43, 43) and sentinel.read_bytes() == SENTINEL, {"response": r43, "sentinel": sentinel.read_bytes()[:80]})
    check("H changed request parameters refuses inline export without generation (id44)",
          refused(r44, 44), r44)
    check("H duplicate parameter alias control is rejected (id45)", refused(r45, 45), r45)
    check("H malformed parameter alias control is rejected (id46)", refused(r46, 46), r46)
    check("H changed request params alias refuses reviewed export preserving sentinel (id47)",
          refused(r47, 47) and sentinel.read_bytes() == SENTINEL, {"response": r47, "sentinel": sentinel.read_bytes()[:80]})
    check("H no export staging debris after parameter refusals", not debris, debris)
    check("H matching parameters still deliver exact rows on the same handle",
          matching_params.get("ok") is True
          and (matching_params.get("result") or {}).get("rows") == expected_machine
          and (matching_params.get("result") or {}).get("generation") == generation,
          matching_params)
    check("H omitted parameters still use the trusted session binding",
          omitted_rows.get("ok") is True
          and (omitted_rows.get("result") or {}).get("rows") == expected_machine
          and (omitted_rows.get("result") or {}).get("generation") == generation,
          omitted_rows)
    check("H matching inline export without explicit parameters returns exact verified bytes",
          inline_ok.get("ok") is True and inline_result.get("generation") == generation
          and (inline_result.get("data") or "").encode("utf-8") == expected_csv,
          {"result": inline_ok, "bytes": len((inline_result.get("data") or "").encode("utf-8"))})
    check("H matching explicit reviewed export returns exact verified bytes",
          export_matching.get("ok") is True and export_result.get("generation") == generation
          and (export_result.get("data") or "").encode("utf-8") == expected_csv,
          {"result": export_matching})
    check("H close and shutdown succeed", closed.get("ok") is True and shutdown.get("ok") is True,
          {"close": closed, "shutdown": shutdown})
    check_cleanup("H serve request binding cleans up", report_data(report_path))
    f.cleanup_cache()


def section_session_transitions(mad: Mad, harness: Harness, work: Path):
    """I: refresh/write/source transitions retire the old verified delivery explicitly."""
    expected = expected_plain_machine_rows()
    f = Fixture(mad, work, "I-session-transition")
    pub = f.build_publication("healthy")
    gen_a = pub["receipt"]["generation"]
    sentinel = f.case / "sentinel.csv"
    sentinel.write_bytes(SENTINEL)
    other_source = f.case / "other.sqlite3"
    shutil.copyfile(f.source, other_source)
    report_path = f.case / "transition-report.json"
    with ServeHarnessSession(f, harness, pub["spec"], report_path) as serve:
        open1 = serve.request("open", {"path": str(f.doc)})
        h1 = (open1.get("result") or {}).get("handle")
        open2 = serve.request("open", {"path": str(f.doc)})
        h2 = (open2.get("result") or {}).get("handle")
        before1 = serve.request("node-result", {"handle": h1, "exact": True})
        before2 = serve.request("node-result", {"handle": h2, "exact": True})
        apply_conn = serve.request("apply-connection", {"handle": h1, "driver": "sqlite3",
                                                        "file": str(other_source)})
        after_apply = serve.request("node-result", {"handle": h1, "exact": True})
        refreshed = serve.request("refresh", {"handle": h1, "rows": 1})
        summary_after = serve.request("node-result", {"handle": h1, "summary": True})
        rows_after = serve.request("node-result", {"handle": h1, "exact": True})
        export_after = serve.request("export", {"handle": h1, "format": "csv", "generation": gen_a,
                                                "path": "sentinel.csv"})
        plain_after = serve.request("export", {"handle": h1, "format": "csv"})
        other_after = serve.request("node-result", {"handle": h2, "exact": True})
        close1 = serve.request("close", {"handle": h1})
        close2 = serve.request("close", {"handle": h2})
        shutdown = serve.request("shutdown", {})
    refreshed_result = refreshed.get("result") or {}
    debris = [p.name for p in f.case.iterdir() if p.name.startswith(".mad-export-")]
    check("I verified handle baseline exact rows match literal values",
          open1.get("ok") is True and before1.get("ok") is True
          and (before1.get("result") or {}).get("rows") == expected
          and (before1.get("result") or {}).get("generation") == gen_a,
          {"open": open1, "before": before1})
    check("I apply-connection source override refuses before side effects and handle stays valid",
          apply_conn.get("ok") is False and (apply_conn.get("error") or {}).get("code") == 4
          and "result" not in apply_conn and after_apply.get("ok") is True
          and (after_apply.get("result") or {}).get("rows") == expected,
          {"apply": apply_conn, "after": after_apply})
    check("I same-handle refresh rows=1 produces visibly different B",
          refreshed.get("ok") is True and refreshed_result.get("rowCount") == 1
          and refreshed_result.get("published") is False
          and refreshed_result.get("generation") not in (None, gen_a),
          refreshed)
    check("I summary after refresh refuses retired verified delivery",
          summary_after.get("ok") is False and (summary_after.get("error") or {}).get("code") == 4
          and "result" not in summary_after, summary_after)
    check("I rows after refresh refuse retired verified delivery",
          rows_after.get("ok") is False and (rows_after.get("error") or {}).get("code") == 4
          and "result" not in rows_after, rows_after)
    check("I reviewed export after refresh refuses and preserves sentinel",
          export_after.get("ok") is False and (export_after.get("error") or {}).get("code") == 4
          and "result" not in export_after and sentinel.read_bytes() == SENTINEL,
          {"export": export_after, "sentinel": sentinel.read_bytes()[:80]})
    check("I plain export after refresh refuses and creates no output",
          plain_after.get("ok") is False and (plain_after.get("error") or {}).get("code") == 4
          and "result" not in plain_after, plain_after)
    check("I refresh transition leaves no staging debris", not debris, debris)
    check("I other verified handle remains valid and unchanged after sibling refresh",
          before2.get("ok") is True and other_after.get("ok") is True
          and (other_after.get("result") or {}).get("rows") == expected
          and (other_after.get("result") or {}).get("generation") == gen_a,
          {"before": before2, "after": other_after})
    check("I close and shutdown succeed after retirement",
          close1.get("ok") is True and close2.get("ok") is True and shutdown.get("ok") is True,
          {"close1": close1, "close2": close2, "shutdown": shutdown})
    check_cleanup("I refresh transition session cleans up", report_data(report_path))
    f.cleanup_cache()

    # Save As actually rebinds the session to another path with the same schema.
    f2 = Fixture(mad, work, "I-write-rebind")
    pub2 = f2.build_publication("healthy")
    gen2 = pub2["receipt"]["generation"]
    new_doc = f2.case / "Rebound.mad"
    sentinel2 = f2.case / "sentinel2.csv"
    sentinel2.write_bytes(SENTINEL)
    report2 = f2.case / "write-rebind-report.json"
    with ServeHarnessSession(f2, harness, pub2["spec"], report2) as serve:
        opened = serve.request("open", {"path": str(f2.doc)})
        h = (opened.get("result") or {}).get("handle")
        before = serve.request("node-result", {"handle": h, "exact": True})
        wrote = serve.request("write", {"handle": h, "out": str(new_doc)})
        summary_after = serve.request("node-result", {"handle": h, "summary": True})
        rows_after = serve.request("node-result", {"handle": h, "exact": True})
        export_after = serve.request("export", {"handle": h, "format": "csv", "generation": gen2,
                                                "path": "sentinel2.csv"})
        closed = serve.request("close", {"handle": h})
        shutdown = serve.request("shutdown", {})
    wrote_result = wrote.get("result") or {}
    debris2 = [p.name for p in f2.case.iterdir() if p.name.startswith(".mad-export-")]
    check("I write Save As actually rebinds to the new path with same schema",
          opened.get("ok") is True and before.get("ok") is True
          and (before.get("result") or {}).get("rows") == expected
          and wrote.get("ok") is True and new_doc.is_file()
          and Path(wrote_result.get("path") or "").resolve() == new_doc.resolve(),
          {"write": wrote, "new_doc_exists": new_doc.is_file()})
    check("I summary after Save As rebind refuses retired verified delivery",
          summary_after.get("ok") is False and (summary_after.get("error") or {}).get("code") == 4
          and "result" not in summary_after, summary_after)
    check("I rows after Save As rebind refuse retired verified delivery",
          rows_after.get("ok") is False and (rows_after.get("error") or {}).get("code") == 4
          and "result" not in rows_after, rows_after)
    check("I export after Save As rebind refuses and preserves sentinel",
          export_after.get("ok") is False and (export_after.get("error") or {}).get("code") == 4
          and "result" not in export_after and sentinel2.read_bytes() == SENTINEL
          and not debris2,
          {"export": export_after, "sentinel": sentinel2.read_bytes()[:80], "debris": debris2})
    check("I Save As leaves saved source document unchanged",
          hashlib.sha256(f2.doc.read_bytes()).hexdigest() == pub2["doc_sha"],
          {"doc_sha": pub2["doc_sha"]})
    check("I close and shutdown succeed after Save As",
          closed.get("ok") is True and shutdown.get("ok") is True,
          {"close": closed, "shutdown": shutdown})
    check_cleanup("I write rebind session cleans up", report_data(report2))
    f2.cleanup_cache()


def section_cli_export_live_cache(mad: Mad, harness: Harness, work: Path):
    """J: verified offline export only serves explicit cached/reviewed requests; ordinary live stays live."""
    f = Fixture(mad, work, "J-export-live")
    pub = f.build_publication("healthy")
    expected_a = expected_csv_bytes(PLAIN_KEYS, expected_plain_machine_rows())
    b_rows = [(entry_id, region, "live-B" if entry_id == 1 else label, qty, amount, note)
              for (entry_id, region, label, qty, amount, note) in ROWS]
    expected_b = expected_csv_bytes(PLAIN_KEYS, expected_plain_machine_rows(b_rows))
    con = sqlite3.connect(f.source)
    con.execute("UPDATE ledger SET label = ? WHERE entry_id = 1", ("live-B",))
    con.commit()
    con.close()
    sentinel = f.case / "default-live.csv"
    sentinel.write_bytes(SENTINEL)
    missing = f.case / "not-created.csv"
    p_default, r_default = f.run_harness(harness, pub["spec"], f.case / "exp-default.json",
                                         ["export", f.doc.name, "--format", "csv", "--out", str(sentinel)])
    p_missing, r_missing = f.run_harness(harness, pub["spec"], f.case / "exp-missing.json",
                                         ["export", f.doc.name, "--format", "csv", "--out", str(missing)])
    p_stdout, r_stdout = f.run_harness(harness, pub["spec"], f.case / "exp-stdout.json",
                                       ["export", f.doc.name, "--format", "csv"])
    cached_out = f.case / "cached.csv"
    p_cached, r_cached = f.run_harness(harness, pub["spec"], f.case / "exp-cached.json",
                                       ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(cached_out)])
    gen_out = f.case / "generation.csv"
    p_gen, r_gen = f.run_harness(harness, pub["spec"], f.case / "exp-generation.json",
                                 ["export", f.doc.name, "--generation", pub["receipt"]["generation"],
                                  "--format", "csv", "--out", str(gen_out)])
    f.source.unlink()
    no_source_sentinel = f.case / "no-source.csv"
    no_source_sentinel.write_bytes(SENTINEL)
    p_nosrc, r_nosrc = f.run_harness(harness, pub["spec"], f.case / "exp-no-source.json",
                                     ["export", f.doc.name, "--format", "csv", "--out", str(no_source_sentinel)])
    check("J default verified export refuses unsupported live request before output",
          p_default.returncode == 6 and sentinel.read_bytes() == SENTINEL
          and p_default.stdout == "" and bool(p_default.stderr.strip()),
          {"rc": p_default.returncode, "stdout": p_default.stdout[:200], "stderr": p_default.stderr[:300],
           "sentinel": sentinel.read_bytes()[:80]})
    check("J default verified export leaves no new destination",
          p_missing.returncode == 6 and not missing.exists(),
          {"rc": p_missing.returncode, "exists": missing.exists()})
    check("J default verified stdout export emits no data bytes",
          p_stdout.returncode == 6 and p_stdout.stdout == "",
          {"rc": p_stdout.returncode, "stdout": p_stdout.stdout[:200]})
    check("J default verified export refuses before source access",
          p_nosrc.returncode == 6 and no_source_sentinel.read_bytes() == SENTINEL,
          {"rc": p_nosrc.returncode, "stderr": p_nosrc.stderr[:200]})
    check("J explicit cached export still delivers verified A bytes despite source B",
          p_cached.returncode == 0 and cached_out.exists()
          and cached_out.read_bytes() == expected_a
          and b"live-B" not in cached_out.read_bytes(),
          {"rc": p_cached.returncode, "bytes": cached_out.stat().st_size if cached_out.exists() else None})
    check("J explicit matching generation export still delivers verified A bytes",
          p_gen.returncode == 0 and gen_out.exists() and gen_out.read_bytes() == expected_a
          and b"live-B" not in gen_out.read_bytes(),
          {"rc": p_gen.returncode, "bytes": gen_out.stat().st_size if gen_out.exists() else None})
    for label, rep in (("default", r_default), ("missing", r_missing), ("stdout", r_stdout),
                       ("cached", r_cached), ("generation", r_gen), ("no-source", r_nosrc)):
        check_cleanup(f"J verified export {label} cleans up", rep)
    check("J verified export leaves saved document unchanged",
          hashlib.sha256(f.doc.read_bytes()).hexdigest() == pub["doc_sha"], {})
    f.cleanup_cache()

    # Ordinary live export keeps refreshing by default; --cached keeps the published result.
    ordinary = Fixture(mad, work, "J-ordinary-live")
    ordinary.refresh()
    con = sqlite3.connect(ordinary.source)
    con.execute("UPDATE ledger SET label = ? WHERE entry_id = 1", ("live-B",))
    con.commit()
    con.close()
    cached_out2 = ordinary.case / "ordinary-cached.csv"
    cp = ordinary.run(["export", ordinary.doc.name, "--cached", "--format", "csv", "--out", str(cached_out2)])
    live_out = ordinary.case / "ordinary-live.csv"
    lp = ordinary.run(["export", ordinary.doc.name, "--format", "csv", "--out", str(live_out)])
    check("J ordinary cached export keeps published A before live refresh",
          cp.returncode == 0 and cached_out2.exists() and cached_out2.read_bytes() == expected_a,
          {"rc": cp.returncode, "stderr": cp.stderr[:200]})
    check("J ordinary live export refreshes B by default",
          lp.returncode == 0 and live_out.exists() and live_out.read_bytes() == expected_b
          and b"live-B" in live_out.read_bytes(),
          {"rc": lp.returncode, "stderr": lp.stderr[:200]})
    ordinary.cleanup_cache()


def section_json_stdout_final_validation(mad: Mad, harness: Harness, work: Path):
    """K: final verified validation runs before any success byte is copied to stdout."""
    f = Fixture(mad, work, "K-json-stdout")
    pub_bad = f.build_publication("healthy", interlocks=[
        {"stage": "json_stdout_before_final_revalidation", "after": 1, "action": "invalidate"}])
    expected_machine = expected_plain_machine_rows()
    report_path = f.case / "json-final-fail.json"
    proc, report = f.run_harness(harness, pub_bad["spec"], report_path,
                                 ["result", f.doc.name, "--json"])
    try:
        payload = json.loads(proc.stdout or "")
    except Exception:
        payload = None
    spool_residue = [p.name for p in (f.home / "tmp").glob("mad-cli-stdout-*")]
    check("K final validation failure after serialization emits exactly one error envelope",
          proc.returncode == 4 and isinstance(payload, dict) and payload.get("ok") is False
          and "result" not in payload
          and (payload.get("error") or {}).get("code") == "E_GENERATION"
          and "1250.00" not in proc.stdout and "rows" not in proc.stdout,
          {"rc": proc.returncode, "stdout": proc.stdout[:800], "stderr": proc.stderr[:300]})
    check("K final validation failure leaves no stdout spool residue", not spool_residue, spool_residue)
    check_cleanup("K final validation failure cleans up ownership", report)
    pub_good = f.build_publication("healthy")
    good_report = f.case / "json-final-ok.json"
    proc_good, report_good = f.run_harness(harness, pub_good["spec"], good_report,
                                           ["result", f.doc.name, "--json"])
    try:
        good_payload = json.loads(proc_good.stdout or "")
    except Exception:
        good_payload = {}
    check("K final validation success path emits complete JSON rows",
          proc_good.returncode == 0 and good_payload.get("rows") == expected_machine
          and good_payload.get("rowCount") == 6
          and good_payload.get("generation") == pub_good["receipt"]["generation"],
          {"rc": proc_good.returncode, "stdout": proc_good.stdout[:400]})
    check_cleanup("K final validation success cleans up ownership", report_good)
    f.cleanup_cache()



def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN"))
    parser.add_argument("--harness", default=os.environ.get("MAD_HARNESS"))
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    if not args.mad or not args.harness:
        print("usage: run-result-integrity-r10d3b-tests.py --mad PATH --harness PATH", file=sys.stderr)
        return 2
    mad = Mad(Path(args.mad))
    harness = Harness(Path(args.harness))
    work = Path(tempfile.mkdtemp(prefix="mad-r10d3b-tests-"))
    try:
        section_projection(mad, harness, work)
        section_cli_result_export(mad, harness, work)
        section_refusals(mad, harness, work)
        section_destinations_stdout(mad, harness, work)
        section_composed_and_serve(mad, harness, work)
        section_parameterized(mad, harness, work)
        section_serve_request_binding(mad, harness, work)
        section_session_transitions(mad, harness, work)
        section_cli_export_live_cache(mad, harness, work)
        section_json_stdout_final_validation(mad, harness, work)
        section_compatibility(mad, harness, work)
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)
        else:
            print(f"work dir kept: {work}")
    print(f"\n{RESULT_LABEL}: {PASS} passed, {FAIL} failed, {SKIP} skipped")
    return 1 if FAIL else 0


if __name__ == "__main__":
    RESULT_LABEL = "R10D3B"
    sys.exit(main())
