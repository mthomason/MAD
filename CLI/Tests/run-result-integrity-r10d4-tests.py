#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage R1.0D4 internal receipt-v3 writer and publication lifecycle acceptance tests.

The writer is reached only through the test-only compiled harness
(`mad-verified-delivery-harness`), whose trusted provider supplies explicit
synthetic identity fixtures and invokes the real CLI/serve, refresh, session
preview, save and promotion entry points over the shared engine implementation.
The released public `mad` binary is tested separately for production isolation:
it keeps emitting/reading v1/v2 and refuses v3 without fallback.

Expected values (rows, counts, digests, canonical receipt bytes, metadata
digest, parameter fingerprints, mutations and failures) are computed
independently in Python.
"""
from __future__ import annotations

import argparse
try:
    import fcntl
except ImportError:  # Windows
    fcntl = None
import hashlib
import hmac
import importlib.util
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

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("mad_d3b_acceptance", HERE / "run-result-integrity-r10d3b-tests.py")
d3b = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(d3b)

ROWS = d3b.ROWS
PLAIN_KEYS = d3b.PLAIN_KEYS
PLAIN_SCHEMA = d3b.PLAIN_SCHEMA
SENTINEL = d3b.SENTINEL
Fixture = d3b.Fixture
expected_plain_machine_rows = d3b.expected_plain_machine_rows
expected_plain_rows = d3b.expected_plain_rows
expected_csv_bytes = d3b.expected_csv_bytes

PASS = 0
FAIL = 0
SKIP = 0


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {str(detail)[:2400]}")


def skip(name: str, reason: str) -> None:
    global SKIP
    SKIP += 1
    print(f"skip {name}: {reason}")


CTX_KEY_A = "a1f0" * 16
CTX_BIND_A = "b1e0" * 16
SOURCE_KEY_A = "c1d0" * 16
CTX_KEY_B = "d1c0" * 16
CTX_BIND_B = "e1b0" * 16
SOURCE_KEY_B = "f1a0" * 16
WRITER_A = {"keyId": CTX_KEY_A, "binding": CTX_BIND_A, "sourceKey": SOURCE_KEY_A}
PARAM_VALUE_SENTINEL = "987654321"

UUID4_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
TIMESTAMP_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-3][0-9]T[0-2][0-9]:[0-5][0-9]:[0-5][0-9]Z$")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(Path(path).read_bytes())


def canonical_string(value: str) -> str:
    out = ['"']
    for ch in value:
        code = ord(ch)
        if ch == '"':
            out.append('\\"')
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\b":
            out.append("\\b")
        elif ch == "\t":
            out.append("\\t")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\f":
            out.append("\\f")
        elif ch == "\r":
            out.append("\\r")
        elif code < 0x20:
            out.append("\\u%04x" % code)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def canonical_json(value) -> str:
    if isinstance(value, str):
        return canonical_string(value)
    if isinstance(value, bool) or value is None:
        raise ValueError("booleans/nulls are not part of the receipt v3 canonical contract")
    if isinstance(value, int):
        if not -(2**53 - 1) <= value <= (2**53 - 1):
            raise ValueError("integer out of the canonical JSON-safe range")
        return str(value)
    if isinstance(value, list):
        return "[" + ",".join(canonical_json(item) for item in value) + "]"
    if isinstance(value, dict):
        pieces = []
        for key in sorted(value.keys()):
            if not isinstance(key, str):
                raise ValueError("object key is not a string")
            pieces.append(canonical_string(key) + ":" + canonical_json(value[key]))
        return "{" + ",".join(pieces) + "}"
    raise ValueError(f"unsupported canonical value {type(value)!r}")


def receipt_with_digest(receipt: dict) -> tuple[bytes, str]:
    payload = {k: v for k, v in receipt.items() if k != "metadataSha256"}
    payload_bytes = canonical_json(payload).encode("utf-8")
    metadata = sha256_bytes(b"MAD-RECEIPT-METADATA-V3\n" + payload_bytes)
    full = dict(receipt)
    full["metadataSha256"] = metadata
    return canonical_json(full).encode("utf-8") + b"\n", metadata


def canonical_checks(receipt_path: Path) -> list[str]:
    errors = []
    try:
        data = receipt_path.read_bytes()
    except OSError as exc:
        return [f"receipt unreadable: {exc}"]
    if not data.endswith(b"\n") or data.endswith(b"\n\n"):
        errors.append("receipt must end with exactly one LF")
    try:
        receipt = json.loads(data.decode("utf-8"))
    except Exception as exc:
        return errors + [f"receipt JSON parse failed: {exc}"]
    try:
        expected_full, metadata = receipt_with_digest(receipt)
    except Exception as exc:
        return errors + [f"canonical serialization failed: {exc}"]
    if receipt.get("metadataSha256") != metadata:
        errors.append("metadataSha256 disagrees with the independent canonical metadata digest")
    if data != expected_full:
        errors.append("receipt file bytes are not canonical UTF-8 JSON plus one LF")
    return errors


def param_decl_digest_integer(name: str, nullable: str = "0") -> str:
    def field(s: str) -> bytes:
        raw = s.encode("utf-8")
        return len(raw).to_bytes(8, "big") + raw
    message = b"MAD-PARAM-DECL-V1\n"
    message += field("0") + field(name) + field("integer") + field("0") + field("0") + field(nullable) + field("program")
    return sha256_bytes(message)


def param_value_fingerprint(cache_dir: Path, declaration_digest: str, name: str, value: int) -> dict:
    key = (Path(cache_dir) / ".publication-param.key").read_bytes()
    assert len(key) == 32, len(key)

    def field(s: str) -> bytes:
        raw = s.encode("utf-8")
        return len(raw).to_bytes(8, "big") + raw
    message = b"MAD-PARAM-VALUES-V1\n" + field(declaration_digest)
    message += field("0") + field(name) + field("integer") + field("0") + field("0") + field("0") + field("program")
    message += field("value:integer") + field(str(value))
    return {
        "scheme": "MAD-PARAM-VALUES-V1",
        "algorithm": "hmac-sha256",
        "keyId": sha256_bytes(b"MAD-PARAM-KEY-ID-V1\n" + key),
        "digest": hmac.new(key, message, hashlib.sha256).hexdigest(),
    }


class Harness:
    def __init__(self, binary: Path):
        self.binary = Path(binary).resolve()
        self.mad = d3b.Mad(self.binary)

    def env(self, home: Path, extra_env=None):
        env = self.mad.env(home)
        if extra_env:
            env.update(extra_env)
        return env

    def run_spec(self, case: Path, home: Path, spec: dict, args, tag: str,
                 mode: str | None = None, extra_env=None, timeout: int = 300):
        spec_path = case / f"spec-{tag}.json"
        report_path = case / f"report-{tag}.json"
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        cmd = [str(self.binary), "--spec", str(spec_path), "--report", str(report_path)]
        if mode:
            cmd.append(mode)
        cmd += ["--", *args]
        proc = subprocess.run(cmd, cwd=str(case), env=self.env(home, extra_env), input="",
                              capture_output=True, text=True, timeout=timeout)
        report = {}
        if report_path.exists():
            try:
                report = json.loads(report_path.read_text(encoding="utf-8"))
            except Exception:
                report = {}
        return proc, report


class StagingSession:
    """Test-only interactive harness process for persistent staging-ownership tests."""

    def __init__(self, harness: Harness, case: Path, home: Path, spec: dict, tag: str, extra_env=None):
        self.harness = harness
        self.spec_path = case / f"staging-spec-{tag}.json"
        self.report_path = case / f"staging-report-{tag}.json"
        self.spec_path.write_text(json.dumps(spec), encoding="utf-8")
        self.proc = subprocess.Popen(
            [str(harness.binary), "--spec", str(self.spec_path), "--report", str(self.report_path), "--staging-session"],
            cwd=str(case), env=harness.env(home, extra_env), stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        self.stderr_lines = []
        threading.Thread(target=self._drain, daemon=True).start()

    def _drain(self):
        try:
            for line in self.proc.stderr:
                self.stderr_lines.append(line)
                if len(self.stderr_lines) > 300:
                    del self.stderr_lines[:150]
        except Exception:
            pass

    def request(self, cmd: str, **params):
        message = {"cmd": cmd}
        message.update(params)
        try:
            self.proc.stdin.write(json.dumps(message) + "\n")
            self.proc.stdin.flush()
            line = self.proc.stdout.readline()
        except Exception as exc:
            return {"cmd": cmd, "__write_error__": str(exc), "stderr": "".join(self.stderr_lines)[-800:]}
        if not line:
            return {"cmd": cmd, "__empty__": "".join(self.stderr_lines)[-800:]}
        try:
            return json.loads(line)
        except Exception:
            return {"cmd": cmd, "__raw__": line[:800]}

    def close(self):
        report = {}
        try:
            if self.proc.poll() is None:
                self.request("quit")
                self.proc.wait(timeout=15)
        except Exception:
            try:
                self.proc.kill()
                self.proc.wait(timeout=5)
            except Exception:
                pass
        if self.report_path.exists():
            try:
                report = json.loads(self.report_path.read_text(encoding="utf-8"))
            except Exception:
                report = {}
        return report

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


class ServeHarness:
    def __init__(self, harness: Harness, case: Path, home: Path, spec: dict, tag: str, extra_env=None):
        self.harness = harness
        self.spec_path = case / f"serve-spec-{tag}.json"
        self.report_path = case / f"serve-report-{tag}.json"
        self.spec_path.write_text(json.dumps(spec), encoding="utf-8")
        self.proc = subprocess.Popen(
            [str(harness.binary), "--spec", str(self.spec_path), "--report", str(self.report_path), "--", "serve"],
            cwd=str(case), env=harness.env(home, extra_env), stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        self.next_id = 1
        self.stderr_lines = []
        threading.Thread(target=self._drain, daemon=True).start()

    def _drain(self):
        try:
            for line in self.proc.stderr:
                self.stderr_lines.append(line)
                if len(self.stderr_lines) > 200:
                    del self.stderr_lines[:100]
        except Exception:
            pass

    def request(self, method: str, params: dict):
        msg_id = self.next_id
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": msg_id, "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            return {"__empty__": "".join(self.stderr_lines)[:800]}
        try:
            return json.loads(line)
        except Exception:
            return {"__raw__": line[:800]}

    def close(self):
        report = {}
        try:
            if self.proc.poll() is None:
                self.request("shutdown", {})
                self.proc.wait(timeout=10)
        except Exception:
            try:
                self.proc.kill()
                self.proc.wait(timeout=5)
            except Exception:
                pass
        if self.report_path.exists():
            try:
                report = json.loads(self.report_path.read_text(encoding="utf-8"))
            except Exception:
                report = {}
        return report

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def clean_cache(fixture: Fixture):
    for path in list(fixture.cache.iterdir()):
        if path.name == ".publication.lock":
            continue
        if path.is_dir():
            shutil.rmtree(path)
        else:
            path.unlink()


def stable_map(fixture: Fixture) -> Path:
    return fixture.cache / f"{fixture.cache.name}.mdcache"


def writer_spec(doc: Path, writer: dict | None = None, **extra) -> dict:
    merged = dict(WRITER_A)
    if writer:
        merged.update(writer)
    merged.update(extra)
    return {"document": str(doc), "writer": merged, "trustedContext": {
        "keyId": merged["keyId"], "binding": merged["binding"], "sourceKey": merged["sourceKey"]}}


def reader_spec(doc: Path, evidence: dict | None = None, trusted: dict | None = None,
                options: dict | None = None, binding: dict | None = None, **extra) -> dict:
    trusted = trusted or WRITER_A
    spec = {
        "document": str(doc),
        "documentSha256": sha256_file(doc),
        "trustedContext": dict(trusted),
        "evidence": {"deriveFromDocument": True},
        "options": {"verificationDepth": "content-verified", "selectedQueryIdentifiers": ["0"],
                    "publicationId": None, "adapter": "automatic"},
        "binding": binding or {"parameterDeclarationDigest": None, "normalizedParameterValues": None},
    }
    if evidence:
        spec["evidence"].update(evidence)
    if options:
        spec["options"].update(options)
    spec.update(extra)
    return spec


def inspect_cache(harness: Harness, fixture: Fixture, tag: str, stable: Path | None = None):
    spec = {"cacheDirectory": str(fixture.cache),
            "stableMapURL": str(stable if stable is not None else stable_map(fixture))}
    return harness.run_spec(fixture.case, fixture.home, spec, [], tag, mode="--receipt-v3-inspect")


def recover_cache(harness: Harness, fixture: Fixture, tag: str, doc: Path | None = None,
                  stable: Path | None = None, extra: dict | None = None):
    spec = {"cacheDirectory": str(fixture.cache),
            "stableMapURL": str(stable if stable is not None else stable_map(fixture))}
    if doc is not None:
        spec["document"] = str(doc)
    if extra:
        spec.update(extra)
    return harness.run_spec(fixture.case, fixture.home, spec, [], tag, mode="--receipt-v3-recover")


def definition_facts(harness: Harness, fixture: Fixture, doc: Path, trusted: dict | None = None, tag: str = "facts"):
    spec = {"document": str(doc), "trustedContext": dict(trusted or WRITER_A)}
    proc, report = harness.run_spec(fixture.case, fixture.home, spec, [], tag, mode="--definition")
    return proc, report.get("facts") or {}, report


def trace_events(path: Path) -> str:
    return path.read_text(encoding="utf-8") if path.exists() else ""


def expected_rows_for_minimum(minimum: int):
    return expected_plain_rows([r for r in ROWS if r[0] >= minimum])


def expected_machine_for_minimum(minimum: int):
    return expected_plain_machine_rows([r for r in ROWS if r[0] >= minimum])


def verify_publication(fixture: Fixture, label: str, expected_parameterized: bool | None = None,
                       expect_stable_publication: bool = True, expect_nodes=None,
                       allow_pending: bool = False):
    """Independent receipt/map/row/aux verification for a writer publication."""
    errors = []
    cache = fixture.cache
    receipt_path = cache / "generation.json"
    errors.extend(canonical_checks(receipt_path))
    receipt = json.loads(receipt_path.read_text(encoding="utf-8")) if receipt_path.exists() else {}
    if receipt.get("version") != 3:
        errors.append("receipt version is not 3")
    if receipt.get("publication") != {"state": "committed"}:
        errors.append("publication state is not committed")
    publication_id = receipt.get("publicationId", "")
    generation = receipt.get("generation", "")
    if not UUID4_RE.match(str(publication_id)):
        errors.append("publicationId is not a canonical lowercase UUID v4")
    if not UUID4_RE.match(str(generation)):
        errors.append("root generation is not a canonical lowercase UUID v4")
    if receipt.get("queryIdentifier") != "0":
        errors.append("root queryIdentifier is not 0")
    execution = receipt.get("execution") or {}
    if not UUID4_RE.match(str(execution.get("id", ""))):
        errors.append("execution.id is not a canonical lowercase UUID v4")
    if execution.get("id") == publication_id:
        errors.append("publicationId collides with execution.id")
    for key in ("publishedAt", "executedAt"):
        value = receipt.get(key) if key == "publishedAt" else execution.get("executedAt")
        if not isinstance(value, str) or not TIMESTAMP_RE.match(value):
            errors.append(f"{key} is not a strict UTC timestamp")
    try:
        pub_t = time.mktime(time.strptime(receipt.get("publishedAt", ""), "%Y-%m-%dT%H:%M:%SZ"))
        exec_t = time.mktime(time.strptime(execution.get("executedAt", ""), "%Y-%m-%dT%H:%M:%SZ"))
        if exec_t > pub_t:
            errors.append("executedAt is later than publishedAt")
    except Exception:
        errors.append("timestamps cannot be parsed")
    for key in ("documentRevisionSha256",):
        if not HEX64_RE.match(str(receipt.get(key, ""))):
            errors.append(f"{key} is not lowercase SHA-256 hex")
    ed = receipt.get("executionDefinition") or {}
    if ed.get("scheme") != "MAD-EXECUTION-DEFINITION-V1" or not HEX64_RE.match(str(ed.get("digest", ""))):
        errors.append("executionDefinition is malformed")
    ec = receipt.get("executionContext") or {}
    if ec.get("scheme") != "MAD-EXECUTION-CONTEXT-V1" or ec.get("scope") != "user-local" or \
            not HEX64_RE.match(str(ec.get("keyId", ""))) or not HEX64_RE.match(str(ec.get("binding", ""))):
        errors.append("executionContext is malformed")
    if receipt.get("rowStorage") != {"format": "mad-sqlite-result", "version": 1}:
        errors.append("rowStorage is malformed")
    baseline = ["content-integrity-sha-256", "execution-context-binding-v1", "execution-definition-digest-v1",
                "publication-associations-v1", "receipt-metadata-sha-256", "row-storage-mad-sqlite-result-v1"]
    caps = receipt.get("requiredCapabilities")
    if caps != baseline:
        errors.append("requiredCapabilities are not the sorted baseline set")
    if receipt.get("integrityAlgorithm") != "sha-256":
        errors.append("integrityAlgorithm is not sha-256")
    sources = receipt.get("sources")
    if not isinstance(sources, list):
        errors.append("sources is not an array")
        sources = []
    for index, source in enumerate(sources):
        if sorted(source.keys()) != ["driver", "identity"]:
            errors.append(f"source {index} has unexpected fields")
            continue
        if source["driver"] not in ("sqlite3", "mysql", "postgres", "sqlserver", "unknown"):
            errors.append(f"source {index} driver is invalid")
        identity = source["identity"]
        if sorted(identity.keys()) != ["algorithm", "digest", "keyId", "scheme"]:
            errors.append(f"source {index} identity has unexpected fields")
            continue
        if identity["scheme"] != "MAD-SOURCE-IDENTITY-V1" or identity["algorithm"] != "hmac-sha256":
            errors.append(f"source {index} identity scheme/algorithm invalid")
        if identity["keyId"] != ec.get("keyId"):
            errors.append(f"source {index} identity keyId differs from executionContext.keyId")
        if not HEX64_RE.match(str(identity["digest"])):
            errors.append(f"source {index} identity digest invalid")
    if expected_parameterized is not None:
        has_param = "parameter" in receipt
        if has_param != expected_parameterized:
            errors.append("parameter presence disagrees with the expectation")
    if "parameter" in receipt:
        parameter = receipt["parameter"]
        if sorted(parameter.keys()) != ["declarationDigest", "valueFingerprint"]:
            errors.append("parameter fields malformed")
        elif not HEX64_RE.match(str(parameter["declarationDigest"])):
            errors.append("parameter declarationDigest invalid")
        else:
            fp = parameter["valueFingerprint"]
            if sorted(fp.keys()) != ["algorithm", "digest", "keyId", "scheme"] or \
                    fp["scheme"] != "MAD-PARAM-VALUES-V1" or fp["algorithm"] != "hmac-sha256" or \
                    not HEX64_RE.match(str(fp["keyId"])) or not HEX64_RE.match(str(fp["digest"])):
                errors.append("parameter valueFingerprint malformed")
    nodes = receipt.get("nodes")
    if not isinstance(nodes, dict):
        errors.append("nodes is not an object")
        nodes = {}
    if expect_nodes is not None and sorted(nodes.keys(), key=int) != sorted([str(x) for x in expect_nodes], key=int):
        errors.append(f"node set disagrees: {sorted(nodes.keys())} vs {expect_nodes}")
    entries = [("0", receipt)] + [(key, nodes[key]) for key in sorted(nodes.keys(), key=int)]
    seen_generations = set()
    seen_files = set()
    for qid, entry in entries:
        if not isinstance(entry, dict):
            errors.append(f"entry {qid} is not an object")
            continue
        gen = entry.get("generation", "")
        if not UUID4_RE.match(str(gen)) or gen in seen_generations or gen == publication_id:
            errors.append(f"entry {qid} generation invalid, duplicate or colliding")
        seen_generations.add(gen)
        if entry.get("queryIdentifier") != qid:
            errors.append(f"entry {qid} queryIdentifier mismatch")
        row_file = f"{gen}.maddb"
        map_file = f"{gen}.mdcache"
        if entry.get("rowFile") != row_file or entry.get("columnMapFile") != map_file:
            errors.append(f"entry {qid} file names do not match generation")
        for name in (row_file, map_file):
            if name in seen_files:
                errors.append(f"duplicate file name {name}")
            seen_files.add(name)
        row_path = cache / row_file
        map_path = cache / map_file
        integrity = entry.get("integrity") or {}
        if not row_path.is_file():
            errors.append(f"entry {qid} row file missing")
            continue
        if not map_path.is_file():
            errors.append(f"entry {qid} map file missing")
            continue
        row_bytes = row_path.read_bytes()
        map_bytes = map_path.read_bytes()
        if integrity.get("rowFileBytes") != len(row_bytes) or integrity.get("rowFileSha256") != sha256_bytes(row_bytes):
            errors.append(f"entry {qid} row integrity disagrees with file bytes")
        if integrity.get("columnMapBytes") != len(map_bytes) or integrity.get("columnMapSha256") != sha256_bytes(map_bytes):
            errors.append(f"entry {qid} map integrity disagrees with file bytes")
        for suffix in ("-journal", "-wal", "-shm"):
            if Path(str(row_path) + suffix).exists() or Path(str(map_path) + suffix).exists():
                errors.append(f"entry {qid} leaves SQLite sidecar {suffix}")
        try:
            map_plist = plistlib.loads(map_bytes)
        except Exception as exc:
            errors.append(f"entry {qid} map is not a binary plist: {exc}")
            continue
        marker = map_plist.get("madPublication")
        if not isinstance(marker, dict) or marker != {
            "schema": "mad-publication-map-marker-v1",
            "publicationId": publication_id,
            "entryGeneration": gen,
            "queryIdentifier": qid,
            "receiptVersion": 3,
        }:
            errors.append(f"entry {qid} map marker mismatch: {marker}")
        if map_plist.get("urlFastCache") != row_file:
            errors.append(f"entry {qid} map row file name mismatch")
        if map_plist.get("rowCounter") != entry.get("rowCount"):
            errors.append(f"entry {qid} map rowCounter disagrees with receipt rowCount")
        column_keys = map_plist.get("columnKeys") or []
        map_columns = map_plist.get("columns") or {}
        receipt_columns = entry.get("columns") or []
        if len(column_keys) != len(receipt_columns) or len(map_columns) != len(column_keys):
            errors.append(f"entry {qid} column counts disagree")
        for index, column in enumerate(receipt_columns):
            if index >= len(column_keys):
                break
            physical = column_keys[index]
            mapped = map_columns.get(physical) or {}
            if mapped.get("identifier") != column.get("key"):
                errors.append(f"entry {qid} column {index} key mismatch")
            type_token = d3b.TYPE_CODE_TO_TOKEN.get(int(mapped.get("type", -1)))
            if mapped.get("identifier") != column.get("key") or type_token != column.get("type") or \
                    d3b.TYPE_TOKEN_ENCODING.get(type_token) != column.get("encoding"):
                errors.append(f"entry {qid} column {index} type/encoding mismatch: {mapped.get('type')} vs {column}")
            precision = int(mapped.get("dataPercision", 0) or 0)
            numeric = type_token in ("MADDataTypeDecimal", "MADDataTypeNumber")
            if numeric and precision > 0:
                if column.get("scale") != precision:
                    errors.append(f"entry {qid} column {index} scale mismatch")
            elif "scale" in column:
                errors.append(f"entry {qid} column {index} unexpectedly declares scale")
        if entry.get("rowCount", 0) >= 1 and not receipt_columns:
            errors.append(f"entry {qid} has rows but no columns")
        try:
            con = sqlite3.connect(f"file:{row_path}?mode=ro", uri=True)
            tables = con.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").fetchall()
            if len(tables) != 1:
                errors.append(f"entry {qid} row database does not hold exactly one table: {tables}")
            else:
                table = tables[0][0]
                count = con.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
                if count != entry.get("rowCount"):
                    errors.append(f"entry {qid} SQLite count {count} != declared {entry.get('rowCount')}")
                info = con.execute(f'PRAGMA table_info("{table}")').fetchall()
                if [row[1] for row in info] != column_keys:
                    errors.append(f"entry {qid} SQLite physical columns disagree with map")
            con.close()
        except Exception as exc:
            errors.append(f"entry {qid} row database unreadable: {exc}")
    if expect_stable_publication:
        stable = stable_map(fixture)
        if not stable.is_file():
            errors.append("stable compatibility map is missing")
        else:
            try:
                stable_plist = plistlib.loads(stable.read_bytes())
                marker = stable_plist.get("madPublication") or {}
                if marker.get("publicationId") != publication_id or marker.get("entryGeneration") != generation or \
                        marker.get("queryIdentifier") != "0":
                    errors.append(f"stable map marker does not match publication: {marker}")
                if stable.read_bytes() != (cache / f"{generation}.mdcache").read_bytes():
                    errors.append("stable map bytes differ from the root retained map")
            except Exception as exc:
                errors.append(f"stable map unreadable: {exc}")
        marker_path = cache / "publication-format.json"
        if not marker_path.is_file():
            errors.append("publication-format marker missing")
        else:
            marker = json.loads(marker_path.read_text(encoding="utf-8"))
            if marker != {"version": 1, "format": "mad-generation", "state": "committed"}:
                errors.append(f"publication-format marker unexpected: {marker}")
    if not allow_pending:
        for path in cache.iterdir():
            if path.name.startswith(".mad-receipt-") or path.name.startswith(".mad-stable-") or \
                    path.name.startswith(".mad-stage-"):
                errors.append(f"leftover temporary or lease file {path.name}")
    return receipt, errors


def run_writer_refresh(harness: Harness, fixture: Fixture, tag: str = "write", writer: dict | None = None,
                       args_extra=None, extra_env=None, timeout: int = 300, doc_name: str | None = None):
    doc = fixture.doc if doc_name is None else fixture.case / doc_name
    spec = writer_spec(doc, writer)
    args = ["refresh", doc.name] + list(args_extra or []) + ["--json"]
    return harness.run_spec(fixture.case, fixture.home, spec, args, tag,
                            extra_env=extra_env, timeout=timeout)


def first_writer_result(report: dict):
    results = report.get("writerResults") or []
    return results[-1] if results else {}


def run_reader_cli(harness: Harness, fixture: Fixture, args, tag: str = "read", doc: Path | None = None,
                   trusted: dict | None = None, evidence: dict | None = None, options: dict | None = None,
                   binding: dict | None = None, extra_env=None, timeout: int = 180):
    doc = doc or fixture.doc
    spec = reader_spec(doc, evidence=evidence, trusted=trusted, options=options, binding=binding)
    return harness.run_spec(fixture.case, fixture.home, spec, args, tag, extra_env=extra_env, timeout=timeout)


def verify_no_source_contact(harness: Harness, fixture: Fixture, label: str, args, doc: Path | None = None,
                             trusted: dict | None = None, evidence: dict | None = None,
                             options: dict | None = None, binding: dict | None = None,
                             expect_ok: bool = True):
    trace = fixture.case / f"trace-{label}.tsv"
    trace.write_text("", encoding="utf-8")
    proc, report = run_reader_cli(harness, fixture, args, tag=label, doc=doc, trusted=trusted,
                                  evidence=evidence, options=options, binding=binding,
                                  extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    observed = trace_events(trace)
    rc_ok = proc.returncode == 0 if expect_ok else proc.returncode != 0
    check(f"{label} {'offline read' if expect_ok else 'offline refusal'} has no source or credential contact",
          rc_ok and "source-open" not in observed and "secret-acquire" not in observed,
          {"rc": proc.returncode, "trace": observed[:600], "stdout": proc.stdout[:400], "stderr": proc.stderr[:400]})
    return proc, report


# ---------------------------------------------------------------------------
# R: real data round trips through writer + existing verified reader
# ---------------------------------------------------------------------------

def section_real_data(mad: d3b.Mad, harness: Harness, work: Path):
    # R1 ordinary parameterless publication
    f = Fixture(mad, work, "R-plain")
    clean_cache(f)
    trace = f.case / "trace-write.tsv"
    trace.write_text("", encoding="utf-8")
    proc, report = run_writer_refresh(harness, f, "plain-write", extra_env={"MAD_CLI_TEST_TRACE": str(trace)})
    result = first_writer_result(report)
    payload = d3b.run_json(proc)
    check("R plain writer refresh succeeds through the real CLI refresh entry point",
          proc.returncode == 0 and payload.get("ok") is True and payload.get("published") is True
          and result.get("outcome") == "committed" and result.get("committed") is True
          and result.get("maintenanceWarnings") == [] and result.get("previousPublicationId") == ""
          and not result.get("possiblyCommitted") and result.get("failedBeforeCommit") is False,
          {"rc": proc.returncode, "payload": payload, "result": result, "stderr": proc.stderr[:400]})
    check("R writer refresh contacts the source as positive control",
          "source-open" in trace_events(trace), trace_events(trace)[:400])
    receipt, errors = verify_publication(f, "R-plain", expected_parameterized=False, expect_nodes=[])
    check("R writer receipt, maps, rows, markers and canonical bytes satisfy independent checks",
          not errors, errors)
    facts_proc, facts, _ = definition_facts(harness, f, f.doc)
    check("R receipt binds the engine-derived definition, context, revision and source classification",
          facts_proc.returncode == 0
          and receipt.get("executionDefinition", {}).get("digest") == facts.get("definitionDigest")
          and receipt.get("executionContext", {}).get("keyId") == CTX_KEY_A
          and receipt.get("executionContext", {}).get("binding") == CTX_BIND_A
          and receipt.get("documentRevisionSha256") == sha256_file(f.doc)
          and [s.get("driver") for s in receipt.get("sources", [])] == (facts.get("sourceDrivers") or [])
          and len(receipt.get("sources", [])) == facts.get("sourceCount"),
          {"receipt": {k: receipt.get(k) for k in ("executionDefinition", "executionContext", "documentRevisionSha256", "sources")},
           "facts": facts})
    check("R plain receipt has no parameter object when none are declared",
          "parameter" not in receipt and facts.get("parameterDeclared") is False,
          {"receiptKeys": sorted(receipt.keys()), "declared": facts.get("parameterDeclared")})
    check("R execution snapshot captured at production records execution identity/time and revision",
          len(report.get("captureRecords") or []) == 1
          and report["captureRecords"][-1]["completeForPublication"] is True
          and report["captureRecords"][-1]["rootGeneration"] == receipt["generation"]
          and report["captureRecords"][-1]["executionIdentifier"] == receipt["execution"]["id"]
          and report["captureRecords"][-1]["executedAt"] == receipt["execution"]["executedAt"]
          and report["captureRecords"][-1]["documentRevisionSha256"] == receipt["documentRevisionSha256"]
          and report["captureRecords"][-1]["definitionDigest"] == facts.get("definitionDigest"),
          report.get("captureRecords"))
    check("R writer reports independent preparation and lock timing metrics",
          result.get("preparationSeconds", 0) > 0 and result.get("lockWaitSeconds", 0) >= 0
          and result.get("lockHoldSeconds", 0) > 0
          and result.get("resultBytesDigested", 0) >= receipt["integrity"]["rowFileBytes"] + receipt["integrity"]["columnMapBytes"],
          result)
    # Cold reader in a fresh harness process after the writer process exited.
    read_proc, read_report = verify_no_source_contact(
        harness, f, "plain-read", ["result", f.doc.name, "--json"])
    read_payload = d3b.run_json(read_proc)
    check("R cold verified reader consumes writer publication with independent row values",
          read_proc.returncode == 0 and read_payload.get("ok") is True
          and read_payload.get("rowCount") == len(ROWS)
          and read_payload.get("rows") == expected_plain_machine_rows(ROWS)
          and read_payload.get("generation") == receipt["generation"]
          and [c.get("key") for c in read_payload.get("columns", [])] == d3b.PLAIN_KEYS
          and [c.get("type") for c in read_payload.get("columns", [])] ==
              ["Number", "Integer", "String", "String", "Integer", "String"]
          and any(a.get("opened") is True for a in read_report.get("openAttempts") or []),
          {"rc": read_proc.returncode, "payload": read_payload, "report": read_report.get("openAttempts")})
    handles = read_report.get("handles") or []
    check("R cold verified reader reports publication metadata and no revision warning",
          handles and handles[0]["publicationId"] == receipt["publicationId"]
          and handles[0]["generation"] == receipt["generation"]
          and handles[0]["publishedAt"] == receipt["publishedAt"]
          and handles[0]["executedAt"] == receipt["execution"]["executedAt"]
          and handles[0]["warnings"] == [] and handles[0]["isClosed"] is True,
          handles)

    # R2 genuinely empty result
    z = Fixture(mad, work, "R-zero", rows=[])
    clean_cache(z)
    proc, report = run_writer_refresh(harness, z, "zero-write")
    result = first_writer_result(report)
    receipt_z, errors = verify_publication(z, "R-zero", expected_parameterized=False, expect_nodes=[])
    check("R zero-row writer refresh publishes a real empty publication",
          proc.returncode == 0 and result.get("outcome") == "committed" and not errors
          and receipt_z.get("rowCount") == 0
          and receipt_z.get("integrity", {}).get("rowFileBytes", 0) > 0,
          {"rc": proc.returncode, "result": result, "errors": errors, "rowCount": receipt_z.get("rowCount")})
    zproc, zpayload = verify_no_source_contact(harness, z, "zero-read", ["result", z.doc.name, "--json"])
    zpayload = d3b.run_json(zproc)
    check("R zero-row verified publication reads as a successful empty result",
          zproc.returncode == 0 and zpayload.get("ok") is True and zpayload.get("rowCount") == 0
          and zpayload.get("rows") == [] and zpayload.get("generation") == receipt_z.get("generation"),
          {"rc": zproc.returncode, "payload": zpayload})

    # R3 typed parameter values (minimum=1 then minimum=5 replacing the publication)
    p = Fixture(mad, work, "R-param", parameterized=True)
    clean_cache(p)
    proc, report = run_writer_refresh(harness, p, "param-write-1", args_extra=["--param", "minimum=1"])
    result = first_writer_result(report)
    receipt_p, errors = verify_publication(p, "R-param", expected_parameterized=True, expect_nodes=[])
    decl = param_decl_digest_integer("minimum")
    fp1 = param_value_fingerprint(p.cache, decl, "minimum", 1)
    check("R parameterized writer refresh commits a v3 publication with keyed parameter identity",
          proc.returncode == 0 and result.get("outcome") == "committed" and not errors
          and receipt_p.get("parameter", {}).get("declarationDigest") == decl
          and receipt_p.get("parameter", {}).get("valueFingerprint") == fp1,
          {"rc": proc.returncode, "result": result, "errors": errors,
           "parameter": receipt_p.get("parameter"), "expected": fp1, "decl": decl})
    raw_receipt_bytes = (p.cache / "generation.json").read_bytes()
    check("R parameterized receipt does not contain the raw parameter name or values",
          b"minimum" not in raw_receipt_bytes and b"987654321" not in raw_receipt_bytes
          and json.dumps(receipt_p, separators=(",", ":")).count("minimum") == 0,
          raw_receipt_bytes[:400])
    pbind = {"parameterDeclarationDigest": decl, "normalizedParameterValues": {"minimum": 1}}
    pproc, preport = verify_no_source_contact(
        harness, p, "param-read-1", ["result", p.doc.name, "--param", "minimum=1", "--json"],
        evidence={"parameterValueFingerprint": fp1}, binding=pbind)
    ppayload = d3b.run_json(pproc)
    check("R parameterized cold verified reader returns the independently expected filtered rows",
          pproc.returncode == 0 and ppayload.get("ok") is True
          and ppayload.get("rowCount") == 6
          and ppayload.get("rows") == expected_machine_for_minimum(1)
          and ppayload.get("generation") == receipt_p.get("generation"),
          {"rc": pproc.returncode, "payload": ppayload, "stderr": pproc.stderr[:300]})
    first_pub = receipt_p["publicationId"]
    first_gen = receipt_p["generation"]
    proc2, report2 = run_writer_refresh(harness, p, "param-write-5", args_extra=["--param", "minimum=5"])
    result2 = first_writer_result(report2)
    receipt_p2, errors2 = verify_publication(p, "R-param-5", expected_parameterized=True, expect_nodes=[])
    fp5 = param_value_fingerprint(p.cache, decl, "minimum", 5)
    check("R re-refresh with different typed parameter values creates a new publication and fingerprint",
          proc2.returncode == 0 and result2.get("outcome") == "committed" and not errors2
          and receipt_p2.get("publicationId") != first_pub
          and receipt_p2.get("generation") != first_gen
          and result2.get("previousPublicationId") == first_pub
          and receipt_p2.get("execution", {}).get("id") != receipt_p.get("execution", {}).get("id")
          and receipt_p2.get("parameter", {}).get("valueFingerprint") == fp5
          and fp5 != fp1,
          {"rc": proc2.returncode, "result": result2, "errors": errors2,
           "old": first_pub, "new": receipt_p2.get("publicationId"), "fp5": fp5})
    pbind5 = {"parameterDeclarationDigest": decl, "normalizedParameterValues": {"minimum": 5}}
    pproc5, _ = verify_no_source_contact(
        harness, p, "param-read-5", ["result", p.doc.name, "--param", "minimum=5", "--json"],
        evidence={"parameterValueFingerprint": fp5}, binding=pbind5)
    ppayload5 = d3b.run_json(pproc5)
    check("R parameterized value-5 verified reader returns the independent subset",
          pproc5.returncode == 0 and ppayload5.get("ok") is True and ppayload5.get("rowCount") == 2
          and ppayload5.get("rows") == expected_machine_for_minimum(5)
          and ppayload5.get("generation") == receipt_p2.get("generation"),
          {"rc": pproc5.returncode, "payload": ppayload5})
    # Stale reuse under the old parameter value refuses (receipt now binds minimum=5).
    stale_proc, stale_report = run_reader_cli(
        harness, p, ["result", p.doc.name, "--param", "minimum=1", "--json"], tag="param-stale-read",
        evidence={"parameterValueFingerprint": fp1}, binding=pbind)
    stale_payload = d3b.run_json(stale_proc)
    check("R parameter value mismatch refuses stale reuse without rows",
          stale_proc.returncode != 0 and stale_payload.get("ok") is False and "rows" not in stale_payload
          and not any(a.get("opened") for a in stale_report.get("openAttempts") or []),
          {"rc": stale_proc.returncode, "payload": stale_payload, "attempts": stale_report.get("openAttempts")})

    # R4 composed root plus node entries
    c = Fixture(mad, work, "R-composed", composed=True)
    clean_cache(c)
    proc, report = run_writer_refresh(harness, c, "composed-write")
    result = first_writer_result(report)
    _, facts_c, _ = definition_facts(harness, c, c.doc)
    required_nodes = sorted([str(x) for x in facts_c.get("requiredNodeIdentifiers") or []], key=int)
    receipt_c, errors = verify_publication(c, "R-composed", expected_parameterized=False, expect_nodes=required_nodes)
    check("R composed writer publication commits the root and every required node entry",
          proc.returncode == 0 and result.get("outcome") == "committed" and not errors
          and sorted(receipt_c.get("nodes", {}).keys(), key=int) == required_nodes
          and bool(required_nodes),
          {"rc": proc.returncode, "result": result, "errors": errors,
           "nodes": sorted(receipt_c.get("nodes", {}).keys()) if receipt_c else None,
           "required": required_nodes})
    capture_c = (report.get("captureRecords") or [{}])[-1]
    check("R composed capture binds root and node generations",
          capture_c.get("rootGeneration") == receipt_c.get("generation")
          and capture_c.get("nodeGenerations") == {k: v["generation"] for k, v in (receipt_c.get("nodes") or {}).items()},
          capture_c)
    cproc, creport = verify_no_source_contact(harness, c, "composed-read", ["result", c.doc.name, "--json"])
    cpayload = d3b.run_json(cproc)
    expected_joined = [[1, "100.00", "2.00", 5], [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]]
    check("R composed root verified reader returns independent joined values",
          cproc.returncode == 0 and cpayload.get("ok") is True
          and cpayload.get("rowCount") == 3 and cpayload.get("rows") == expected_joined
          and cpayload.get("generation") == receipt_c.get("generation"),
          {"rc": cproc.returncode, "payload": cpayload, "expected": expected_joined})
    node_qid = str(c.query_ids_by_name.get("invoice_rates") or "")
    node_receipt = (receipt_c.get("nodes") or {}).get(node_qid, {})
    nproc, nreport = run_reader_cli(
        harness, c, ["result", c.doc.name, "--query", node_qid, "--json"], tag="composed-node-read")
    npayload = d3b.run_json(nproc)
    expected_node = [[1, "100.00", "2.00"], [2, "250.00", "3.00"], [3, "50.00", "4.00"]]
    check("R composed child node verified reader returns independent node values",
          node_qid != "" and node_receipt.get("generation") and nproc.returncode == 0
          and npayload.get("ok") is True and npayload.get("rowCount") == 3
          and npayload.get("rows") == expected_node
          and npayload.get("generation") == node_receipt.get("generation"),
          {"qid": node_qid, "rc": nproc.returncode, "payload": npayload, "expected": expected_node,
           "node": node_receipt.get("generation")})



# ---------------------------------------------------------------------------
# M: eligibility, refusal and mutations
# ---------------------------------------------------------------------------

def section_eligibility_mutation(mad: d3b.Mad, harness: Harness, work: Path):
    # Never-run shipping direct export refuses without creating/replacing destination (#162/#163 behavior).
    nf = Fixture(mad, work, "M-never-run")
    clean_cache(nf)
    dest = nf.case / "never.csv"
    dest.write_bytes(SENTINEL)
    proc = mad.run(["export", nf.doc.name, "--cached", "--format", "csv", "--out", str(dest)], nf.case, nf.home)
    check("M never-run direct export refuses and preserves the destination sentinel",
          proc.returncode != 0 and dest.read_bytes() == SENTINEL and not (nf.cache / "generation.json").exists(),
          {"rc": proc.returncode, "out": proc.stdout[:300], "err": proc.stderr[:300]})
    ref = mad.run(["refresh", nf.doc.name, "--json"], nf.case, nf.home)
    ok_export = mad.run(["export", nf.doc.name, "--cached", "--format", "csv", "--out", str(dest)], nf.case, nf.home)
    check("M positive control: shipping refresh then direct export succeeds with independent CSV bytes",
          ref.returncode == 0 and ok_export.returncode == 0
          and dest.read_bytes() == expected_csv_bytes(PLAIN_KEYS, expected_plain_machine_rows(ROWS)),
          {"refresh": ref.returncode, "export": ok_export.returncode,
           "bytes": dest.read_bytes()[:120] if dest.exists() else None, "err": ok_export.stderr[:300]})

    # Successful zero-row verified export (writer publication).
    z = Fixture(mad, work, "M-zero-export", rows=[])
    clean_cache(z)
    proc, report = run_writer_refresh(harness, z, "zero-write")
    zero_dest = z.case / "zero.csv"
    zero_dest.write_bytes(SENTINEL)
    zexp, zrep = verify_no_source_contact(
        harness, z, "zero-export", ["export", z.doc.name, "--cached", "--format", "csv", "--out", str(zero_dest)])
    check("M zero-row verified export succeeds with header-only independent CSV",
          proc.returncode == 0 and zexp.returncode == 0 and zero_dest.read_bytes() == expected_csv_bytes(PLAIN_KEYS, []),
          {"rc": zexp.returncode, "bytes": zero_dest.read_bytes()[:200], "err": zexp.stderr[:300]})

    # Same-count in-place row mutation is refused without fallback or destination replacement.
    f = Fixture(mad, work, "M-mutate")
    clean_cache(f)
    proc, report = run_writer_refresh(harness, f, "mut-write")
    receipt, errors = verify_publication(f, "M-mutate", expected_parameterized=False, expect_nodes=[])
    row_path = f.cache / receipt["rowFile"]
    con = sqlite3.connect(str(row_path))
    table = con.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").fetchone()[0]
    con.execute(f'UPDATE "{table}" SET "k0" = "alphX" WHERE "k1" = 1'.replace('"k0"', '"placeholder"') if False else
                'SELECT 1')
    con.close()
    # Use physical column names from the map.
    map_plist = plistlib.loads((f.cache / receipt["columnMapFile"]).read_bytes())
    label_physical = next(p for p in map_plist["columnKeys"]
                          if map_plist["columns"][p]["identifier"] == '"ledger0"."label"')
    id_physical = next(p for p in map_plist["columnKeys"]
                       if map_plist["columns"][p]["identifier"] == '"ledger0"."entry_id"')
    row_len_before = row_path.stat().st_size
    con = sqlite3.connect(str(row_path))
    con.execute(f'UPDATE "{table}" SET "{label_physical}" = ? WHERE "{id_physical}" = 1', ("alphX",))
    con.commit()
    con.close()
    same_length = row_path.stat().st_size == row_len_before
    sentinel = f.case / "mut.csv"
    sentinel.write_bytes(SENTINEL)
    m_proc, m_report = run_reader_cli(harness, f, ["result", f.doc.name, "--json"], tag="mut-read")
    m_payload = d3b.run_json(m_proc)
    open_err = ((m_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
    m_exp, _ = run_reader_cli(harness, f, ["export", f.doc.name, "--cached", "--format", "csv", "--out", str(sentinel)], tag="mut-export")
    check("M same-count changed row value refuses content verification without rows, fallback or destination change",
          same_length and m_proc.returncode != 0 and m_payload.get("ok") is False and "rows" not in m_payload
          and open_err.get("category") == "content_digest_mismatch"
          and "row_file" in str(open_err.get("reason", ""))
          and m_exp.returncode != 0 and sentinel.read_bytes() == SENTINEL,
          {"sameLength": same_length, "rc": m_proc.returncode, "payload": m_payload,
           "openError": open_err, "exportRc": m_exp.returncode,
           "sentinel": sentinel.read_bytes()[:80]})

    # Missing row file, truncated row file and malformed/mismatched maps.
    for variant in ("missing_row", "truncated_row", "corrupt_map", "malformed_receipt", "duplicate_key"):
        vf = Fixture(mad, work, "M-" + variant)
        clean_cache(vf)
        vproc, vreport = run_writer_refresh(harness, vf, variant + "-write")
        vreceipt, verrors = verify_publication(vf, variant, expected_parameterized=False, expect_nodes=[])
        if verrors or vproc.returncode != 0:
            check(f"M mutation control {variant} writer publish", False, {"errors": verrors, "rc": vproc.returncode})
            continue
        if variant == "missing_row":
            (vf.cache / vreceipt["rowFile"]).unlink()
        elif variant == "truncated_row":
            rp = vf.cache / vreceipt["rowFile"]
            data = rp.read_bytes()
            rp.write_bytes(data[:max(1, len(data) // 2)])
        elif variant == "corrupt_map":
            mp = vf.cache / vreceipt["columnMapFile"]
            mp.write_bytes(b"not a plist")
        elif variant == "malformed_receipt":
            rp = vf.cache / "generation.json"
            d = json.loads(rp.read_text(encoding="utf-8"))
            d["publishedAt"] = "2026-01-01T00:00:00Z"
            rp.write_bytes(canonical_json(d).encode("utf-8") + b"\n")  # digest not recomputed
        elif variant == "duplicate_key":
            rp = vf.cache / "generation.json"
            raw = rp.read_text(encoding="utf-8")
            raw = raw.replace('{"columnMapFile"', '{"version":3,"columnMapFile"', 1)
            rp.write_bytes(raw.encode("utf-8"))
        sent = vf.case / "dest.csv"
        sent.write_bytes(SENTINEL)
        vp, vrep = run_reader_cli(harness, vf, ["result", vf.doc.name, "--json"], tag=variant + "-read")
        vpay = d3b.run_json(vp)
        vexp, _ = run_reader_cli(harness, vf, ["export", vf.doc.name, "--cached", "--format", "csv", "--out", str(sent)], tag=variant + "-exp")
        verr = ((vrep.get("openAttempts") or [{}])[0] or {}).get("error") or {}
        check(f"M {variant} refuses verified consumption and preserves destination",
              vp.returncode != 0 and vpay.get("ok") is False and "rows" not in vpay
              and vexp.returncode != 0 and sent.read_bytes() == SENTINEL
              and verr.get("category") in ("content_digest_mismatch", "inconsistent_metadata",
                                           "malformed_receipt", "structural_damage"),
              {"rc": vp.returncode, "payload": vpay, "error": verr, "exportRc": vexp.returncode})

    # Composed: missing required node (valid metadata digest recomputed) and swapped map files.
    c = Fixture(mad, work, "M-composed-node", composed=True)
    clean_cache(c)
    cproc, creport = run_writer_refresh(harness, c, "comp-node-write")
    creceipt, cerrors = verify_publication(c, "M-composed-node", expected_parameterized=False)
    node_ids = sorted((creceipt.get("nodes") or {}).keys(), key=int)
    if cproc.returncode == 0 and node_ids and not cerrors:
        mutated = json.loads(json.dumps(creceipt))
        removed_id = node_ids[0]
        del mutated["nodes"][removed_id]
        bytes_m, _ = receipt_with_digest(mutated)
        (c.cache / "generation.json").write_bytes(bytes_m)
        check("M missing-node mutation keeps an independently valid metadata digest",
              not canonical_checks(c.cache / "generation.json"), canonical_checks(c.cache / "generation.json"))
        m_proc, m_report = run_reader_cli(harness, c, ["result", c.doc.name, "--json"], tag="missing-node-read")
        m_payload = d3b.run_json(m_proc)
        m_err = ((m_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
        check("M missing required node refuses as incomplete publication (no fallback or rows)",
              m_proc.returncode != 0 and m_payload.get("ok") is False and "rows" not in m_payload
              and m_err.get("category") == "incomplete_publication"
              and m_err.get("reason") == "missing_required_nodes",
              {"rc": m_proc.returncode, "payload": m_payload, "error": m_err})
    else:
        check("M missing-node fixture setup", False, {"rc": cproc.returncode, "errors": cerrors})

    s = Fixture(mad, work, "M-map-swap", composed=True)
    clean_cache(s)
    sproc, sreport = run_writer_refresh(harness, s, "swap-write")
    sreceipt, serrors = verify_publication(s, "M-map-swap", expected_parameterized=False)
    snodes = sorted((sreceipt.get("nodes") or {}).keys(), key=int)
    if sproc.returncode == 0 and snodes and not serrors:
        node_map = s.cache / sreceipt["nodes"][snodes[0]]["columnMapFile"]
        root_map = s.cache / sreceipt["columnMapFile"]
        node_map.write_bytes(root_map.read_bytes())
        sw_proc, sw_report = run_reader_cli(harness, s, ["result", s.doc.name, "--json"], tag="swap-read")
        sw_pay = d3b.run_json(sw_proc)
        sw_err = ((sw_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
        swapped_file_errors = receipt_entry_files_match(s.cache, sreceipt)
        check("M swapped retained map between entries refuses without fallback",
              sw_proc.returncode != 0 and sw_pay.get("ok") is False and "rows" not in sw_pay
              and sw_err.get("category") in ("content_digest_mismatch", "inconsistent_metadata")
              and bool(swapped_file_errors),
              {"rc": sw_proc.returncode, "payload": sw_pay, "error": sw_err,
               "independentFileErrors": swapped_file_errors})
    else:
        check("M map-swap fixture setup", False, {"rc": sproc.returncode, "errors": serrors})

    # Stripped modern markers fail closed; shipping v1/v2 reader never falls back to legacy rows.
    st = Fixture(mad, work, "M-stripped")
    clean_cache(st)
    sproc, sreport = run_writer_refresh(harness, st, "stripped-write")
    streceipt, ster = verify_publication(st, "M-stripped", expected_parameterized=False)
    if sproc.returncode == 0 and not ster:
        (st.cache / "generation.json").unlink()
        i_proc, i_rep = inspect_cache(harness, st, "stripped-inspect")
        check("M inspection classifies retained modern maps without a receipt as invalid modern, never legacy",
              i_proc.returncode == 0 and (i_rep.get("inspection") or {}).get("state") == "invalid_modern",
              i_rep)
        sent = st.case / "stripped.csv"
        sent.write_bytes(SENTINEL)
        ship_res = mad.run(["result", st.doc.name, "--json"], st.case, st.home)
        ship_exp = mad.run(["export", st.doc.name, "--cached", "--format", "csv", "--out", str(sent)], st.case, st.home)
        ship_payload = d3b.run_json(ship_res)
        check("M stripped receipt without markers removed refuses shipping read/export without legacy fallback",
              ship_res.returncode != 0 and ship_payload.get("ok") is False and "rows" not in ship_payload
              and ship_exp.returncode != 0 and sent.read_bytes() == SENTINEL,
              {"rc": ship_res.returncode, "payload": ship_payload, "exportRc": ship_exp.returncode})
    else:
        check("M stripped fixture setup", False, {"errors": ster})

    st2 = Fixture(mad, work, "M-stripped2")
    clean_cache(st2)
    sp2, _ = run_writer_refresh(harness, st2, "stripped2-write")
    st2receipt, st2err = verify_publication(st2, "M-stripped2", expected_parameterized=False)
    if sp2.returncode == 0 and not st2err:
        (st2.cache / "generation.json").unlink()
        (st2.cache / "publication-format.json").unlink()
        stable_map(st2).unlink()
        sent = st2.case / "stripped2.csv"
        sent.write_bytes(SENTINEL)
        ship_res = mad.run(["result", st2.doc.name, "--json"], st2.case, st2.home)
        ship_payload = d3b.run_json(ship_res)
        ship_exp = mad.run(["export", st2.doc.name, "--cached", "--format", "csv", "--out", str(sent)], st2.case, st2.home)
        check("M retained modern generation map alone still refuses legacy fallback",
              ship_res.returncode != 0 and ship_payload.get("ok") is False and "rows" not in ship_payload
              and ship_exp.returncode != 0 and sent.read_bytes() == SENTINEL,
              {"rc": ship_res.returncode, "payload": ship_payload})
    else:
        check("M stripped2 fixture setup", False, {"errors": st2err})


# ---------------------------------------------------------------------------
# P: production isolation
# ---------------------------------------------------------------------------

def section_production_isolation(mad: d3b.Mad, harness: Harness, work: Path):
    # Shipping v1/v2 refresh and reopen remain unchanged.
    f = Fixture(mad, work, "P-v1v2")
    version = json.loads((f.cache / "generation.json").read_text(encoding="utf-8")).get("version")
    result = mad.run(["result", f.doc.name, "--json"], f.case, f.home)
    payload = d3b.run_json(result)
    second = mad.run(["refresh", f.doc.name, "--json"], f.case, f.home)
    second_version = json.loads((f.cache / "generation.json").read_text(encoding="utf-8")).get("version")
    check("P shipping mad keeps writing and reading v1/v2 publications",
          version in (1, 2) and second_version in (1, 2) and result.returncode == 0
          and payload.get("ok") is True and payload.get("rows") == expected_plain_machine_rows(ROWS)
          and second.returncode == 0,
          {"version": version, "second": second_version, "rc": result.returncode, "payload": payload})

    # Shipping v3 refusal: unsupported version, no fallback, preserved destination.
    vf = Fixture(mad, work, "P-v3")
    clean_cache(vf)
    wproc, _ = run_writer_refresh(harness, vf, "p-v3-write")
    vreceipt, verrors = verify_publication(vf, "P-v3", expected_parameterized=False)
    if wproc.returncode == 0 and not verrors:
        before = {p.name: sha256_file(p) for p in vf.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
        sent = vf.case / "p-v3.csv"
        sent.write_bytes(SENTINEL)
        rproc = mad.run(["result", vf.doc.name, "--json"], vf.case, vf.home)
        rpay = d3b.run_json(rproc)
        eproc = mad.run(["export", vf.doc.name, "--cached", "--format", "csv", "--out", str(sent), "--json"], vf.case, vf.home)
        epay = d3b.run_json(eproc)
        after = {p.name: sha256_file(p) for p in vf.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
        check("P shipping mad refuses a writer v3 publication without fallback and preserves destination/files",
              rproc.returncode != 0 and rpay.get("ok") is False and "rows" not in rpay
              and (rpay.get("error") or {}).get("code") == "E_GENERATION"
              and eproc.returncode != 0 and epay.get("ok") is False and sent.read_bytes() == SENTINEL
              and before == after,
              {"rc": rproc.returncode, "payload": rpay, "export": epay,
               "changed": sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))})
    else:
        check("P v3 fixture setup", False, {"rc": wproc.returncode, "errors": verrors})

    # No test selector / environment variable turns shipping v3 publication on.
    sf = Fixture(mad, work, "P-no-selector")
    clean_cache(sf)
    env = mad.env(sf.home)
    env.update({
        "MAD_RECEIPT_V3": "1", "MAD_RECEIPT_VERSION": "3", "MAD_PUBLICATION_V3": "1",
        "MAD_WRITER": "receipt-v3", "MAD_TEST_HOOKS": "1", "MAD_V3_WRITER": "1",
    })
    proc = subprocess.run([str(mad.binary), "refresh", sf.doc.name, "--json"], cwd=str(sf.case),
                          env=env, input="", capture_output=True, text=True, timeout=120)
    receipt = json.loads((sf.cache / "generation.json").read_text(encoding="utf-8")) if (sf.cache / "generation.json").exists() else {}
    maps = list(sf.cache.glob("*.mdcache"))
    marked = []
    for mp in maps:
        try:
            pl = plistlib.loads(mp.read_bytes())
            if "madPublication" in pl:
                marked.append(mp.name)
        except Exception:
            pass
    check("P shipping mad ignores every environment selector and keeps emitting v1/v2 without v3 markers",
          proc.returncode == 0 and receipt.get("version") in (1, 2) and not marked
          and "publicationId" not in receipt,
          {"rc": proc.returncode, "version": receipt.get("version"), "marked": marked,
           "stdout": proc.stdout[:300], "stderr": proc.stderr[:300]})
    bad = subprocess.run([str(mad.binary), "refresh", sf.doc.name, "--receipt-v3", "--json"],
                         cwd=str(sf.case), env=mad.env(sf.home), input="",
                         capture_output=True, text=True, timeout=120)
    check("P shipping mad has no receipt-v3 command option",
          bad.returncode != 0 and "receipt-v3" in (bad.stdout + bad.stderr).lower(),
          {"rc": bad.returncode, "out": (bad.stdout + bad.stderr)[:400]})

    # Corrective pass: compile-time test-only writer capability separation.
    shipping_root = mad.binary.parent
    candidate_headers = [
        shipping_root / "Frameworks/MAD.framework/Headers/MADReceiptV3Writer.h",
        shipping_root / "Frameworks/MAD.framework/Headers/MADReceiptV3WriterInternal.h",
        shipping_root / "Frameworks/MAD.framework/Versions/A/Headers/MADReceiptV3Writer.h",
        shipping_root / "Frameworks/MAD.framework/Versions/A/Headers/MADReceiptV3WriterInternal.h",
        shipping_root / "shim/MAD/MADReceiptV3Writer.h",
        shipping_root / "shim/MAD/MADReceiptV3WriterInternal.h",
    ]
    candidate_binaries = [
        shipping_root / "Frameworks/MAD.framework/Versions/A/MAD",
        shipping_root / "Frameworks/MAD.framework/MAD",
        shipping_root / "libmad.a",
        shipping_root / "mad.exe",
    ]
    shipping_bin_bytes = mad.binary.read_bytes()
    harness_bin_bytes = harness.binary.read_bytes()
    shipping_framework_bins = [p for p in candidate_binaries if p.is_file() and p != mad.binary]
    shipping_framework_clean = all(b"MADReceiptV3Writer" not in p.read_bytes() for p in shipping_framework_bins)
    existing_scope = [p for p in candidate_headers if p.parent.exists()]
    headers_absent = all(not p.exists() for p in candidate_headers)
    check("P shipping binary, framework and headers expose no writer symbol or test-only header; hook harness does",
          b"MADReceiptV3Writer" not in shipping_bin_bytes
          and shipping_framework_clean and headers_absent
          and bool(existing_scope)
          and b"MADReceiptV3Writer" in harness_bin_bytes
          and b"MADReceiptV3WriterConfiguration" in harness_bin_bytes,
          {"shippingHasWriter": b"MADReceiptV3Writer" in shipping_bin_bytes,
           "harnessHasWriter": b"MADReceiptV3Writer" in harness_bin_bytes,
           "frameworkClean": shipping_framework_clean, "headersAbsent": headers_absent,
           "headerScope": [str(p) for p in existing_scope],
           "binariesChecked": [str(p) for p in shipping_framework_bins]})

    # A normal framework/header consumer cannot compile or link against the writer API.
    clang_path = shutil.which("clang")
    consumer_proc = None
    consumer_header_proc = None
    consumer_dir = sf.case / "consumer"
    consumer_dir.mkdir(exist_ok=True)
    if clang_path and sys.platform == "darwin" and (shipping_root / "Frameworks/MAD.framework").is_dir():
        header_consumer = consumer_dir / "WriterHeaderConsumer.m"
        header_consumer.write_text("#import <MAD/MADReceiptV3Writer.h>\nint main(void){return 0;}\n", encoding="utf-8")
        consumer_header_proc = subprocess.run(
            [clang_path, "-fsyntax-only", "-fobjc-arc", "-F", str(shipping_root / "Frameworks"),
             "-framework", "Foundation", str(header_consumer)],
            capture_output=True, text=True, timeout=60)
        symbol_consumer = consumer_dir / "WriterSymbolConsumer.m"
        symbol_consumer.write_text(
            "#import <Foundation/Foundation.h>\n"
            "extern void MADReceiptV3WriterAttachTestConfiguration(void);\n"
            "int main(void){ MADReceiptV3WriterAttachTestConfiguration(); return 0; }\n", encoding="utf-8")
        consumer_proc = subprocess.run(
            [clang_path, "-fobjc-arc", "-F", str(shipping_root / "Frameworks"),
             "-framework", "Foundation", "-framework", "MAD", str(symbol_consumer),
             "-o", str(consumer_dir / "WriterSymbolConsumer")],
            capture_output=True, text=True, timeout=60)
    elif clang_path and (shipping_root / "shim").is_dir():
        header_consumer = consumer_dir / "WriterHeaderConsumer.m"
        header_consumer.write_text("#import <MAD/MADReceiptV3Writer.h>\nint main(void){return 0;}\n", encoding="utf-8")
        consumer_header_proc = subprocess.run(
            [clang_path, "-fsyntax-only", "-x", "objective-c", "-I", str(shipping_root / "shim"),
             str(header_consumer)], capture_output=True, text=True, timeout=60)
        if (shipping_root / "libmad.a").is_file():
            # A normal consumer object can reference the API by declaration; the
            # shipping archive must not define it (verified by byte scan above).
            symbol_consumer = consumer_dir / "WriterSymbolConsumer.m"
            symbol_consumer.write_text(
                "extern void MADReceiptV3WriterAttachTestConfiguration(void);\n"
                "int main(void){ MADReceiptV3WriterAttachTestConfiguration(); return 0; }\n", encoding="utf-8")
            consumer_proc = subprocess.run(
                [clang_path, "-fsyntax-only", "-I", str(shipping_root / "shim"), str(symbol_consumer)],
                capture_output=True, text=True, timeout=60)
    if consumer_header_proc is not None:
        check("P normal consumer cannot import the test-only writer header from shipping include roots",
              consumer_header_proc.returncode != 0
              and "MADReceiptV3Writer" in (consumer_header_proc.stderr + consumer_header_proc.stdout),
              {"rc": consumer_header_proc.returncode,
               "out": (consumer_header_proc.stderr + consumer_header_proc.stdout)[:400]})
    else:
        skip("P normal consumer writer header compile check", "clang or shipping include root unavailable")
    if consumer_proc is not None:
        if sys.platform == "darwin":
            condition = (consumer_proc.returncode != 0
                         and "MADReceiptV3WriterAttachTestConfiguration" in
                         (consumer_proc.stderr + consumer_proc.stdout))
            check("P normal framework consumer cannot link the writer attachment entry point", condition,
                  {"rc": consumer_proc.returncode,
                   "out": (consumer_proc.stderr + consumer_proc.stdout)[:500]})
        else:
            # Declaration-only compile succeeds; symbol absence is enforced by the
            # shipping archive/binary scan above and, on Linux, explicit nm scan.
            check("P normal Linux consumer declaration compiles while shipping archive lacks writer symbol",
                  consumer_proc.returncode == 0 and b"MADReceiptV3Writer" not in shipping_bin_bytes
                  and all(b"MADReceiptV3Writer" not in p.read_bytes() for p in shipping_framework_bins),
                  {"rc": consumer_proc.returncode, "out": (consumer_proc.stderr + consumer_proc.stdout)[:300]})
    else:
        skip("P normal consumer writer link check", "clang or shipping library unavailable")

    # Shipping serve refuses a v3 publication without fallback.
    vf_doc_before = sha256_file(vf.doc)
    with subprocess.Popen([str(mad.binary), "serve"], cwd=str(vf.case), env=mad.env(vf.home),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, bufsize=1) as serve_proc:
        serve_proc.stdin.write(json.dumps({"id": 1, "method": "open", "params": {"path": str(vf.doc)}}) + "\n")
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
    check("P shipping serve refuses v3 result requests without fallback or document modification",
          open_obj.get("ok") is True and error_obj.get("ok") is False
          and error_obj.get("error", {}).get("code") == 4
          and "result" not in error_obj and shutdown_obj.get("ok") is True
          and sha256_file(vf.doc) == vf_doc_before,
          {"open": open_obj, "error": error_obj, "shutdown": shutdown_obj})


# ---------------------------------------------------------------------------
# C: concurrent writers and delayed maintenance
# ---------------------------------------------------------------------------

def spawn_writer(harness: Harness, fixture: Fixture, spec: dict, args, tag: str):
    spec_path = fixture.case / f"spec-{tag}.json"
    report_path = fixture.case / f"report-{tag}.json"
    stdout_path = fixture.case / f"stdout-{tag}.log"
    stderr_path = fixture.case / f"stderr-{tag}.log"
    spec_path.write_text(json.dumps(spec), encoding="utf-8")
    stdout_handle = open(stdout_path, "wb")
    stderr_handle = open(stderr_path, "wb")
    proc = subprocess.Popen(
        [str(harness.binary), "--spec", str(spec_path), "--report", str(report_path), "--", *args],
        cwd=str(fixture.case), env=harness.env(fixture.home), stdin=subprocess.DEVNULL,
        stdout=stdout_handle, stderr=stderr_handle)
    return {"proc": proc, "report": report_path, "spec": spec_path, "tag": tag,
            "stdout_path": stdout_path, "stderr_path": stderr_path,
            "stdout_handle": stdout_handle, "stderr_handle": stderr_handle}


def finish_writer(writer, timeout: int = 180):
    proc = writer["proc"]
    timed_out = False
    try:
        proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        proc.kill()
        proc.communicate()
    for key in ("stdout_handle", "stderr_handle"):
        handle = writer.get(key)
        if handle is not None:
            try:
                handle.close()
            except Exception:
                pass
    def _read_log(key):
        path = writer.get(key)
        if path is None or not Path(path).exists():
            return ""
        return Path(path).read_text(encoding="utf-8", errors="replace")
    out = _read_log("stdout_path")
    err = _read_log("stderr_path")
    if timed_out:
        return proc, {"__timeout__": True}, out, err
    report = {}
    if Path(writer["report"]).exists():
        try:
            report = json.loads(Path(writer["report"]).read_text(encoding="utf-8"))
        except Exception:
            report = {}
    return proc, report, out, err


def wait_for_file(path: Path, timeout: float = 30.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if path.exists():
            return True
        time.sleep(0.01)
    return False


def update_source_label(fixture: Fixture, label: str):
    con = sqlite3.connect(str(fixture.source))
    con.execute("UPDATE ledger SET label = ? WHERE entry_id = 1", (label,))
    con.commit()
    con.close()


def update_composed_source(fixture: Fixture, amount: str = "777.00"):
    con = sqlite3.connect(str(fixture.case / "invoices.sqlite3"))
    con.execute("UPDATE amounts SET amount = ? WHERE id = 1", (amount,))
    con.commit()
    con.close()


def receipt_entry_files_match(cache: Path, receipt: dict) -> list[str]:
    """Independent check of every referenced map/row file against receipt integrity."""
    errors = []
    nodes = receipt.get("nodes") or {}
    entries = [("0", receipt)] + [(key, nodes[key]) for key in sorted(nodes.keys(), key=int)]
    for qid, entry in entries:
        gen = entry.get("generation", "")
        integrity = entry.get("integrity") or {}
        row_file = entry.get("rowFile")
        map_file = entry.get("columnMapFile")
        row_path = cache / str(row_file)
        map_path = cache / str(map_file)
        if not row_path.is_file() or not map_path.is_file():
            errors.append(f"entry {qid} missing file")
            continue
        row_bytes = row_path.read_bytes()
        map_bytes = map_path.read_bytes()
        if len(row_bytes) != integrity.get("rowFileBytes") or sha256_bytes(row_bytes) != integrity.get("rowFileSha256"):
            errors.append(f"entry {qid} row digest/size mismatch")
        if len(map_bytes) != integrity.get("columnMapBytes") or sha256_bytes(map_bytes) != integrity.get("columnMapSha256"):
            errors.append(f"entry {qid} map digest/size mismatch")
        try:
            plist = plistlib.loads(map_bytes)
        except Exception as exc:
            errors.append(f"entry {qid} map unreadable: {exc}")
            continue
        marker = plist.get("madPublication") or {}
        if marker.get("publicationId") != receipt.get("publicationId") or \
                marker.get("entryGeneration") != gen or marker.get("queryIdentifier") != qid:
            errors.append(f"entry {qid} map marker mismatch")
    return errors


def all_receipt_generations(receipt: dict) -> list[str]:
    gens = [receipt.get("generation", "")]
    for key in sorted((receipt.get("nodes") or {}).keys(), key=int):
        gens.append((receipt.get("nodes") or {})[key].get("generation", ""))
    return [gen for gen in gens if gen]


def spawn_harness_mode(harness: Harness, fixture: Fixture, spec: dict, tag: str, mode: str):
    spec_path = fixture.case / f"spec-{tag}.json"
    report_path = fixture.case / f"report-{tag}.json"
    stdout_path = fixture.case / f"stdout-{tag}.log"
    stderr_path = fixture.case / f"stderr-{tag}.log"
    spec_path.write_text(json.dumps(spec), encoding="utf-8")
    stdout_handle = open(stdout_path, "wb")
    stderr_handle = open(stderr_path, "wb")
    proc = subprocess.Popen(
        [str(harness.binary), "--spec", str(spec_path), "--report", str(report_path), mode],
        cwd=str(fixture.case), env=harness.env(fixture.home), stdin=subprocess.DEVNULL,
        stdout=stdout_handle, stderr=stderr_handle)
    return {"proc": proc, "report": report_path, "spec": spec_path, "tag": tag,
            "stdout_path": stdout_path, "stderr_path": stderr_path,
            "stdout_handle": stdout_handle, "stderr_handle": stderr_handle}


def rows_with_first_label(label: str):
    rows = list(ROWS)
    first = list(rows[0])
    first[2] = label
    rows[0] = tuple(first)
    return rows


def section_concurrent(mad: d3b.Mad, harness: Harness, work: Path):
    # A pauses during preparation; B commits independently; reader sees B; A refuses supersession.
    f = Fixture(mad, work, "C-supersession")
    clean_cache(f)
    p_proc, p_rep = run_writer_refresh(harness, f, "cs-base")
    base_receipt, base_errs = verify_publication(f, "C-base", expected_parameterized=False, expect_nodes=[])
    ready = f.case / "readyA"
    go = f.case / "goA"
    writer_a = {**WRITER_A, "interlocks": [
        {"stage": "preparation_before_digest", "after": 1, "action": "touch_file", "file": str(ready)},
        {"stage": "preparation_before_digest", "after": 1, "action": "wait_file", "file": str(go), "timeout": 60},
    ]}
    wa = spawn_writer(harness, f, writer_spec(f.doc, writer_a), ["refresh", f.doc.name, "--json"], "cs-A")
    started = wait_for_file(ready, 30)
    check("C writer A pauses in outside-lock preparation with base publication P",
          started and p_proc.returncode == 0 and not base_errs and (f.cache / "generation.json").is_file()
          and json.loads((f.cache / "generation.json").read_text(encoding="utf-8"))["publicationId"] == base_receipt["publicationId"],
          {"started": started, "errors": base_errs})
    update_source_label(f, "RACE_B")
    p_b, rep_b = run_writer_refresh(harness, f, "cs-B")
    res_b = first_writer_result(rep_b)
    receipt_b, errs_b = verify_publication(f, "C-B", expected_parameterized=False, expect_nodes=[], allow_pending=True)
    check("C writer B commits a distinct publication while A is paused outside the lock",
          p_b.returncode == 0 and res_b.get("outcome") == "committed" and not errs_b
          and receipt_b.get("publicationId") != base_receipt.get("publicationId")
          and res_b.get("previousPublicationId") == base_receipt.get("publicationId"),
          {"rc": p_b.returncode, "result": res_b, "errors": errs_b})
    a_alive_before = wa["proc"].poll() is None
    r_proc, _ = verify_no_source_contact(
        harness, f, "cs-read-during-prep", ["result", f.doc.name, "--json"])
    r_pay = d3b.run_json(r_proc)
    a_alive_after = wa["proc"].poll() is None
    check("C independent verified selection reads B while A is still preparing",
          a_alive_before and a_alive_after and r_proc.returncode == 0 and r_pay.get("ok") is True
          and r_pay.get("rows") == expected_plain_machine_rows(rows_with_first_label("RACE_B"))
          and r_pay.get("generation") == receipt_b.get("generation"),
          {"aliveBefore": a_alive_before, "aliveAfter": a_alive_after,
           "rc": r_proc.returncode, "payload": r_pay})
    go.write_text("go", encoding="utf-8")
    proc_a, rep_a, out_a, err_a = finish_writer(wa)
    res_a = first_writer_result(rep_a)
    capture_a = (rep_a.get("captureRecords") or [{}])[-1]
    check("C resumed writer A refuses supersession before replacement",
          proc_a.returncode != 0 and res_a.get("outcome") == "failed_before_commit"
          and res_a.get("committed") is False and not res_a.get("possiblyCommitted")
          and (res_a.get("error") or {}).get("reason") == "superseded_publication"
          and (res_a.get("error") or {}).get("stage") == "revalidate_base",
          {"rc": proc_a.returncode, "result": res_a, "stderr": err_a[:300]})
    receipt_after = json.loads((f.cache / "generation.json").read_text(encoding="utf-8"))
    candidate_a = capture_a.get("rootGeneration") or res_a.get("generation") or ""
    stale_candidate = [name for name in (f"{candidate_a}.maddb", f"{candidate_a}.mdcache", f".mad-stage-{candidate_a}")
                       if candidate_a and (f.cache / name).exists()]
    stable_plist = plistlib.loads(stable_map(f).read_bytes())
    check("C B survives A's refusal; A candidate staging and lease are cleaned; B auxiliary state stays authoritative",
          receipt_after.get("publicationId") == receipt_b.get("publicationId")
          and stable_plist.get("madPublication", {}).get("publicationId") == receipt_b.get("publicationId")
          and not stale_candidate
          and not any(p.name.startswith(".mad-receipt-") or p.name.startswith(".mad-stable-") for p in f.cache.iterdir()),
          {"receipt": receipt_after.get("publicationId"), "stable": stable_plist.get("madPublication"),
           "stale": stale_candidate})
    b_read, _ = run_reader_cli(harness, f, ["result", f.doc.name, "--json"], tag="cs-read-after")
    b_pay = d3b.run_json(b_read)
    check("C B remains consumable after A's refused attempt",
          b_read.returncode == 0 and b_pay.get("rows") == expected_plain_machine_rows(rows_with_first_label("RACE_B"))
          and b_pay.get("generation") == receipt_b.get("generation"),
          {"rc": b_read.returncode, "payload": b_pay})

    # Base absent variant: a writer that saw no publication refuses when B creates one.
    f0 = Fixture(mad, work, "C-absent-base")
    clean_cache(f0)
    ready0 = f0.case / "readyA0"
    go0 = f0.case / "goA0"
    writer_a0 = {**WRITER_A, "interlocks": [
        {"stage": "preparation_before_digest", "after": 1, "action": "touch_file", "file": str(ready0)},
        {"stage": "preparation_before_digest", "after": 1, "action": "wait_file", "file": str(go0), "timeout": 60},
    ]}
    wa0 = spawn_writer(harness, f0, writer_spec(f0.doc, writer_a0), ["refresh", f0.doc.name, "--json"], "c0-A")
    started0 = wait_for_file(ready0, 30)
    p_b0, rep_b0 = run_writer_refresh(harness, f0, "c0-B")
    res_b0 = first_writer_result(rep_b0)
    receipt_b0, errs_b0 = verify_publication(f0, "C0-B", expected_parameterized=False, expect_nodes=[], allow_pending=True)
    go0.write_text("go", encoding="utf-8")
    proc_a0, rep_a0, out_a0, err_a0 = finish_writer(wa0)
    res_a0 = first_writer_result(rep_a0)
    receipt_a0 = json.loads((f0.cache / "generation.json").read_text(encoding="utf-8"))
    check("C writer started from an absent base refuses when another writer commits first",
          started0 and p_b0.returncode == 0 and res_b0.get("outcome") == "committed" and not errs_b0
          and proc_a0.returncode != 0 and res_a0.get("outcome") == "failed_before_commit"
          and (res_a0.get("error") or {}).get("reason") == "newer_publication"
          and receipt_a0.get("publicationId") == receipt_b0.get("publicationId"),
          {"started": started0, "a": res_a0, "b": res_b0, "receipt": receipt_a0.get("publicationId")})

    # Delayed maintenance for A must abandon auxiliary writes after B commits.
    dm = Fixture(mad, work, "C-delayed-maintenance")
    clean_cache(dm)
    readyM = dm.case / "readyM"
    goM = dm.case / "goM"
    writer_m = {**WRITER_A, "interlocks": [
        {"stage": "maintenance_before_lock", "after": 1, "action": "touch_file", "file": str(readyM)},
        {"stage": "maintenance_before_lock", "after": 1, "action": "wait_file", "file": str(goM), "timeout": 60},
    ]}
    wm = spawn_writer(harness, dm, writer_spec(dm.doc, writer_m), ["refresh", dm.doc.name, "--json"], "dm-A")
    paused = wait_for_file(readyM, 30)
    receipt_a = json.loads((dm.cache / "generation.json").read_text(encoding="utf-8")) if (dm.cache / "generation.json").exists() else {}
    check("C writer A commits publication A and pauses before auxiliary maintenance",
          paused and receipt_a.get("version") == 3
          and (dm.cache / "generation.json").exists(),
          {"paused": paused, "receipt": receipt_a.get("publicationId")})
    update_source_label(dm, "MAINT_B")
    p_bm, rep_bm = run_writer_refresh(harness, dm, "dm-B")
    res_bm = first_writer_result(rep_bm)
    receipt_bm, errs_bm = verify_publication(dm, "DM-B", expected_parameterized=False, expect_nodes=[], allow_pending=True)
    check("C writer B commits after A and installs B auxiliary state",
          p_bm.returncode == 0 and res_bm.get("outcome") == "committed" and not errs_bm
          and receipt_bm.get("publicationId") != receipt_a.get("publicationId")
          and res_bm.get("previousPublicationId") == receipt_a.get("publicationId"),
          {"rc": p_bm.returncode, "result": res_bm, "errors": errs_bm})
    goM.write_text("go", encoding="utf-8")
    proc_am, rep_am, out_am, err_am = finish_writer(wm)
    res_am = first_writer_result(rep_am)
    receipt_final = json.loads((dm.cache / "generation.json").read_text(encoding="utf-8"))
    stable_final = plistlib.loads(stable_map(dm).read_bytes())
    b_row = dm.cache / f"{receipt_bm.get('generation')}.maddb"
    b_map = dm.cache / f"{receipt_bm.get('generation')}.mdcache"
    check("C delayed maintenance for A is abandoned after B commits and cannot overwrite B's auxiliary state",
          proc_am.returncode == 0 and res_am.get("outcome") == "committed"
          and "maintenance_superseded" in (res_am.get("maintenanceWarnings") or [])
          and res_am.get("maintenancePending") is True
          and receipt_final.get("publicationId") == receipt_bm.get("publicationId")
          and stable_final.get("madPublication", {}).get("publicationId") == receipt_bm.get("publicationId")
          and b_row.is_file() and b_map.is_file()
          and not any(p.name.startswith(".mad-stable-") or p.name.startswith(".mad-stage-") for p in dm.cache.iterdir()),
          {"rc": proc_am.returncode, "result": res_am, "receipt": receipt_final.get("publicationId"),
           "stable": stable_final.get("madPublication")})
    m_read, _ = run_reader_cli(harness, dm, ["result", dm.doc.name, "--json"], tag="dm-read")
    m_pay = d3b.run_json(m_read)
    check("C B publication remains verified for readers after A's delayed maintenance",
          m_read.returncode == 0 and m_pay.get("rows") == expected_plain_machine_rows(rows_with_first_label("MAINT_B"))
          and m_pay.get("generation") == receipt_bm.get("generation"),
          {"rc": m_read.returncode, "payload": m_pay})

    # Live A inspection after B wins: root, nodes, manifest, state, callbacks and pins.
    dml = Fixture(mad, work, "C-delayed-maintenance-live", composed=True)
    clean_cache(dml)
    readyML = dml.case / "readyML"
    goML = dml.case / "goML"
    writer_live = {**WRITER_A, "interlocks": [
        {"stage": "maintenance_before_lock", "after": 1, "action": "touch_file", "file": str(readyML)},
        {"stage": "maintenance_before_lock", "after": 1, "action": "wait_file", "file": str(goML), "timeout": 60},
    ]}
    wl = spawn_writer(harness, dml, writer_spec(dml.doc, writer_live), ["refresh", dml.doc.name, "--json"], "dml-A")
    paused_l = wait_for_file(readyML, 30)
    receipt_al = json.loads((dml.cache / "generation.json").read_text(encoding="utf-8")) \
        if (dml.cache / "generation.json").exists() else {}
    update_composed_source(dml, "654.00")
    p_bl, rep_bl = run_writer_refresh(harness, dml, "dml-B")
    res_bl = first_writer_result(rep_bl)
    receipt_bl, errs_bl = verify_publication(dml, "DML-B", expected_parameterized=False, allow_pending=True)
    goML.write_text("go", encoding="utf-8")
    proc_al, rep_al, out_al, err_al = finish_writer(wl)
    res_al = first_writer_result(rep_al)
    receipt_final_l = json.loads((dml.cache / "generation.json").read_text(encoding="utf-8"))
    stable_final_l = plistlib.loads(stable_map(dml).read_bytes())
    _, verify_live_l = verify_publication(dml, "DML-after", expected_parameterized=False)
    live_records = rep_al.get("attachedDocuments") or []
    live = live_records[-1] if live_records else {}
    live_nodes = live.get("nodes") or {}
    a_nodes = receipt_al.get("nodes") or {}
    a_node_gens = {k: v.get("generation") for k, v in a_nodes.items()}
    a_gens_live = all_receipt_generations(receipt_al)
    a_files_live = all((dml.cache / f"{gen}.{ext}").is_file() for gen in a_gens_live for ext in ("maddb", "mdcache"))
    manifest_l = live.get("manifest") or {}
    pin_gens_l = set(live.get("pinMarkerGenerations") or [])
    observers_l = rep_al.get("commitObserverEvents") or []
    validators_l = rep_al.get("commitValidatorEvents") or []
    cold_l, _ = run_reader_cli(harness, dml, ["result", dml.doc.name, "--json"], tag="dml-cold-read")
    cold_pay_l = d3b.run_json(cold_l)
    node_qid_l = str(dml.query_ids_by_name.get("invoice_rates") or "")
    cold_node_l, _ = run_reader_cli(harness, dml, ["result", dml.doc.name, "--query", node_qid_l, "--json"],
                                    tag="dml-cold-node")
    cold_node_pay_l = d3b.run_json(cold_node_l)
    live_conditions = {
        "paused": paused_l, "rc": proc_al.returncode == 0,
        "committed": res_al.get("outcome") == "committed" and res_al.get("committed") is True,
        "maintenance_superseded": "maintenance_superseded" in (res_al.get("maintenanceWarnings") or []),
        "b": p_bl.returncode == 0 and res_bl.get("outcome") == "committed" and not errs_bl,
        "pubdiff": receipt_bl.get("publicationId") != receipt_al.get("publicationId"),
        "prev": res_bl.get("previousPublicationId") == receipt_al.get("publicationId"),
        "final": receipt_final_l.get("publicationId") == receipt_bl.get("publicationId"),
        "stable": stable_final_l.get("madPublication", {}).get("publicationId") == receipt_bl.get("publicationId"),
        "verify": not verify_live_l,
        "root": live.get("rootGeneration") == receipt_al.get("generation")
                and live.get("rootRowCount") == receipt_al.get("rowCount")
                and live.get("rootRowFile") == receipt_al.get("rowFile")
                and live.get("rootMapFile") == receipt_al.get("columnMapFile"),
        "nodes": sorted(live_nodes.keys(), key=int) == sorted(a_node_gens.keys(), key=int)
                 and all(live_nodes[k].get("generation") == a_node_gens[k] and
                         live_nodes[k].get("rowCount") == a_nodes[k].get("rowCount") and
                         live_nodes[k].get("rowFile") == a_nodes[k].get("rowFile") and
                         live_nodes[k].get("mapFile") == a_nodes[k].get("columnMapFile")
                         for k in a_node_gens),
        "manifest": manifest_l.get("publicationId") == receipt_al.get("publicationId")
                    and manifest_l.get("generation") == receipt_al.get("generation")
                    and sorted((manifest_l.get("nodes") or {}).keys(), key=int) == sorted(a_nodes.keys(), key=int),
        "state": live.get("publicationLoadState") == "verified" and live.get("publicationLoadError") is None,
        "pins": live.get("rootPinGeneration") == receipt_al.get("generation")
                and set(a_gens_live).issubset(pin_gens_l),
        "observers": bool(observers_l) and observers_l[-1].get("rootGeneration") == receipt_al.get("generation"),
        "validators": bool(validators_l) and bool(validators_l[-1].get("definitionFingerprint")),
        "aFiles": a_files_live,
        "cold": cold_l.returncode == 0 and cold_pay_l.get("ok") is True
                and cold_pay_l.get("generation") == receipt_bl.get("generation")
                and cold_pay_l.get("rows") == [[1, "654.00", "2.00", 5], [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]],
        "coldNode": cold_node_l.returncode == 0 and cold_node_pay_l.get("ok") is True
                    and cold_node_pay_l.get("generation") == receipt_bl["nodes"][node_qid_l]["generation"]
                    and cold_node_pay_l.get("rows") == [[1, "654.00", "2.00"], [2, "250.00", "3.00"], [3, "50.00", "4.00"]],
    }
    check("C live A keeps coherent root, nodes, manifest, verified state, callbacks and pins after B wins",
          all(live_conditions.values()),
          {"failed": [k for k, v in live_conditions.items() if not v],
           "conditions": live_conditions, "nodeQid": node_qid_l,
           "cold": cold_pay_l, "coldNode": cold_node_pay_l,
           "live": {k: live.get(k) for k in ("rootGeneration", "rootRowCount", "rootRowFile", "rootMapFile",
                                              "publicationLoadState", "rootPinGeneration")},
           "aReceipt": {k: receipt_al.get(k) for k in ("publicationId", "generation", "rowCount", "rowFile", "columnMapFile")}})

    # Open verified reader pins previous A across a competing publication and prune.
    pr = Fixture(mad, work, "C-open-reader")
    clean_cache(pr)
    proc_p, rep_p = run_writer_refresh(harness, pr, "pr-base")
    receipt_p, errs_p = verify_publication(pr, "C-reader-A", expected_parameterized=False, expect_nodes=[])
    reader_spec_obj = reader_spec(pr.doc)
    with ServeHarness(harness, pr.case, pr.home, reader_spec_obj, "pr-serve") as serve:
        opened = serve.request("open", {"path": str(pr.doc)})
        handle = (opened.get("result") or {}).get("handle")
        before = serve.request("node-result", {"handle": handle, "summary": True})
        before_full = serve.request("node-result", {"handle": handle})
        update_source_label(pr, "PIN_B")
        p_bp, rep_bp = run_writer_refresh(harness, pr, "pr-B")
        res_bp = first_writer_result(rep_bp)
        receipt_bp, errs_bp = verify_publication(pr, "C-reader-B", expected_parameterized=False, expect_nodes=[])
        after = serve.request("node-result", {"handle": handle, "summary": True})
        after_full = serve.request("node-result", {"handle": handle})
    a_rows = (before.get("result") or {}).get("rows") or []
    b_expected = expected_plain_machine_rows(rows_with_first_label("PIN_B"))
    check("C retained verified reader keeps A while a competing publication B commits and prunes",
          proc_p.returncode == 0 and not errs_p and p_bp.returncode == 0 and res_bp.get("outcome") == "committed"
          and not errs_bp and opened.get("ok") is True
          and before.get("ok") is True and before_full.get("ok") is True
          and after.get("ok") is True and after_full.get("ok") is True
          and (after.get("result") or {}).get("generation") == receipt_p.get("generation")
          and (after_full.get("result") or {}).get("rows") == (before_full.get("result") or {}).get("rows")
          and (after_full.get("result") or {}).get("rows") != b_expected
          and (pr.cache / f"{receipt_p.get('generation')}.maddb").is_file()
          and (pr.cache / f"{receipt_p.get('generation')}.mdcache").is_file(),
          {"before": before, "after": after, "beforeFull": len((before_full.get("result") or {}).get("rows") or []),
           "afterFull": len((after_full.get("result") or {}).get("rows") or []), "b": res_bp})


# ---------------------------------------------------------------------------
# F: failure, cancellation and recovery
# ---------------------------------------------------------------------------

def make_base(mad: d3b.Mad, harness: Harness, work: Path, name: str):
    f = Fixture(mad, work, name)
    clean_cache(f)
    proc, report = run_writer_refresh(harness, f, name + "-base")
    receipt, errors = verify_publication(f, name, expected_parameterized=False, expect_nodes=[])
    base_bytes = (f.cache / "generation.json").read_bytes() if (f.cache / "generation.json").exists() else b""
    return f, proc, report, receipt, errors, base_bytes


def section_failure_cancellation(mad: d3b.Mad, harness: Harness, work: Path):
    f, proc, report, base_receipt, base_errors, base_bytes = make_base(mad, harness, work, "F-base")
    check("F base publication for failure controls", proc.returncode == 0 and not base_errors,
          {"rc": proc.returncode, "errors": base_errors})

    stages = [
        "preparation_begin", "finalize_row_before_close", "finalize_row_after_sync",
        "map_write_before", "map_write_after", "digest_row", "digest_map",
        "receipt_prepare", "finalize_before_timestamp", "finalize_after_metadata",
        "receipt_write_temp", "receipt_sync_temp", "receipt_rename",
    ]
    ok_stages = True
    stage_details = {}
    for index, stage in enumerate(stages):
        tag = f"f-before-{index}"
        fp, frep = run_writer_refresh(harness, f, tag, writer={
            **WRITER_A, "faults": [{"stage": stage, "reason": "injected_" + stage}]})
        res = first_writer_result(frep)
        receipt_bytes_now = (f.cache / "generation.json").read_bytes()
        _, verr = verify_publication(f, tag, expected_parameterized=False, expect_nodes=[])
        cand = res.get("generation") or ""
        leftovers = [n for n in [f"{cand}.maddb", f"{cand}.mdcache", f".mad-stage-{cand}"]
                     if cand and (f.cache / n).exists()]
        temps = [p.name for p in f.cache.iterdir()
                 if p.name.startswith(".mad-receipt-") or p.name.startswith(".mad-stable-")]
        good = (fp.returncode != 0 and res.get("outcome") == "failed_before_commit"
                and res.get("committed") is False and not res.get("possiblyCommitted")
                and (res.get("error") or {}).get("stage") == stage
                and (res.get("error") or {}).get("reason") == "injected_" + stage
                and receipt_bytes_now == base_bytes and not verr and not leftovers and not temps)
        if not good:
            ok_stages = False
            stage_details[stage] = {"rc": fp.returncode, "result": res, "verr": verr,
                                    "leftovers": leftovers, "temps": temps,
                                    "sameReceipt": receipt_bytes_now == base_bytes}
    check(f"F fault injection at every pre-commit boundary preserves publication A and cleans staging ({len(stages)} stages)",
          ok_stages, stage_details)
    r_proc, _ = run_reader_cli(harness, f, ["result", f.doc.name, "--json"], tag="f-base-read")
    r_pay = d3b.run_json(r_proc)
    check("F publication A remains consumable after all pre-commit failures",
          r_proc.returncode == 0 and r_pay.get("rows") == expected_plain_machine_rows(ROWS)
          and r_pay.get("generation") == base_receipt.get("generation"),
          {"rc": r_proc.returncode, "payload": r_pay})

    # Lock acquisition timeout: hold the shared lock while the paused writer resumes
    # to its commit critical section (pins are already acquired before preparation).
    if fcntl is not None:
        lf = Fixture(mad, work, "F-lock-timeout")
        clean_cache(lf)
        lbase_proc, lbase_rep = run_writer_refresh(harness, lf, "lt-base")
        lreceipt, lerrs = verify_publication(lf, "F-lock-timeout", expected_parameterized=False, expect_nodes=[])
        lbase = (lf.cache / "generation.json").read_bytes()
        readyL = lf.case / "readyL"
        goL = lf.case / "goL"
        writer_l = {**WRITER_A, "lockTimeout": 0.3, "interlocks": [
            {"stage": "preparation_before_digest", "after": 1, "action": "touch_file", "file": str(readyL)},
            {"stage": "preparation_before_digest", "after": 1, "action": "wait_file", "file": str(goL), "timeout": 60},
        ]}
        lw = spawn_writer(harness, lf, writer_spec(lf.doc, writer_l), ["refresh", lf.doc.name, "--json"], "lt-A")
        lstarted = wait_for_file(readyL, 30)
        lock_file = open(lf.cache / ".publication.lock", "a+")
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        try:
            goL.write_text("go", encoding="utf-8")
            lp_proc, lrep, outL, errL = finish_writer(lw)
            lres = first_writer_result(lrep)
        finally:
            fcntl.flock(lock_file, fcntl.LOCK_UN)
            lock_file.close()
        check("F lock timeout refuses before commit, preserves A and reports lock_timeout",
              lstarted and lbase_proc.returncode == 0 and not lerrs
              and lp_proc.returncode != 0 and lres.get("outcome") == "failed_before_commit"
              and lres.get("committed") is False and not lres.get("possiblyCommitted")
              and (lres.get("error") or {}).get("reason") == "lock_timeout"
              and (lres.get("error") or {}).get("stage") == "lock_wait"
              and (lf.cache / "generation.json").read_bytes() == lbase
              and lres.get("lockWaitSeconds", 0) >= 0.2,
              {"started": lstarted, "rc": lp_proc.returncode, "result": lres, "err": errL[:300]})
    else:
        skip("F lock timeout", "fcntl unavailable on this platform")

    # Unconfirmed durability after replacement for both file and directory sync failures.
    for sync_stage, expected_reason in (("receipt_fsync_file_after_rename", "file_sync_failed"),
                                         ("receipt_fsync_dir_after_rename", "directory_sync_failed")):
        uf, uproc, urep, ureceipt, uerrs, _ = make_base(mad, harness, work, "F-" + sync_stage)
        update_source_label(uf, "UNCONF_" + sync_stage)
        ufp, ufrep = run_writer_refresh(harness, uf, "unconf-" + sync_stage, writer={
            **WRITER_A, "faults": [{"stage": sync_stage, "reason": "injected_" + sync_stage}]})
        ures = first_writer_result(ufrep)
        visible_path = uf.cache / "generation.json"
        vis_receipt = json.loads(visible_path.read_text(encoding="utf-8")) if visible_path.exists() else {}
        new_canonical = canonical_checks(visible_path)
        new_errs = []
        if vis_receipt.get("version") != 3:
            new_errs.append("visible receipt is not v3")
        if not UUID4_RE.match(str(vis_receipt.get("publicationId", ""))):
            new_errs.append("visible publicationId invalid")
        new_gen = vis_receipt.get("generation", "")
        new_receipt_files_errors = receipt_entry_files_match(uf.cache, vis_receipt)
        new_files_ok = not new_receipt_files_errors
        old_files_ok = (uf.cache / f"{ureceipt['generation']}.maddb").is_file() and \
            (uf.cache / f"{ureceipt['generation']}.mdcache").is_file()
        lease_exists = (uf.cache / f".mad-stage-{new_gen}").exists()
        stable_marker = plistlib.loads(stable_map(uf).read_bytes()).get("madPublication", {})
        rproc_u, rrep_u = run_reader_cli(harness, uf, ["result", uf.doc.name, "--json"], tag="unconf-read-" + sync_stage)
        rpay_u = d3b.run_json(rproc_u)
        check(f"F {expected_reason}: caller reports unconfirmed possibly-committed; new receipt is visible and not rolled back",
              ufp.returncode != 0 and ures.get("outcome") == "unconfirmed_possibly_committed"
              and ures.get("possiblyCommitted") is True and ures.get("committed") is False
              and (ures.get("error") or {}).get("possiblyCommitted") is True
              and (ures.get("error") or {}).get("reason") == expected_reason
              and not new_canonical and not new_errs and new_files_ok and old_files_ok and lease_exists
              and stable_marker.get("publicationId") == ureceipt.get("publicationId")
              and vis_receipt.get("publicationId") == ures.get("publicationId")
              and vis_receipt.get("publicationId") != ureceipt.get("publicationId")
              and rproc_u.returncode == 0
              and rpay_u.get("rows") == expected_plain_machine_rows(rows_with_first_label("UNCONF_" + sync_stage))
              and rpay_u.get("generation") == new_gen,
              {"rc": ufp.returncode, "result": ures, "canonical": new_canonical, "newErr": new_errs,
               "newFiles": new_files_ok, "newFileErrors": new_receipt_files_errors,
               "oldFiles": old_files_ok, "lease": lease_exists,
               "stable": stable_marker, "reader": rpay_u})
        rcp, rcrep = recover_cache(harness, uf, "unconf-recover-" + sync_stage, doc=uf.doc)
        rec_insp = rcrep.get("inspection") or {}
        rec_errs = verify_publication(uf, "unconf-recovered-" + sync_stage, expected_parameterized=False, expect_nodes=[])[1]
        after_lease = (uf.cache / f".mad-stage-{new_gen}").exists()
        after_stable = plistlib.loads(stable_map(uf).read_bytes()).get("madPublication", {})
        rproc_u2, _ = run_reader_cli(harness, uf, ["result", uf.doc.name, "--json"], tag="unconf-read2-" + sync_stage)
        rpay_u2 = d3b.run_json(rproc_u2)
        check(f"F {expected_reason}: restart reconciliation confirms visible B, reconciles auxiliary state and never rolls back",
              rcp.returncode == 0 and rcrep.get("ok") is True and rcrep.get("reconciled") is True
              and rcrep.get("warnings") == [] and rec_insp.get("state") == "valid_v3"
              and rec_insp.get("publicationId") == vis_receipt.get("publicationId")
              and not rec_errs and not after_lease
              and after_stable.get("publicationId") == vis_receipt.get("publicationId")
              and rproc_u2.returncode == 0
              and rpay_u2.get("rows") == expected_plain_machine_rows(rows_with_first_label("UNCONF_" + sync_stage)),
              {"recover": rcrep, "errors": rec_errs, "lease": after_lease, "stable": after_stable,
               "reader": rpay_u2})

    # Cancellation during preparation (before digest) and before receipt replacement.
    for cancel_stage in ("digest_row_before", "receipt_before_rename"):
        cf, coproc, crep, creceipt, cerrs, cbase = make_base(mad, harness, work, "F-cancel-" + cancel_stage)
        cp, creport = run_writer_refresh(harness, cf, "cancel-" + cancel_stage, writer={
            **WRITER_A, "interlocks": [{"stage": cancel_stage, "after": 1, "action": "cancel"}]})
        cres = first_writer_result(creport)
        cbytes = (cf.cache / "generation.json").read_bytes()
        _, cverr = verify_publication(cf, "F-cancel-" + cancel_stage, expected_parameterized=False, expect_nodes=[])
        check(f"F cancellation at {cancel_stage} fails before commit, preserves A and cleans staging",
              cp.returncode != 0 and cres.get("outcome") == "failed_before_commit"
              and cres.get("cancelled") is True and cres.get("committed") is False
              and (cres.get("error") or {}).get("reason") == "cancelled"
              and cbytes == cbase and not cverr,
              {"rc": cp.returncode, "result": cres, "errors": cverr})

    # Cancellation after receipt replacement is unconfirmed, never "nothing published".
    cf, _, _, creceipt, _, _ = make_base(mad, harness, work, "F-cancel-after")
    update_source_label(cf, "CANCEL_AFTER")
    cp, creport = run_writer_refresh(harness, cf, "cancel-after", writer={
        **WRITER_A, "interlocks": [{"stage": "receipt_rename_after_before_fsync", "after": 1, "action": "cancel"}]})
    cres = first_writer_result(creport)
    vis = json.loads((cf.cache / "generation.json").read_text(encoding="utf-8"))
    rcp, rcrep = recover_cache(harness, cf, "cancel-after-recover", doc=cf.doc)
    rpay = d3b.run_json(run_reader_cli(harness, cf, ["result", cf.doc.name, "--json"], tag="cancel-after-read")[0])
    check("F cancellation after replacement reports unconfirmed possibly-committed and recovery confirms visible B",
          cp.returncode != 0 and cres.get("outcome") == "unconfirmed_possibly_committed"
          and cres.get("possiblyCommitted") is True and cres.get("cancelled") is True
          and (cres.get("error") or {}).get("reason") == "cancelled_after_replacement"
          and vis.get("publicationId") == cres.get("publicationId")
          and vis.get("publicationId") != creceipt.get("publicationId")
          and rcp.returncode == 0 and rcrep.get("reconciled") is True
          and (rcrep.get("inspection") or {}).get("publicationId") == vis.get("publicationId")
          and rpay.get("rows") == expected_plain_machine_rows(rows_with_first_label("CANCEL_AFTER")),
          {"rc": cp.returncode, "result": cres, "visible": vis.get("publicationId"), "recover": rcrep,
           "reader": rpay})

    # Representative process interruption before and after receipt rename.
    kf, kproc, krep, kreceipt, kerrs, kbase = make_base(mad, harness, work, "F-crash-before")
    kw = spawn_writer(harness, kf, writer_spec(kf.doc, {**WRITER_A, "interlocks": [
        {"stage": "receipt_before_rename", "after": 1, "action": "kill_self"}]}),
        ["refresh", kf.doc.name, "--json"], "crash-before")
    kp, krep_out, kout, kerr = finish_writer(kw)
    candidate_leases = [p.name for p in kf.cache.iterdir() if p.name.startswith(".mad-stage-")]
    candidate_gens = [n[len(".mad-stage-"):] for n in candidate_leases]
    candidate_files = [n for gen in candidate_gens for n in (f"{gen}.maddb", f"{gen}.mdcache")
                       if (kf.cache / n).exists()]
    rcp, rcrep = recover_cache(harness, kf, "crash-before-recover", doc=kf.doc)
    leftover_after = [p.name for p in kf.cache.iterdir()
                      if p.name.startswith(".mad-stage-") or p.name.startswith(".mad-receipt-")
                      or p.name.startswith(".mad-stable-")
                      or any(p.name == n for n in candidate_files)]
    kread = d3b.run_json(run_reader_cli(harness, kf, ["result", kf.doc.name, "--json"], tag="crash-before-read")[0])
    check("F process interruption before receipt rename leaves A authoritative; restart removes orphan candidate only",
          kp.returncode != 0 and kp.returncode not in (0, 1, 2, 3, 4)
          and (kf.cache / "generation.json").read_bytes() == kbase
          and bool(candidate_leases) and bool(candidate_files)
          and rcp.returncode == 0 and rcrep.get("reconciled") is True
          and (rcrep.get("inspection") or {}).get("publicationId") == kreceipt.get("publicationId")
          and not leftover_after
          and kread.get("rows") == expected_plain_machine_rows(ROWS)
          and kread.get("generation") == kreceipt.get("generation"),
          {"rc": kp.returncode, "leases": candidate_leases, "files": candidate_files,
           "recover": rcrep, "leftover": leftover_after, "reader": kread})

    af, aproc, arep, areceipt, aerrs, _ = make_base(mad, harness, work, "F-crash-after")
    update_source_label(af, "CRASH_AFTER")
    aw = spawn_writer(harness, af, writer_spec(af.doc, {**WRITER_A, "interlocks": [
        {"stage": "receipt_rename_after_before_fsync", "after": 1, "action": "kill_self"}]}),
        ["refresh", af.doc.name, "--json"], "crash-after")
    ap, arep_out, aout, aerr = finish_writer(aw)
    vis_after = json.loads((af.cache / "generation.json").read_text(encoding="utf-8")) \
        if (af.cache / "generation.json").exists() else {}
    new_gen_after = vis_after.get("generation", "")
    lease_after = (af.cache / f".mad-stage-{new_gen_after}").exists()
    acp, acrep = recover_cache(harness, af, "crash-after-recover", doc=af.doc)
    aread = d3b.run_json(run_reader_cli(harness, af, ["result", af.doc.name, "--json"], tag="crash-after-read")[0])
    check("F process interruption after receipt rename keeps visible B; restart reconciles without rollback",
          ap.returncode != 0 and ap.returncode not in (0, 1, 2, 3, 4)
          and vis_after.get("version") == 3 and vis_after.get("publicationId") != areceipt.get("publicationId")
          and not canonical_checks(af.cache / "generation.json") and lease_after
          and acp.returncode == 0 and acrep.get("reconciled") is True
          and (acrep.get("inspection") or {}).get("publicationId") == vis_after.get("publicationId")
          and not (af.cache / f".mad-stage-{new_gen_after}").exists()
          and aread.get("rows") == expected_plain_machine_rows(rows_with_first_label("CRASH_AFTER"))
          and aread.get("generation") == new_gen_after,
          {"rc": ap.returncode, "visible": vis_after.get("publicationId"), "lease": lease_after,
           "recover": acrep, "reader": aread})

    # Real revalidation failures: staged file identity changed and staging lease lost.
    for action, expected_stage, expected_reasons in (
            ("mutate_candidate_row", "revalidate_files",
             ("staged_file_identity_changed", "staged_file_metadata_changed", "staged_file_size_changed")),
            ("delete_candidate_lease", "revalidate_leases", ("staging_lease_lost",))):
        vf, vproc, vrep, vreceipt, verrs, vbase = make_base(mad, harness, work, "F-" + action)
        vp, vreport = run_writer_refresh(harness, vf, action, writer={
            **WRITER_A, "interlocks": [{"stage": "preparation_complete", "after": 1, "action": action}]})
        vres = first_writer_result(vreport)
        _, vpost = verify_publication(vf, "F-" + action, expected_parameterized=False, expect_nodes=[])
        vread = d3b.run_json(run_reader_cli(harness, vf, ["result", vf.doc.name, "--json"], tag=action + "-read")[0])
        check(f"F {action} revalidation refuses before commit and preserves A",
              vp.returncode != 0 and vres.get("outcome") == "failed_before_commit"
              and (vres.get("error") or {}).get("stage") == expected_stage
              and (vres.get("error") or {}).get("reason") in expected_reasons
              and (vf.cache / "generation.json").read_bytes() == vbase and not vpost
              and vread.get("rows") == expected_plain_machine_rows(ROWS)
              and vread.get("generation") == vreceipt.get("generation"),
              {"rc": vp.returncode, "result": vres, "verify": vpost})

    # Precondition revalidation fault boundaries.
    reval_stages = ["revalidate_base", "revalidate_leases", "revalidate_files",
                    "revalidate_definition", "revalidate_context", "revalidate_parameters"]
    ok_reval = True
    reval_detail = {}
    for stage in reval_stages:
        rp, rrep = run_writer_refresh(harness, f, "reval-" + stage, writer={
            **WRITER_A, "faults": [{"stage": stage, "reason": "injected_" + stage}]})
        res = first_writer_result(rrep)
        _, verr = verify_publication(f, "reval-" + stage, expected_parameterized=False, expect_nodes=[])
        good = (rp.returncode != 0 and res.get("outcome") == "failed_before_commit"
                and (res.get("error") or {}).get("stage") == stage
                and (res.get("error") or {}).get("reason") == "injected_" + stage
                and (f.cache / "generation.json").read_bytes() == base_bytes and not verr)
        if not good:
            ok_reval = False
            reval_detail[stage] = {"rc": rp.returncode, "result": res, "verify": verr}
    check("F precondition revalidation fault injection refuses before commit and preserves A",
          ok_reval, reval_detail)

    # Post-commit maintenance failures report committed success with warnings; never rollback.
    for maintenance_stage, warning_token in (
            ("maintenance_stable_map", "stable_map_write_failed"),
            ("maintenance_format_marker", "format_marker_write_failed"),
            ("maintenance_telemetry", "telemetry_write_failed"),
            ("maintenance_prune", "prune_failed")):
        mf, mproc, mrep, mreceipt, merrs, mbase = make_base(mad, harness, work, "F-m-" + maintenance_stage)
        update_source_label(mf, "MAINT_" + maintenance_stage)
        mp, mreport = run_writer_refresh(harness, mf, maintenance_stage, writer={
            **WRITER_A, "faults": [{"stage": maintenance_stage, "reason": "injected_" + maintenance_stage}]})
        mres = first_writer_result(mreport)
        stable_expected_current = maintenance_stage != "maintenance_stable_map"
        mreceipt2, mverify = verify_publication(
            mf, maintenance_stage, expected_parameterized=False, expect_nodes=[],
            expect_stable_publication=stable_expected_current)
        mread_proc, _ = run_reader_cli(harness, mf, ["result", mf.doc.name, "--json"], tag=maintenance_stage + "-read")
        mread = d3b.run_json(mread_proc)
        stable_now = plistlib.loads(stable_map(mf).read_bytes()).get("madPublication", {}) \
            if stable_map(mf).is_file() else {}
        a_file_present = (mf.cache / f"{mreceipt.get('generation')}.maddb").is_file()
        extra_ok = True
        if maintenance_stage == "maintenance_stable_map":
            extra_ok = stable_now.get("publicationId") == mreceipt.get("publicationId")  # old A kept
        if maintenance_stage == "maintenance_prune":
            extra_ok = extra_ok and a_file_present
        check(f"F {maintenance_stage} failure reports committed success with {warning_token}, never rollback",
              mp.returncode == 0 and mres.get("outcome") == "committed" and mres.get("committed") is True
              and mres.get("maintenancePending") is True and warning_token in (mres.get("maintenanceWarnings") or [])
              and mres.get("error") is None and not mverify
              and mreceipt2.get("publicationId") == mres.get("publicationId")
              and mread_proc.returncode == 0
              and mread.get("rows") == expected_plain_machine_rows(rows_with_first_label("MAINT_" + maintenance_stage))
              and extra_ok,
              {"rc": mp.returncode, "result": mres, "verify": mverify, "stable": stable_now,
               "reader": mread})
        if maintenance_stage == "maintenance_stable_map":
            rp, rrep = recover_cache(harness, mf, "m-stable-recover", doc=mf.doc)
            _, rverr = verify_publication(mf, "m-stable-recovered", expected_parameterized=False, expect_nodes=[])
            stable_after = plistlib.loads(stable_map(mf).read_bytes()).get("madPublication", {})
            check("F stale auxiliary stable map after maintenance failure is reconciled from the receipt on restart",
                  rp.returncode == 0 and rrep.get("reconciled") is True
                  and stable_after.get("publicationId") == mreceipt2.get("publicationId") and not rverr,
                  {"recover": rrep, "stable": stable_after, "verify": rverr})

    # Cancellation arriving after the confirmed commit is late and ignored: B is reported committed.
    lf, lproc, lrep, lreceipt, lerrs, _ = make_base(mad, harness, work, "F-late-cancel")
    update_source_label(lf, "LATE_CANCEL")
    lp, lreport = run_writer_refresh(harness, lf, "late-cancel", writer={
        **WRITER_A, "interlocks": [{"stage": "maintenance_before_lock", "after": 1, "action": "cancel"}]})
    lres = first_writer_result(lreport)
    lread = d3b.run_json(run_reader_cli(harness, lf, ["result", lf.doc.name, "--json"], tag="late-cancel-read")[0])
    check("F cancellation arriving after the confirmed commit reports B committed accurately",
          lp.returncode == 0 and lres.get("outcome") == "committed" and lres.get("committed") is True
          and lres.get("possiblyCommitted") is False and lres.get("maintenanceWarnings") == []
          and lread.get("rows") == expected_plain_machine_rows(rows_with_first_label("LATE_CANCEL"))
          and lread.get("generation") == lres.get("generation"),
          {"rc": lp.returncode, "result": lres, "reader": lread})

    # --- Corrective pass: recovery revalidation, active leases, temp cleanup ---
    def start_paused_recovery(fixture, tag, ready_path, go_path, previous_path=None):
        spec = {
            "cacheDirectory": str(fixture.cache),
            "stableMapURL": str(stable_map(fixture)),
            "recoveryInterlocks": [
                {"stage": "recovery_before_lock", "after": 1, "action": "touch_file", "file": str(ready_path)},
                {"stage": "recovery_before_lock", "after": 1, "action": "wait_file", "file": str(go_path), "timeout": 60},
            ],
        }
        if previous_path is not None:
            spec["previousManifestPath"] = str(previous_path)
        return spawn_harness_mode(harness, fixture, spec, tag, "--receipt-v3-recover")

    # Recovery prepared from receipt A; B commits while recovery waits; recovery revalidates and reconciles B.
    rr = Fixture(mad, work, "F-recovery-race-A", composed=True)
    clean_cache(rr)
    ra_proc, ra_rep = run_writer_refresh(harness, rr, "rec-A-base")
    rec_a, rec_a_errs = verify_publication(rr, "rec-A", expected_parameterized=False)
    a_prev = rr.case / "A-receipt.json"
    a_prev.write_bytes((rr.cache / "generation.json").read_bytes())
    a_gens = all_receipt_generations(rec_a)
    a_files = {gen: {ext: (rr.cache / f"{gen}.{ext}").read_bytes() for ext in ("maddb", "mdcache")} for gen in a_gens}
    update_composed_source(rr, "999.00")
    readyR = rr.case / "readyRecA"
    goR = rr.case / "goRecA"
    rec_writer = start_paused_recovery(rr, "rec-race-A", readyR, goR, previous_path=a_prev)
    rec_paused = wait_for_file(readyR, 30)
    rb_proc, rb_rep = run_writer_refresh(harness, rr, "rec-race-B")
    rb_res = first_writer_result(rb_rep)
    rec_b, rec_b_errs = verify_publication(rr, "rec-B", expected_parameterized=False, allow_pending=True)
    pins_after_b = [p.name for p in rr.cache.iterdir() if p.name.startswith(".mad-serve-pin-")]
    goR.write_text("go", encoding="utf-8")
    rrp, rrrep, rro, rre = finish_writer(rec_writer)
    rec_b_after, rec_b_after_errs = verify_publication(rr, "rec-B-after", expected_parameterized=False)
    rec_reader, _ = run_reader_cli(harness, rr, ["result", rr.doc.name, "--json"], tag="rec-race-read-B")
    rec_pay = d3b.run_json(rec_reader)
    expected_b_root = [[1, "999.00", "2.00", 5], [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]]
    node_qid = str(rr.query_ids_by_name.get("invoice_rates") or "")
    node_reader, _ = run_reader_cli(harness, rr, ["result", rr.doc.name, "--query", node_qid, "--json"], tag="rec-race-read-node")
    node_pay = d3b.run_json(node_reader)
    expected_b_node = [[1, "999.00", "2.00"], [2, "250.00", "3.00"], [3, "50.00", "4.00"]]
    a_survived = all((rr.cache / f"{gen}.{ext}").is_file() and (rr.cache / f"{gen}.{ext}").read_bytes() == data
                     for gen in a_files for ext, data in a_files[gen].items())
    check("F recovery paused before lock revalidates after concurrent B, reconciles B and preserves both generations",
          rec_paused and ra_proc.returncode == 0 and not rec_a_errs and not rec_a_errs
          and rb_proc.returncode == 0 and rb_res.get("outcome") == "committed" and not rec_b_errs
          and rb_res.get("previousPublicationId") == rec_a.get("publicationId")
          and not pins_after_b
          and rrp.returncode == 0 and rrrep.get("ok") is True and rrrep.get("reconciled") is True
          and rrrep.get("warnings") == []
          and (rrrep.get("inspection") or {}).get("publicationId") == rec_b.get("publicationId")
          and rec_b_after.get("publicationId") == rec_b.get("publicationId") and not rec_b_after_errs
          and rec_b.get("generation") != rec_a.get("generation")
          and (rec_b.get("nodes") or {}).get(node_qid, {}).get("generation") !=
              (rec_a.get("nodes") or {}).get(node_qid, {}).get("generation")
          and a_survived
          and rec_reader.returncode == 0 and rec_pay.get("ok") is True
          and rec_pay.get("rows") == expected_b_root and rec_pay.get("rowCount") == 3
          and rec_pay.get("generation") == rec_b.get("generation")
          and node_reader.returncode == 0 and node_pay.get("ok") is True
          and node_pay.get("rows") == expected_b_node and node_pay.get("generation") == rec_b["nodes"][node_qid]["generation"],
          {"paused": rec_paused, "recover": rrrep, "b": rb_res, "pins": pins_after_b,
           "aSurvived": a_survived, "reader": rec_pay, "node": node_pay})
    stable_before = stable_map(rr).read_bytes()
    receipt_before = (rr.cache / "generation.json").read_bytes()
    rrp2, rrrep2 = recover_cache(harness, rr, "rec-idempotent", doc=rr.doc,
                                 extra={"previousManifestPath": str(a_prev)})
    rec_idem_errs = verify_publication(rr, "rec-idempotent", expected_parameterized=False)[1]
    check("F repeated recovery after B is idempotent and leaves B receipt, stable map and marker intact",
          rrp2.returncode == 0 and rrrep2.get("reconciled") is True and rrrep2.get("warnings") == []
          and (rrrep2.get("inspection") or {}).get("publicationId") == rec_b.get("publicationId")
          and (rr.cache / "generation.json").read_bytes() == receipt_before
          and stable_map(rr).read_bytes() == stable_before and not rec_idem_errs
          and a_survived,
          {"recover": rrrep2, "errors": rec_idem_errs})

    # Recovery prepared from absence; B commits while recovery waits; recovery adopts B without pruning it.
    r0 = Fixture(mad, work, "F-recovery-race-absent", composed=True)
    clean_cache(r0)
    update_composed_source(r0, "888.00")
    ready0 = r0.case / "readyRec0"
    go0 = r0.case / "goRec0"
    rec0_writer = start_paused_recovery(r0, "rec-race-absent", ready0, go0)
    rec0_paused = wait_for_file(ready0, 30)
    r0b_proc, r0b_rep = run_writer_refresh(harness, r0, "rec-absent-B")
    r0b_res = first_writer_result(r0b_rep)
    rec0_b, rec0_b_errs = verify_publication(r0, "rec-absent-B", expected_parameterized=False)
    pins_after_b0 = [p.name for p in r0.cache.iterdir() if p.name.startswith(".mad-serve-pin-")]
    go0.write_text("go", encoding="utf-8")
    r0p, r0rep, r0o, r0e = finish_writer(rec0_writer)
    rec0_after, rec0_after_errs = verify_publication(r0, "rec-absent-after", expected_parameterized=False)
    r0_read, _ = run_reader_cli(harness, r0, ["result", r0.doc.name, "--json"], tag="rec-absent-read")
    r0_pay = d3b.run_json(r0_read)
    r0_node_qid = str(r0.query_ids_by_name.get("invoice_rates") or "")
    r0_node_read, _ = run_reader_cli(harness, r0, ["result", r0.doc.name, "--query", r0_node_qid, "--json"], tag="rec-absent-node")
    r0_node_pay = d3b.run_json(r0_node_read)
    check("F recovery paused from absence adopts concurrent B with root and node data and leaves all files intact",
          rec0_paused and r0b_proc.returncode == 0 and r0b_res.get("outcome") == "committed" and not rec0_b_errs
          and not pins_after_b0
          and r0p.returncode == 0 and r0rep.get("ok") is True and r0rep.get("reconciled") is True
          and r0rep.get("warnings") == []
          and (r0rep.get("inspection") or {}).get("publicationId") == rec0_b.get("publicationId")
          and rec0_after.get("publicationId") == rec0_b.get("publicationId") and not rec0_after_errs
          and r0_read.returncode == 0 and r0_pay.get("ok") is True
          and r0_pay.get("rows") == [[1, "888.00", "2.00", 5], [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]]
          and r0_pay.get("generation") == rec0_b.get("generation")
          and r0_node_read.returncode == 0 and r0_node_pay.get("ok") is True
          and r0_node_pay.get("rows") == [[1, "888.00", "2.00"], [2, "250.00", "3.00"], [3, "50.00", "4.00"]]
          and r0_node_pay.get("generation") == rec0_b["nodes"][r0_node_qid]["generation"],
          {"paused": rec0_paused, "recover": r0rep, "b": r0b_res, "reader": r0_pay, "node": r0_node_pay})
    r0_p2, r0_rep2 = recover_cache(harness, r0, "rec-absent-idem", doc=r0.doc)
    r0_idem_errs = verify_publication(r0, "rec-absent-idem", expected_parameterized=False)[1]
    check("F repeated recovery after absent-race B is idempotent",
          r0_p2.returncode == 0 and r0_rep2.get("reconciled") is True and r0_rep2.get("warnings") == []
          and (r0_rep2.get("inspection") or {}).get("publicationId") == rec0_b.get("publicationId")
          and not r0_idem_errs,
          {"recover": r0_rep2, "errors": r0_idem_errs})

    # Paused active same-process stage: recovery must preserve its lease/files and the writer must finish.
    asf = Fixture(mad, work, "F-recovery-active-stage", composed=True)
    clean_cache(asf)
    readyAS = asf.case / "readyAS"
    goAS = asf.case / "goAS"
    active_writer = {**WRITER_A, "stableMapURL": str(stable_map(asf)), "interlocks": [
        {"stage": "preparation_before_digest", "after": 1, "action": "touch_file", "file": str(readyAS)},
        {"stage": "preparation_before_digest", "after": 1, "action": "wait_file", "file": str(goAS), "timeout": 60},
        {"stage": "preparation_before_digest", "after": 1, "action": "run_recovery"},
    ]}
    asw = spawn_writer(harness, asf, writer_spec(asf.doc, active_writer), ["refresh", asf.doc.name, "--json"], "active-stage-rec")
    as_paused = wait_for_file(readyAS, 30)
    leases_paused = [p.name for p in asf.cache.iterdir() if p.name.startswith(".mad-stage-")]
    files_paused = [p.name for p in asf.cache.iterdir() if p.name.endswith(".maddb") or p.name.endswith(".mdcache")]
    goAS.write_text("go", encoding="utf-8")
    asp, asrep, aso, ase = finish_writer(asw)
    asres = first_writer_result(asrep)
    as_rec, as_errs = verify_publication(asf, "F-active-stage", expected_parameterized=False)
    as_events = [e for e in (asrep.get("interlockEvents") or [])
                 if e.get("kind") == "writer" and e.get("action") == "run_recovery"]
    as_read_proc, _ = run_reader_cli(harness, asf, ["result", asf.doc.name, "--json"], tag="active-stage-read")
    as_read = d3b.run_json(as_read_proc)
    check("F recovery during an active same-process stage preserves its lease and files, and the writer commits",
          as_paused and bool(leases_paused) and bool(files_paused)
          and asp.returncode == 0 and asres.get("outcome") == "committed" and not as_errs
          and len(as_events) == 1
          and as_events[0].get("recoveryOK") is True and as_events[0].get("reconciled") is True
          and as_events[0].get("activeLeaseBefore") is True and as_events[0].get("activeLeaseAfter") is True
          and as_events[0].get("activeFilesAfter") is True
          and (as_events[0].get("recoveryInspectionState") == "absent")
          and not any(p.name.startswith(".mad-stage-") or p.name.startswith(".mad-receipt-") or
                      p.name.startswith(".mad-stable-") for p in asf.cache.iterdir())
          and as_read_proc.returncode == 0 and as_read.get("rows") == [[1, "100.00", "2.00", 5], [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]],
          {"paused": as_paused, "leases": leases_paused, "files": files_paused, "rc": asp.returncode,
           "result": asres, "events": as_events, "errors": as_errs, "read": as_read})

    # Exact temporary-file form: two hyphenated UUIDs plus decimal PID in stable temporaries.
    tcf, tcproc, tcrep, tcreceipt, tcerrs, tcbase = make_base(mad, harness, work, "F-temp-cleanup")
    live_pid = os.getpid()
    dead_child = subprocess.Popen([sys.executable, "-c", "pass"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    dead_child.wait(timeout=30)
    dead_pid = dead_child.pid
    pub1, pub2, nonce1, nonce2 = (str(uuid.uuid4()) for _ in range(4))
    live_stable = f".mad-stable-{pub1}-{live_pid}-{nonce1}.tmp"
    dead_stable = f".mad-stable-{pub2}-{dead_pid}-{nonce2}.tmp"
    live_receipt = f".mad-receipt-{pub1}-{live_pid}.tmp"
    dead_receipt = f".mad-receipt-{pub2}-{dead_pid}.tmp"
    malformed_stable = f".mad-stable-{pub1}-{live_pid}-not-a-uuid.tmp"
    for temp_name in (live_stable, dead_stable, live_receipt, dead_receipt, malformed_stable):
        (tcf.cache / temp_name).write_bytes(b"temp fixture")
    tcp, tcreport = recover_cache(harness, tcf, "temp-cleanup", doc=tcf.doc)
    _, tcverr = verify_publication(tcf, "temp-cleanup", expected_parameterized=False, allow_pending=True)
    check("F recovery temp cleanup parses two-UUID stable names: live owners preserved, dead owners removed",
          tcp.returncode == 0 and tcreport.get("reconciled") is True
          and (tcf.cache / live_stable).is_file() and (tcf.cache / live_receipt).is_file()
          and (tcf.cache / malformed_stable).is_file()
          and not (tcf.cache / dead_stable).exists() and not (tcf.cache / dead_receipt).exists()
          and not tcverr,
          {"rc": tcp.returncode, "recover": tcreport, "live": live_pid, "dead": dead_pid,
           "remaining": sorted(p.name for p in tcf.cache.iterdir() if p.name.endswith(".tmp")),
           "errors": tcverr})

    # Missing referenced data: recovery refuses mutating auxiliary state and no verified result is claimed.
    for missing_kind in ("row", "node_map"):
        mrf = Fixture(mad, work, "F-rec-missing-" + missing_kind, composed=True)
        clean_cache(mrf)
        mp_proc, mp_rep = run_writer_refresh(harness, mrf, "missing-" + missing_kind)
        mreceipt, mrerrs = verify_publication(mrf, "missing-" + missing_kind, expected_parameterized=False)
        mnode_qid = sorted((mreceipt.get("nodes") or {}).keys(), key=int)[0] if (mreceipt.get("nodes") or {}) else ""
        if missing_kind == "row":
            missing_name = mreceipt.get("rowFile", "")
        else:
            missing_name = (mreceipt.get("nodes") or {}).get(mnode_qid, {}).get("columnMapFile", "")
        if mp_proc.returncode == 0 and not mrerrs and missing_name:
            (mrf.cache / missing_name).unlink()
            receipt_before_missing = (mrf.cache / "generation.json").read_bytes()
            stable_before_missing = stable_map(mrf).read_bytes() if stable_map(mrf).is_file() else b""
            marker_before_missing = (mrf.cache / "publication-format.json").read_bytes() \
                if (mrf.cache / "publication-format.json").is_file() else b""
            mrp, mrrep = recover_cache(harness, mrf, "missing-recover-" + missing_kind, doc=mrf.doc)
            mread_proc, mread_report = run_reader_cli(harness, mrf, ["result", mrf.doc.name, "--json"], tag="missing-read-" + missing_kind)
            mread_pay = d3b.run_json(mread_proc)
            mread_err = ((mread_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
            check(f"F recovery refuses missing {missing_kind} referenced data without mutation or verified-reader success",
                  mrp.returncode != 0 and mrrep.get("ok") is False
                  and (mrrep.get("error") or {}).get("reason") == "referenced_data_missing"
                  and (mrrep.get("resultError") or {}).get("reason") == "referenced_data_missing"
                  and mrrep.get("reconciled") is False
                  and (mrf.cache / "generation.json").read_bytes() == receipt_before_missing
                  and (stable_map(mrf).read_bytes() if stable_map(mrf).is_file() else b"") == stable_before_missing
                  and ((mrf.cache / "publication-format.json").read_bytes()
                       if (mrf.cache / "publication-format.json").is_file() else b"") == marker_before_missing
                  and mread_proc.returncode != 0 and mread_pay.get("ok") is False and "rows" not in mread_pay
                  and mread_err.get("category") in ("content_digest_mismatch", "structural_damage", "inconsistent_metadata")
                  and not (mread_report.get("handles") or []),
                  {"recoverRc": mrp.returncode, "recover": mrrep, "readerRc": mread_proc.returncode,
                   "reader": mread_pay, "readerError": mread_err})
        else:
            check(f"F missing {missing_kind} fixture setup", False,
                  {"rc": mp_proc.returncode, "errors": mrerrs, "missing": missing_name})

    # --- Corrective pass: uncertain commit classification ---
    unconfirmed_cases = [
        ("visible-replace-readback-fail",
         [{"stage": "receipt_rename_visible_failure", "reason": "injected_visible_failure"},
          {"stage": "receipt_readback", "reason": "injected_readback_failure"}],
         "rename_readback_failed"),
        ("visible-candidate",
         [{"stage": "receipt_rename_visible_failure", "reason": "injected_visible_failure"}],
         "rename_ambiguous"),
    ]
    for case_label, faults, expected_reason in unconfirmed_cases:
        uf, uproc, _, ureceipt, uerrs, ubase = make_base(mad, harness, work, "F-uncert-" + case_label)
        update_source_label(uf, "UNCERT_" + case_label)
        prev_uf = uf.case / "previous-receipt.json"
        prev_uf.write_bytes((uf.cache / "generation.json").read_bytes())
        up, ureport = run_writer_refresh(harness, uf, case_label, writer={
            **WRITER_A, "faults": faults})
        ures = first_writer_result(ureport)
        visible_bytes = (uf.cache / "generation.json").read_bytes()
        vis_receipt = json.loads(visible_bytes.decode("utf-8")) if visible_bytes else {}
        vis_errors = canonical_checks(uf.cache / "generation.json")
        file_errors = receipt_entry_files_match(uf.cache, vis_receipt)
        new_gen = vis_receipt.get("generation", "")
        old_gen = ureceipt.get("generation", "")
        old_files = (uf.cache / f"{old_gen}.maddb").is_file() and (uf.cache / f"{old_gen}.mdcache").is_file()
        new_files = (uf.cache / f"{new_gen}.maddb").is_file() and (uf.cache / f"{new_gen}.mdcache").is_file()
        lease_new = (uf.cache / f".mad-stage-{new_gen}").exists()
        stable_before_rc = plistlib.loads(stable_map(uf).read_bytes()).get("madPublication", {})
        check(f"F {case_label} reports unconfirmed possibly-committed, never success, and preserves A/B files and lease",
              up.returncode != 0 and ures.get("outcome") == "unconfirmed_possibly_committed"
              and ures.get("possiblyCommitted") is True and ures.get("committed") is False
              and ures.get("failedBeforeCommit") is False
              and (ures.get("error") or {}).get("reason") == expected_reason
              and (ures.get("error") or {}).get("stage") == "receipt_rename"
              and (ures.get("error") or {}).get("possiblyCommitted") is True
              and vis_receipt.get("version") == 3 and vis_receipt.get("publicationId") == ures.get("publicationId")
              and vis_receipt.get("publicationId") != ureceipt.get("publicationId")
              and not vis_errors and not file_errors and old_files and new_files and lease_new
              and stable_before_rc.get("publicationId") == ureceipt.get("publicationId"),
              {"rc": up.returncode, "result": ures, "visibleErrors": vis_errors, "fileErrors": file_errors,
               "oldFiles": old_files, "newFiles": new_files, "lease": lease_new,
               "stable": stable_before_rc})
        urp, urreport = recover_cache(harness, uf, "uncert-recover-" + case_label, doc=uf.doc,
                                      extra={"previousManifestPath": str(prev_uf)})
        ureceipt2, urerrors = verify_publication(uf, "uncert-recovery-" + case_label, expected_parameterized=False)
        old_after = (uf.cache / f"{old_gen}.maddb").is_file() and (uf.cache / f"{old_gen}.mdcache").is_file()
        new_after = (uf.cache / f"{new_gen}.maddb").is_file() and (uf.cache / f"{new_gen}.mdcache").is_file()
        ul_proc, _ = run_reader_cli(harness, uf, ["result", uf.doc.name, "--json"], tag="uncert-read-" + case_label)
        ul_pay = d3b.run_json(ul_proc)
        check(f"F {case_label} restart recovery confirms visible B and preserves both generations",
              urp.returncode == 0 and urreport.get("ok") is True and urreport.get("reconciled") is True
              and (urreport.get("inspection") or {}).get("publicationId") == ures.get("publicationId")
              and ureceipt2.get("publicationId") == ures.get("publicationId") and not urerrors
              and old_after and new_after and not (uf.cache / f".mad-stage-{new_gen}").exists()
              and ul_proc.returncode == 0 and ul_pay.get("ok") is True
              and ul_pay.get("rows") == expected_plain_machine_rows(rows_with_first_label("UNCERT_" + case_label))
              and ul_pay.get("generation") == new_gen,
              {"recover": urreport, "errors": urerrors, "old": old_after, "new": new_after,
               "reader": ul_pay})

    # Unexpected readback: visible bytes are neither candidate nor previous -> unconfirmed and fail-closed recovery.
    exf, exproc, _, exreceipt, exerrs, _ = make_base(mad, harness, work, "F-uncert-unexpected")
    unexpected = exf.case / "unexpected-receipt.bin"
    unexpected.write_bytes(b'{"version":3,"unexpected":true}\n')
    exp, exrep = run_writer_refresh(harness, exf, "unexpected-readback", writer={
        **WRITER_A, "faults": [{"stage": "receipt_rename", "action": "replace_receipt_with_file",
                                "file": str(unexpected), "reason": "injected_unexpected"}]})
    exres = first_writer_result(exrep)
    ex_visible = (exf.cache / "generation.json").read_bytes()
    ex_gens = [g for g in [exres.get("generation", "")] if g]
    ex_candidate_files = all((exf.cache / f"{g}.{ext}").is_file() for g in ex_gens for ext in ("maddb", "mdcache"))
    ex_old_files = (exf.cache / f"{exreceipt['generation']}.maddb").is_file() and \
        (exf.cache / f"{exreceipt['generation']}.mdcache").is_file()
    ex_lease = any(p.name.startswith(".mad-stage-") for p in exf.cache.iterdir())
    check("F unexpected readback is unconfirmed, preserves both generations, lease and prepared receipt temp",
          exp.returncode != 0 and exres.get("outcome") == "unconfirmed_possibly_committed"
          and (exres.get("error") or {}).get("reason") == "rename_readback_unexpected"
          and (exres.get("error") or {}).get("stage") == "receipt_rename"
          and ex_visible == unexpected.read_bytes() and ex_old_files and ex_candidate_files and ex_lease
          and any(p.name.startswith(".mad-receipt-") for p in exf.cache.iterdir()),
          {"rc": exp.returncode, "result": exres, "old": ex_old_files, "candidate": ex_candidate_files,
           "lease": ex_lease, "fixtures": sorted(p.name for p in exf.cache.iterdir())})
    ex_before = {p.name: sha256_file(p) for p in exf.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
    exrp, exrrep = recover_cache(harness, exf, "unexpected-recover", doc=exf.doc)
    ex_after = {p.name: sha256_file(p) for p in exf.cache.iterdir() if p.is_file() and p.name != ".publication.lock"}
    ex_reader_proc, ex_reader_rep = run_reader_cli(harness, exf, ["result", exf.doc.name, "--json"], tag="unexpected-read")
    ex_reader_pay = d3b.run_json(ex_reader_proc)
    check("F recovery of unexpected receipt fails closed as invalid modern without mutation or verification claim",
          exrp.returncode != 0 and exrrep.get("ok") is False
          and (exrrep.get("inspection") or {}).get("state") == "invalid_modern"
          and exrrep.get("reconciled") is False
          and ex_before == ex_after
          and ex_reader_proc.returncode != 0 and ex_reader_pay.get("ok") is False and "rows" not in ex_reader_pay,
          {"recover": exrrep, "changed": sorted(k for k in set(ex_before) | set(ex_after)
                                                  if ex_before.get(k) != ex_after.get(k)),
           "reader": ex_reader_pay})

    # Confirmed prior state and confirmed initial absence are genuine noncommits with cleanup.
    cpf, cpproc, _, cpreceipt, cperrs, cpbase = make_base(mad, harness, work, "F-uncert-prior")
    cpp, cprep = run_writer_refresh(harness, cpf, "confirmed-prior", writer={
        **WRITER_A, "faults": [{"stage": "receipt_rename", "reason": "injected_rename_before_replace"}]})
    cpres = first_writer_result(cprep)
    cp_candidate = cpres.get("generation") or ""
    cp_leftovers = [n for n in [f"{cp_candidate}.maddb", f"{cp_candidate}.mdcache", f".mad-stage-{cp_candidate}"]
                    if cp_candidate and (cpf.cache / n).exists()]
    cp_temps = any(p.name.startswith(".mad-receipt-") or p.name.startswith(".mad-stable-") for p in cpf.cache.iterdir())
    check("F confirmed previous readback is failed-before-commit with injected error and full staging cleanup",
          cpp.returncode != 0 and cpres.get("outcome") == "failed_before_commit"
          and cpres.get("committed") is False and cpres.get("possiblyCommitted") is False
          and (cpres.get("error") or {}).get("reason") == "injected_rename_before_replace"
          and (cpres.get("error") or {}).get("stage") == "receipt_rename"
          and (cpf.cache / "generation.json").read_bytes() == cpbase
          and not cp_leftovers and not cp_temps and not cperrs,
          {"rc": cpp.returncode, "result": cpres, "leftovers": cp_leftovers, "temps": cp_temps})

    caf = Fixture(mad, work, "F-uncert-absent")
    clean_cache(caf)
    cap, carep = run_writer_refresh(harness, caf, "confirmed-absent", writer={
        **WRITER_A, "faults": [{"stage": "receipt_rename", "reason": "injected_rename_absent"}]})
    cares = first_writer_result(carep)
    ca_candidate = cares.get("generation") or ""
    ca_files = [p.name for p in caf.cache.iterdir()
                if p.name == f"{ca_candidate}.maddb" or p.name == f"{ca_candidate}.mdcache"
                or p.name.startswith(".mad-stage-") or p.name.startswith(".mad-receipt-")
                or p.name.startswith(".mad-stable-")]
    ca_ok = (cap.returncode != 0 and cares.get("outcome") == "failed_before_commit"
             and cares.get("committed") is False and cares.get("possiblyCommitted") is False
             and (cares.get("error") or {}).get("reason") == "injected_rename_absent"
             and not (caf.cache / "generation.json").exists()
             and not (caf.cache / "publication-format.json").exists() and not ca_files)
    cap2, carep2 = run_writer_refresh(harness, caf, "confirmed-absent-next")
    ca_receipt, ca_errs = verify_publication(caf, "confirmed-absent-next", expected_parameterized=False)
    check("F confirmed initial absence is failed-before-commit with cleanup and a later publication succeeds",
          ca_ok and cap2.returncode == 0 and first_writer_result(carep2).get("outcome") == "committed"
          and not ca_errs and ca_receipt.get("version") == 3,
          {"rc": cap.returncode, "result": cares, "files": ca_files, "next": cap2.returncode,
           "nextErrors": ca_errs})

    gpf, gpproc, _, gpreceipt, gperrs, gpbase = make_base(mad, harness, work, "F-uncert-pre-replace")
    gpp, gprep = run_writer_refresh(harness, gpf, "genuine-pre-replace", writer={
        **WRITER_A, "faults": [{"stage": "receipt_write_temp", "reason": "injected_receipt_write_temp"}]})
    gpres = first_writer_result(gprep)
    gp_candidate = gpres.get("generation") or ""
    gp_leftovers = [n for n in [f"{gp_candidate}.maddb", f"{gp_candidate}.mdcache", f".mad-stage-{gp_candidate}"]
                    if gp_candidate and (gpf.cache / n).exists()]
    gp_temps = any(p.name.startswith(".mad-receipt-") or p.name.startswith(".mad-stable-") for p in gpf.cache.iterdir())
    check("F genuine pre-replacement failure stays failed-before-commit with previous A unchanged and cleanup",
          gpp.returncode != 0 and gpres.get("outcome") == "failed_before_commit"
          and (gpres.get("error") or {}).get("stage") == "receipt_write_temp"
          and (gpres.get("error") or {}).get("reason") == "injected_receipt_write_temp"
          and (gpf.cache / "generation.json").read_bytes() == gpbase
          and not gp_leftovers and not gp_temps and not gperrs,
          {"rc": gpp.returncode, "result": gpres, "leftovers": gp_leftovers, "temps": gp_temps})


# ---------------------------------------------------------------------------
# S: save, edit and promotion
# ---------------------------------------------------------------------------

def section_save_promotion(mad: d3b.Mad, harness: Harness, work: Path):
    # Presentation-only same-path save leaves the v3 receipt bytes unchanged.
    f = Fixture(mad, work, "S-presentation-save")
    clean_cache(f)
    wp, wrep = run_writer_refresh(harness, f, "sp-write")
    receipt, errors = verify_publication(f, "S-presentation-save", expected_parameterized=False, expect_nodes=[])
    receipt_before = (f.cache / "generation.json").read_bytes()
    doc_before = sha256_file(f.doc)
    map_before = sha256_file(f.cache / receipt["columnMapFile"])
    with ServeHarness(harness, f.case, f.home, writer_spec(f.doc), "sp-serve") as serve:
        opened = serve.request("open", {"path": str(f.doc)})
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 10})
        saved = serve.request("write", {"handle": handle, "out": str(f.doc)})
    receipt_after = (f.cache / "generation.json").read_bytes()
    check("S presentation-only save leaves the committed v3 receipt and maps byte-identical",
          wp.returncode == 0 and not errors and opened.get("ok") is True and edit.get("ok") is True
          and saved.get("ok") is True and (saved.get("result") or {}).get("promoted") is False
          and receipt_after == receipt_before and sha256_file(f.doc) != doc_before
          and sha256_file(f.cache / receipt["columnMapFile"]) == map_before,
          {"saved": saved, "sameReceipt": receipt_after == receipt_before,
           "docChanged": sha256_file(f.doc) != doc_before})
    rs, _ = run_reader_cli(harness, f, ["result", f.doc.name, "--json"], tag="sp-read-after-save")
    rs_pay = d3b.run_json(rs)
    rs_handle = (run_reader_cli(harness, f, ["result", f.doc.name, "--json"], tag="sp-read-after-save2")[1].get("handles") or [{}])[0]
    check("S presentation-only save keeps the result usable with the provenance revision warning",
          rs.returncode == 0 and rs_pay.get("ok") is True
          and rs_pay.get("rows") == expected_plain_machine_rows(ROWS)
          and rs_pay.get("generation") == receipt.get("generation")
          and "presentation_only_revision_difference" in (rs_handle.get("warnings") or [])
          and rs_handle.get("publicationId") == receipt.get("publicationId"),
          {"rc": rs.returncode, "payload": rs_pay, "handle": rs_handle})

    # Execution-affecting edit: a changed definition refuses stale reuse of the old receipt.
    ef = Fixture(mad, work, "S-execution-edit")
    clean_cache(ef)
    ep, erep = run_writer_refresh(harness, ef, "se-write")
    ereceipt, eerrs = verify_publication(ef, "S-execution-edit", expected_parameterized=False, expect_nodes=[])
    eb = (ef.cache / "generation.json").read_bytes()
    emit = ef.run(["madql", "emit", ef.doc.name, "--out", "orig.madql", "--json"])
    orig_program = (ef.case / "orig.madql").read_text(encoding="utf-8") if emit.returncode == 0 else ""
    edited_program = orig_program.replace("  FROM ledger AS l\n  ORDER BY", "  FROM ledger AS l\n  WHERE l.entry_id >= 2\n  ORDER BY")
    if edited_program == orig_program:
        edited_program = orig_program.replace("FROM ledger AS l ORDER BY", "FROM ledger AS l WHERE l.entry_id >= 2 ORDER BY")
    edited_ok = edited_program != orig_program and "WHERE l.entry_id >= 2" in edited_program
    (ef.case / "edited.madql").write_text(edited_program, encoding="utf-8")
    applied = ef.run(["madql", "apply", "edited.madql", "--against", ef.doc.name,
                      "--out", "Edited.mad", "--json"])
    edited_doc = ef.case / "Edited.mad"
    if edited_ok and applied.returncode == 0 and edited_doc.is_file():
        shutil.copyfile(edited_doc, ef.doc)
    sent = ef.case / "se.csv"
    sent.write_bytes(SENTINEL)
    e_proc, e_report = verify_no_source_contact(harness, ef, "se-read", ["result", ef.doc.name, "--json"], expect_ok=False)
    e_pay = d3b.run_json(e_proc)
    e_err = ((e_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
    e_exp, _ = run_reader_cli(harness, ef, ["export", ef.doc.name, "--cached", "--format", "csv", "--out", str(sent)],
                              tag="se-export")
    check("S execution-affecting edit prevents stale reuse of the old v3 publication",
          ep.returncode == 0 and not eerrs and edited_ok and applied.returncode == 0
          and e_proc.returncode != 0 and e_pay.get("ok") is False and "rows" not in e_pay
          and e_err.get("category") == "definition_incompatible"
          and e_err.get("reason") == "execution_definition_mismatch"
          and (ef.cache / "generation.json").read_bytes() == eb
          and e_exp.returncode != 0 and sent.read_bytes() == SENTINEL,
          {"edited": edited_ok, "apply": applied.returncode, "rc": e_proc.returncode,
           "payload": e_pay, "error": e_err, "sameReceipt": (ef.cache / "generation.json").read_bytes() == eb})

    # Parameter, source and context mismatches refuse stale reuse without source contact.
    pf = Fixture(mad, work, "S-param-mismatch", parameterized=True)
    clean_cache(pf)
    pp, prep = run_writer_refresh(harness, pf, "spar-write", args_extra=["--param", "minimum=1"])
    preceipt, perrs = verify_publication(pf, "S-param", expected_parameterized=True, expect_nodes=[])
    decl = param_decl_digest_integer("minimum")
    fp2 = param_value_fingerprint(pf.cache, decl, "minimum", 2)
    pb_bad = {"parameterDeclarationDigest": decl, "normalizedParameterValues": {"minimum": 2}}
    pm_proc, pm_report = verify_no_source_contact(
        harness, pf, "spar-mismatch-read", ["result", pf.doc.name, "--param", "minimum=2", "--json"],
        evidence={"parameterValueFingerprint": fp2}, binding=pb_bad, expect_ok=False)
    pm_pay = d3b.run_json(pm_proc)
    pm_err = ((pm_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
    check("S parameter mismatch refuses stale reuse",
          pp.returncode == 0 and not perrs and pm_proc.returncode != 0
          and pm_err.get("category") == "inconsistent_metadata" and pm_err.get("reason") == "parameter_mismatch",
          {"rc": pm_proc.returncode, "payload": pm_pay, "error": pm_err})

    sf = Fixture(mad, work, "S-source-mismatch")
    clean_cache(sf)
    sp, srep = run_writer_refresh(harness, sf, "ssrc-write")
    sreceipt, serrs = verify_publication(sf, "S-source", expected_parameterized=False, expect_nodes=[])
    wrong_source = {"keyId": CTX_KEY_A, "binding": CTX_BIND_A, "sourceKey": SOURCE_KEY_B}
    sm_proc, sm_report = verify_no_source_contact(
        harness, sf, "ssrc-mismatch-read", ["result", sf.doc.name, "--json"], trusted=wrong_source, expect_ok=False)
    sm_pay = d3b.run_json(sm_proc)
    sm_err = ((sm_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
    check("S source identity mismatch refuses stale reuse without source contact",
          sp.returncode == 0 and not serrs and sm_proc.returncode != 0 and sm_pay.get("ok") is False
          and sm_err.get("category") == "inconsistent_metadata" and sm_err.get("reason") == "source_identity_mismatch",
          {"rc": sm_proc.returncode, "payload": sm_pay, "error": sm_err})

    cm_proc, cm_report = verify_no_source_contact(
        harness, sf, "sctx-mismatch-read", ["result", sf.doc.name, "--json"],
        trusted={"keyId": CTX_KEY_A, "binding": CTX_BIND_B, "sourceKey": SOURCE_KEY_A}, expect_ok=False)
    cm_pay = d3b.run_json(cm_proc)
    cm_err = ((cm_report.get("openAttempts") or [{}])[0] or {}).get("error") or {}
    check("S execution context mismatch refuses stale reuse without source contact",
          cm_proc.returncode != 0 and cm_pay.get("ok") is False
          and cm_err.get("category") == "context_incompatible" and cm_err.get("reason") == "context_binding_mismatch",
          {"rc": cm_proc.returncode, "payload": cm_pay, "error": cm_err})

    # Promotion preserves execution provenance, creates a new publication and never re-executes.
    pr = Fixture(mad, work, "S-promotion")
    clean_cache(pr)
    trace_w = pr.case / "trace-promo-write.tsv"
    trace_w.write_text("", encoding="utf-8")
    with ServeHarness(harness, pr.case, pr.home, writer_spec(pr.doc), "spromo-serve",
                      extra_env={"MAD_CLI_TEST_TRACE": str(trace_w)}) as serve:
        opened = serve.request("open", {"path": str(pr.doc)})
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 12})
        preview = serve.request("refresh", {"handle": handle})
        preview_gen = (preview.get("result") or {}).get("generation")
        # Change the source after execution: promotion must not re-execute or publish new rows.
        update_source_label(pr, "REEECUTED")
        trace_w.write_text("", encoding="utf-8")
        saved = serve.request("write", {"handle": handle, "out": str(pr.doc)})
        trace_after_write = trace_events(trace_w)
    serve_rep = {}
    sp_report_path = pr.case / "serve-report-spromo-serve.json"
    if sp_report_path.exists():
        serve_rep = json.loads(sp_report_path.read_text(encoding="utf-8"))
    captures = serve_rep.get("captureRecords") or []
    results = serve_rep.get("writerResults") or []
    promo_result = results[-1] if results else {}
    capture = captures[-1] if captures else {}
    promo_receipt = json.loads((pr.cache / "generation.json").read_text(encoding="utf-8")) \
        if (pr.cache / "generation.json").exists() else {}
    promo_errs = verify_publication(pr, "S-promotion", expected_parameterized=False, expect_nodes=[])[1]
    read_pr, _ = run_reader_cli(harness, pr, ["result", pr.doc.name, "--json"], tag="spromo-read")
    read_pr_pay = d3b.run_json(read_pr)
    check("S promotion creates a distinct publication preserving execution identity/time and never re-executes",
          opened.get("ok") is True and edit.get("ok") is True and preview.get("ok") is True
          and (preview.get("result") or {}).get("published") is False and preview_gen == capture.get("rootGeneration")
          and saved.get("ok") is True and (saved.get("result") or {}).get("promoted") is True
          and "source-open" not in trace_after_write and "secret-acquire" not in trace_after_write
          and promo_result.get("outcome") == "committed" and not promo_errs
          and promo_receipt.get("version") == 3
          and promo_receipt.get("generation") == preview_gen
          and promo_receipt.get("publicationId") != capture.get("executionIdentifier")
          and UUID4_RE.match(str(promo_receipt.get("publicationId", "")))
          and promo_receipt.get("execution", {}).get("id") == capture.get("executionIdentifier")
          and promo_receipt.get("execution", {}).get("executedAt") == capture.get("executedAt")
          and promo_receipt.get("documentRevisionSha256") == capture.get("documentRevisionSha256")
          and read_pr.returncode == 0 and read_pr_pay.get("ok") is True
          and read_pr_pay.get("rows") == expected_plain_machine_rows(ROWS)
          and read_pr_pay.get("rows") != expected_plain_machine_rows(rows_with_first_label("REEECUTED")),
          {"preview": preview, "saved": saved, "capture": capture, "result": promo_result,
           "receipt": {k: promo_receipt.get(k) for k in ("version", "publicationId", "generation", "execution", "publishedAt", "documentRevisionSha256")},
           "errors": promo_errs, "trace": trace_after_write[:300], "reader": read_pr_pay})
    # Preview execution time is preserved and promotion time is the later publication time.
    check("S promoted publication keeps executedAt from the preview and chooses a new publication identity",
          promo_receipt.get("publishedAt", "") >= promo_receipt.get("execution", {}).get("executedAt", "")
          and promo_receipt.get("publicationId") == promo_result.get("publicationId")
          and promo_result.get("executionIdentifier") == capture.get("executionIdentifier")
          and promo_result.get("executedAt") == capture.get("executedAt"),
          {"receipt": promo_receipt.get("publishedAt"), "result": promo_result})

    # Parameterized preview promotion re-keys the value fingerprint to the target cache key.
    ppf = Fixture(mad, work, "S-promotion-param", parameterized=True)
    clean_cache(ppf)
    with ServeHarness(harness, ppf.case, ppf.home, writer_spec(ppf.doc), "spromo-param-serve") as serve:
        opened = serve.request("open", {"path": str(ppf.doc), "params": {"minimum": 1}})
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 8})
        preview = serve.request("refresh", {"handle": handle, "params": {"minimum": 1}})
        preview_gen = (preview.get("result") or {}).get("generation")
        saved = serve.request("write", {"handle": handle, "out": str(ppf.doc), "params": {"minimum": 1}})
    pp_rep_path = ppf.case / "serve-report-spromo-param-serve.json"
    pp_rep = json.loads(pp_rep_path.read_text(encoding="utf-8")) if pp_rep_path.exists() else {}
    pp_cap = (pp_rep.get("captureRecords") or [{}])[-1]
    pp_receipt = json.loads((ppf.cache / "generation.json").read_text(encoding="utf-8")) \
        if (ppf.cache / "generation.json").exists() else {}
    decl = param_decl_digest_integer("minimum")
    target_fp = param_value_fingerprint(ppf.cache, decl, "minimum", 1) if (ppf.cache / ".publication-param.key").exists() else {}
    pp_errs = verify_publication(ppf, "S-promotion-param", expected_parameterized=True, expect_nodes=[])[1]
    ppbind = {"parameterDeclarationDigest": decl, "normalizedParameterValues": {"minimum": 1}}
    pp_read_proc, _ = verify_no_source_contact(
        harness, ppf, "spromo-param-read", ["result", ppf.doc.name, "--param", "minimum=1", "--json"],
        evidence={"parameterValueFingerprint": target_fp}, binding=ppbind)
    pp_read = d3b.run_json(pp_read_proc)
    check("S parameterized promotion preserves declarations/values and re-keys the fingerprint for the target cache",
          opened.get("ok") is True and edit.get("ok") is True and preview.get("ok") is True
          and saved.get("ok") is True and (saved.get("result") or {}).get("promoted") is True
          and not pp_errs and pp_receipt.get("version") == 3
          and pp_receipt.get("generation") == preview_gen
          and pp_receipt.get("execution", {}).get("id") == pp_cap.get("executionIdentifier")
          and pp_receipt.get("execution", {}).get("executedAt") == pp_cap.get("executedAt")
          and pp_receipt.get("parameter", {}).get("declarationDigest") == decl
          and pp_receipt.get("parameter", {}).get("valueFingerprint") == target_fp
          and pp_cap.get("parameterValueFingerprint", {}).get("keyId") != target_fp.get("keyId")
          and pp_cap.get("parameterDeclarationDigest") == decl
          and pp_read_proc.returncode == 0 and pp_read.get("ok") is True
          and pp_read.get("rows") == expected_machine_for_minimum(1)
          and pp_read.get("generation") == preview_gen,
          {"saved": saved, "capture": pp_cap, "receiptParam": pp_receipt.get("parameter"),
           "targetFp": target_fp, "errors": pp_errs, "reader": pp_read})

    # Save As starts separate: no promotion transfer, original publication untouched.
    sa = Fixture(mad, work, "S-save-as")
    clean_cache(sa)
    sproc2, sreport2 = run_writer_refresh(harness, sa, "sa-write")
    sareceipt, saerrs = verify_publication(sa, "S-save-as", expected_parameterized=False, expect_nodes=[])
    sa_before = (sa.cache / "generation.json").read_bytes()
    receipt_root = sa.cache.parent
    receipts_before = {p.resolve() for p in receipt_root.glob("*/generation.json")}
    copy_path = sa.case / "SavedCopy.mad"
    with ServeHarness(harness, sa.case, sa.home, writer_spec(sa.doc), "sa-serve") as serve:
        opened = serve.request("open", {"path": str(sa.doc)})
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 5})
        preview = serve.request("refresh", {"handle": handle})
        saved = serve.request("write", {"handle": handle, "out": str(copy_path)})
    receipts_after = {p.resolve() for p in receipt_root.glob("*/generation.json")}
    new_receipts = receipts_after - receipts_before
    new_dir = sa.case / "SavedCopy-cache"
    copy_payload = d3b.run_json(run_reader_cli(harness, sa, ["result", "SavedCopy.mad", "--json"],
                                               tag="sa-copy-read", doc=copy_path)[0])
    orig_read = d3b.run_json(run_reader_cli(harness, sa, ["result", sa.doc.name, "--json"], tag="sa-orig-read")[0])
    check("S Save As starts a separate namespace without implicit promotion or disturbing the original publication",
          opened.get("ok") is True and edit.get("ok") is True and preview.get("ok") is True
          and saved.get("ok") is True and (saved.get("result") or {}).get("promoted") is False
          and copy_path.is_file() and (sa.cache / "generation.json").read_bytes() == sa_before
          and not new_receipts
          and copy_payload.get("ok") is False
          and orig_read.get("ok") is True and orig_read.get("generation") == sareceipt.get("generation"),
          {"saved": saved, "newReceipts": [str(p) for p in sorted(new_receipts)], "copy": copy_payload,
           "orig": orig_read.get("generation")})

    # Preview promotion with ambiguous replacement readback: unconfirmed, no publication success.
    pu = Fixture(mad, work, "S-promotion-uncertain")
    clean_cache(pu)
    pua_proc, pua_rep = run_writer_refresh(harness, pu, "pu-base")
    pua_receipt, pua_errs = verify_publication(pu, "S-promotion-uncertain-base", expected_parameterized=False)
    pu_prev = pu.case / "pu-previous.json"
    pu_prev.write_bytes((pu.cache / "generation.json").read_bytes())
    update_source_label(pu, "PROMO_UNCERT")
    pu_writer = {**WRITER_A, "faults": [
        {"stage": "receipt_rename_visible_failure", "reason": "injected_promo_visible_failure"},
        {"stage": "receipt_readback", "reason": "injected_promo_readback_failure"},
    ]}
    with ServeHarness(harness, pu.case, pu.home, writer_spec(pu.doc, pu_writer), "spu-serve") as serve:
        opened = serve.request("open", {"path": str(pu.doc)})
        handle = (opened.get("result") or {}).get("handle")
        layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
        detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
        edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                             "height": detail["height"] + 7})
        preview = serve.request("refresh", {"handle": handle})
        preview_gen = (preview.get("result") or {}).get("generation")
        saved = serve.request("write", {"handle": handle, "out": str(pu.doc)})
    pu_rep_path = pu.case / "serve-report-spu-serve.json"
    pu_serve_rep = json.loads(pu_rep_path.read_text(encoding="utf-8")) if pu_rep_path.exists() else {}
    pu_results = pu_serve_rep.get("writerResults") or []
    pu_result = pu_results[-1] if pu_results else {}
    pu_visible = (pu.cache / "generation.json").read_bytes()
    pu_vis_receipt = json.loads(pu_visible.decode("utf-8")) if pu_visible else {}
    pu_canonical = canonical_checks(pu.cache / "generation.json")
    pu_file_errors = receipt_entry_files_match(pu.cache, pu_vis_receipt)
    pu_new_gen = pu_vis_receipt.get("generation", "")
    pu_old_gen = pua_receipt.get("generation", "")
    pu_old_files = (pu.cache / f"{pu_old_gen}.maddb").is_file() and (pu.cache / f"{pu_old_gen}.mdcache").is_file()
    pu_new_files = (pu.cache / f"{pu_new_gen}.maddb").is_file() and (pu.cache / f"{pu_new_gen}.mdcache").is_file()
    pu_lease = (pu.cache / f".mad-stage-{pu_new_gen}").exists()
    pu_stable = plistlib.loads(stable_map(pu).read_bytes()).get("madPublication", {})
    pu_saved_result = saved.get("result") or {}
    check("S promotion ambiguous replacement reports unconfirmed, never promoted success, preserving A/B files and lease",
          pua_proc.returncode == 0 and not pua_errs
          and opened.get("ok") is True and edit.get("ok") is True and preview.get("ok") is True
          and saved.get("ok") is True and pu_saved_result.get("promoted") is False
          and bool(pu_saved_result.get("promotionError"))
          and pu_result.get("outcome") == "unconfirmed_possibly_committed"
          and pu_result.get("possiblyCommitted") is True and pu_result.get("committed") is False
          and (pu_result.get("error") or {}).get("reason") == "rename_readback_failed"
          and (pu_result.get("error") or {}).get("stage") == "receipt_rename"
          and pu_vis_receipt.get("publicationId") == pu_result.get("publicationId")
          and pu_vis_receipt.get("generation") == preview_gen
          and pu_vis_receipt.get("publicationId") != pua_receipt.get("publicationId")
          and not pu_canonical and not pu_file_errors and pu_old_files and pu_new_files and pu_lease
          and pu_stable.get("publicationId") == pua_receipt.get("publicationId"),
          {"saved": saved, "result": pu_result, "visible": pu_vis_receipt.get("publicationId"),
           "previewGen": preview_gen, "canonical": pu_canonical, "fileErrors": pu_file_errors,
           "old": pu_old_files, "new": pu_new_files, "lease": pu_lease, "stable": pu_stable})
    purp, purrep = recover_cache(harness, pu, "pu-recover", doc=pu.doc,
                                 extra={"previousManifestPath": str(pu_prev)})
    pu_receipt2, pu_rerrs = verify_publication(pu, "S-promotion-uncertain-recovered", expected_parameterized=False)
    pu_old_after = (pu.cache / f"{pu_old_gen}.maddb").is_file() and (pu.cache / f"{pu_old_gen}.mdcache").is_file()
    pu_new_after = (pu.cache / f"{pu_new_gen}.maddb").is_file() and (pu.cache / f"{pu_new_gen}.mdcache").is_file()
    pu_read, _ = run_reader_cli(harness, pu, ["result", pu.doc.name, "--json"], tag="pu-read")
    pu_pay = d3b.run_json(pu_read)
    check("S promotion unconfirmed state reconciles from visible B disk receipt and preserves both generations",
          purp.returncode == 0 and purrep.get("ok") is True and purrep.get("reconciled") is True
          and (purrep.get("inspection") or {}).get("publicationId") == pu_result.get("publicationId")
          and pu_receipt2.get("publicationId") == pu_result.get("publicationId") and not pu_rerrs
          and pu_old_after and pu_new_after and not (pu.cache / f".mad-stage-{pu_new_gen}").exists()
          and pu_read.returncode == 0 and pu_pay.get("ok") is True
          and pu_pay.get("rows") == expected_plain_machine_rows(rows_with_first_label("PROMO_UNCERT"))
          and pu_pay.get("generation") == pu_new_gen,
          {"recover": purrep, "errors": pu_rerrs, "old": pu_old_after, "new": pu_new_after,
           "reader": pu_pay})


# ---------------------------------------------------------------------------
# L: persistent-process staging ownership lifecycle
# ---------------------------------------------------------------------------

def section_staging_lifecycle(mad: d3b.Mad, harness: Harness, work: Path):
    def stage_clean(diag: dict) -> bool:
        return diag.get("activeStageTotal") == 0 and (diag.get("activeStageRegistrations") or {}) == {}

    def stage_markers(cache: Path) -> list[str]:
        return sorted(p.name for p in cache.iterdir() if p.name.startswith(".mad-stage-"))

    def all_files_present(cache: Path, generations: list[str]) -> bool:
        return all((cache / f"{gen}.{ext}").is_file()
                   for gen in generations for ext in ("maddb", "mdcache"))

    def no_files_present(cache: Path, generations: list[str]) -> bool:
        return not any((cache / f"{gen}.{ext}").exists()
                       for gen in generations for ext in ("maddb", "mdcache"))

    def read_report(session: StagingSession) -> dict:
        path = Path(session.report_path)
        if not path.exists():
            return {}
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            return {}

    # --- Ordinary report: repeated successful publications, retention, pins and pruning ---
    ordinary = Fixture(mad, work, "L-ordinary")
    clean_cache(ordinary)
    ord_steps = []
    ord_pin = {}
    ord_after3 = {}
    ord_after5 = {}
    ord_after6 = {}
    ord_close = {}
    with StagingSession(harness, ordinary.case, ordinary.home, {}, "L-ordinary") as session:
        opened = session.request("open", id="ord", path=str(ordinary.doc.resolve()), writer=WRITER_A)
        for index in range(1, 7):
            update_source_label(ordinary, f"L_ORD_{index}")
            resp = session.request("refresh", doc="ord")
            receipt, errs = verify_publication(
                ordinary, f"L-ordinary-{index}", expected_parameterized=False, expect_nodes=[])
            record = {
                "index": index,
                "resp": resp,
                "receipt": receipt,
                "errors": errs,
                "writer": resp.get("writerResult") or {},
                "document": resp.get("document") or {},
                "diagnostics": resp.get("diagnostics") or {},
            }
            ord_steps.append(record)
            if index == 3:
                gens = [r["receipt"].get("generation", "") for r in ord_steps]
                ord_after3 = {
                    "receiptsValid": all(not r["errors"] for r in ord_steps),
                    "firstPruned": no_files_present(ordinary.cache, gens[:1]),
                    "previousAndCurrentPresent": all_files_present(ordinary.cache, gens[1:3]),
                }
            if index == 4:
                pin_generation = ord_steps[2]["receipt"].get("generation", "")
                pin_resp = session.request(
                    "pin", cache=str(ordinary.cache), generation=pin_generation, id="ord-pin")
                ord_pin = {
                    "resp": pin_resp,
                    "marker": Path(pin_resp.get("pinMarkerPath") or "").is_file(),
                    "diagnostics": pin_resp.get("diagnostics") or {},
                    "generation": pin_generation,
                }
            if index == 5:
                gens = [r["receipt"].get("generation", "") for r in ord_steps]
                pinned = ord_pin.get("generation", "")
                ord_after5 = {
                    "obsoletePinnedSurvives": all_files_present(ordinary.cache, [pinned]),
                    "previousAndCurrentPresent": all_files_present(ordinary.cache, gens[3:5]),
                    "olderPruned": no_files_present(ordinary.cache, gens[:2]),
                    "protectedIncludesPinnedAndCurrent": pinned in (
                        ord_steps[4]["diagnostics"].get("protectedGenerations") or [])
                        and gens[4] in (ord_steps[4]["diagnostics"].get("protectedGenerations") or []),
                }
                release_resp = session.request("release-pin", id="ord-pin")
                release_diag = release_resp.get("diagnostics") or {}
                ord_pin["releaseResp"] = release_resp
                ord_pin["releaseDiagnostics"] = release_diag
            if index == 6:
                gens = [r["receipt"].get("generation", "") for r in ord_steps]
                ord_after6 = {
                    "pinnedAndObsoletePruned": no_files_present(ordinary.cache, gens[2:4]),
                    "previousAndCurrentPresent": all_files_present(ordinary.cache, gens[4:6]),
                    "protectedCurrentOnly": sorted(ord_steps[5]["diagnostics"].get("protectedGenerations") or [])
                        == sorted([gens[5]]),
                }
        close_resp = session.request("close", doc="ord")
        diag_after_close = session.request("diagnostics").get("diagnostics") or {}
        ord_close = {"resp": close_resp, "diagnostics": diag_after_close}
    ord_report = read_report(session)
    ord_reader_proc, _ = run_reader_cli(harness, ordinary, ["result", ordinary.doc.name, "--json"],
                                        tag="L-ord-read")
    ord_reader = d3b.run_json(ord_reader_proc)
    ord_gens = [r["receipt"].get("generation", "") for r in ord_steps]
    ord_conditions = {
        "opened": opened.get("ok") is True,
        "sixCommitted": all(
            r["resp"].get("ok") is True and r["writer"].get("outcome") == "committed"
            and r["writer"].get("committed") is True and not r["errors"]
            and r["writer"].get("generation") == r["receipt"].get("generation")
            and r["writer"].get("publicationId") == r["receipt"].get("publicationId")
            and r["document"].get("rootGeneration") == r["receipt"].get("generation")
            and stage_clean(r["diagnostics"]) and not stage_markers(ordinary.cache)
            for r in ord_steps),
        "distinctGenerations": len(set(ord_gens)) == 6 and all(ord_gens),
        "previousLinks": all(
            ord_steps[i]["writer"].get("previousPublicationId") == ord_steps[i - 1]["receipt"].get("publicationId")
            for i in range(1, 6)),
        "after3": all(ord_after3.values()),
        "pin": (ord_pin.get("resp", {}).get("ok") is True and ord_pin.get("marker") is True
                and stage_clean(ord_pin.get("diagnostics") or {})
                and ord_pin.get("generation") in (ord_pin.get("diagnostics") or {}).get("protectedGenerations", [])),
        "after5": all(ord_after5.values()),
        "pinRelease": (ord_pin.get("releaseResp", {}).get("ok") is True
                       and ord_pin.get("generation") not in
                       (ord_pin.get("releaseDiagnostics") or {}).get("protectedGenerations", [])
                       and stage_clean(ord_pin.get("releaseDiagnostics") or {})),
        "after6": all(ord_after6.values()),
        "closed": (ord_close["resp"].get("ok") is True and stage_clean(ord_close["diagnostics"])
                   and (ord_close["diagnostics"].get("protectedGenerations") or []) == []),
        "reportBaseline": stage_clean((ord_report.get("stagingDiagnostics") or {})),
        "reader": (ord_reader_proc.returncode == 0 and ord_reader.get("ok") is True
                   and ord_reader.get("rows") == expected_plain_machine_rows(rows_with_first_label("L_ORD_6"))
                   and ord_reader.get("generation") == ord_gens[-1]),
    }
    check("L ordinary report: six in-process publications keep staging baseline, prune obsolete generations, honor pins and restore baseline after close",
          all(ord_conditions.values()),
          {"failed": [k for k, v in ord_conditions.items() if not v],
           "conditions": ord_conditions, "after3": ord_after3, "after5": ord_after5,
           "after6": ord_after6, "pin": {k: ord_pin.get(k) for k in ("marker", "diagnostics")},
           "close": ord_close, "reader": ord_reader.get("rows"), "gens": ord_gens})

    # --- Composed report: repeated successful publications of root and node entries ---
    composed = Fixture(mad, work, "L-composed", composed=True)
    clean_cache(composed)
    _, facts_c, _ = definition_facts(harness, composed, composed.doc)
    required_nodes = sorted([str(x) for x in (facts_c.get("requiredNodeIdentifiers") or [])], key=int)
    comp_steps = []
    comp_pins = []
    comp_after3 = {}
    comp_after5 = {}
    comp_after6 = {}
    comp_close = {}
    comp_final_amount = "306.00"
    with StagingSession(harness, composed.case, composed.home, {}, "L-composed") as session:
        opened = session.request("open", id="comp", path=str(composed.doc.resolve()), writer=WRITER_A)
        for index in range(1, 7):
            amount = f"{300 + index}.00"
            if index == 6:
                comp_final_amount = amount
            update_composed_source(composed, amount)
            resp = session.request("refresh", doc="comp")
            receipt, errs = verify_publication(
                composed, f"L-composed-{index}", expected_parameterized=False, expect_nodes=required_nodes)
            record = {
                "index": index,
                "resp": resp,
                "receipt": receipt,
                "errors": errs,
                "writer": resp.get("writerResult") or {},
                "document": resp.get("document") or {},
                "diagnostics": resp.get("diagnostics") or {},
                "generations": all_receipt_generations(receipt),
            }
            comp_steps.append(record)
            if index == 3:
                comp_after3 = {
                    "receiptsValid": all(not r["errors"] for r in comp_steps),
                    "firstPruned": no_files_present(composed.cache, comp_steps[0]["generations"]),
                    "previousAndCurrentPresent": all_files_present(
                        composed.cache, comp_steps[1]["generations"] + comp_steps[2]["generations"]),
                }
            if index == 4:
                for pin_index, generation in enumerate(comp_steps[2]["generations"]):
                    pin_id = f"comp-pin-{pin_index}"
                    pin_resp = session.request(
                        "pin", cache=str(composed.cache), generation=generation, id=pin_id)
                    comp_pins.append({
                        "id": pin_id,
                        "generation": generation,
                        "resp": pin_resp,
                        "marker": Path(pin_resp.get("pinMarkerPath") or "").is_file(),
                        "diagnostics": pin_resp.get("diagnostics") or {},
                    })
            if index == 5:
                pinned_gens = [p["generation"] for p in comp_pins]
                comp_after5 = {
                    "pinnedObsoleteSurvive": all_files_present(composed.cache, pinned_gens),
                    "previousAndCurrentPresent": all_files_present(
                        composed.cache, comp_steps[3]["generations"] + comp_steps[4]["generations"]),
                    "olderPruned": no_files_present(
                        composed.cache, comp_steps[0]["generations"] + comp_steps[1]["generations"]),
                }
                for pin in comp_pins:
                    pin["releaseResp"] = session.request("release-pin", id=pin["id"])
                    pin["releaseDiagnostics"] = pin["releaseResp"].get("diagnostics") or {}
            if index == 6:
                current_gens = comp_steps[5]["generations"]
                comp_after6 = {
                    "olderIncludingReleasedPinsPruned": no_files_present(
                        composed.cache, comp_steps[2]["generations"] + comp_steps[3]["generations"]),
                    "previousAndCurrentPresent": all_files_present(
                        composed.cache, comp_steps[4]["generations"] + current_gens),
                    "protectedCurrentOnly": sorted(
                        comp_steps[5]["diagnostics"].get("protectedGenerations") or []) == sorted(current_gens),
                }
        close_resp = session.request("close", doc="comp")
        diag_after_close = session.request("diagnostics").get("diagnostics") or {}
        comp_close = {"resp": close_resp, "diagnostics": diag_after_close}
    comp_report = read_report(session)
    comp_reader_proc, _ = run_reader_cli(harness, composed, ["result", composed.doc.name, "--json"],
                                         tag="L-comp-read")
    comp_reader = d3b.run_json(comp_reader_proc)
    comp_node_qid = str(composed.query_ids_by_name.get("invoice_rates") or "")
    comp_node_proc, _ = run_reader_cli(
        harness, composed, ["result", composed.doc.name, "--query", comp_node_qid, "--json"],
        tag="L-comp-node-read")
    comp_node = d3b.run_json(comp_node_proc)
    comp_expected_root = [[1, comp_final_amount, "2.00", 5],
                          [2, "250.00", "3.00", -2], [3, "50.00", "4.00", 10]]
    comp_expected_node = [[1, comp_final_amount, "2.00"],
                          [2, "250.00", "3.00"], [3, "50.00", "4.00"]]
    comp_conditions = {
        "opened": opened.get("ok") is True,
        "requiredNodes": bool(required_nodes) and comp_node_qid != "",
        "sixCommitted": all(
            r["resp"].get("ok") is True and r["writer"].get("outcome") == "committed"
            and r["writer"].get("committed") is True and not r["errors"]
            and sorted((r["receipt"].get("nodes") or {}).keys(), key=int) == required_nodes
            and len(r["generations"]) == 1 + len(required_nodes)
            and stage_clean(r["diagnostics"]) and not stage_markers(composed.cache)
            and (r["document"].get("rootGeneration") == r["receipt"].get("generation"))
            and sorted(v.get("generation", "") for v in (r["document"].get("nodes") or {}).values())
                == sorted((r["receipt"].get("nodes") or {})[k].get("generation", "") for k in required_nodes)
            for r in comp_steps),
        "distinctGenerations": len({g for r in comp_steps for g in r["generations"]}) ==
            6 * (1 + len(required_nodes)) and all(
                g for r in comp_steps for g in r["generations"]),
        "previousLinks": all(
            comp_steps[i]["writer"].get("previousPublicationId") ==
            comp_steps[i - 1]["receipt"].get("publicationId") for i in range(1, 6)),
        "after3": all(comp_after3.values()),
        "pins": all(p["resp"].get("ok") is True and p["marker"] is True
                    and stage_clean(p["diagnostics"]) for p in comp_pins),
        "after5": all(comp_after5.values()),
        "pinRelease": all(p["releaseResp"].get("ok") is True
                          and stage_clean(p["releaseDiagnostics"])
                          and p["generation"] not in
                              (p["releaseDiagnostics"].get("protectedGenerations") or [])
                          for p in comp_pins),
        "after6": all(comp_after6.values()),
        "closed": (comp_close["resp"].get("ok") is True and stage_clean(comp_close["diagnostics"])
                   and (comp_close["diagnostics"].get("protectedGenerations") or []) == []),
        "reportBaseline": stage_clean((comp_report.get("stagingDiagnostics") or {})),
        "reader": (comp_reader_proc.returncode == 0 and comp_reader.get("ok") is True
                   and comp_reader.get("rows") == comp_expected_root
                   and comp_reader.get("generation") == comp_steps[-1]["receipt"].get("generation")),
        "nodeReader": (comp_node_proc.returncode == 0 and comp_node.get("ok") is True
                       and comp_node.get("rows") == comp_expected_node
                       and comp_node.get("generation") ==
                           ((comp_steps[-1]["receipt"].get("nodes") or {}).get(comp_node_qid) or {}).get("generation")),
    }
    check("L composed report: six in-process root+node publications keep staging baseline, prune all obsolete entries, honor pins and restore baseline after close",
          all(comp_conditions.values()),
          {"failed": [k for k, v in comp_conditions.items() if not v],
           "conditions": comp_conditions, "after3": comp_after3, "after5": comp_after5,
           "after6": comp_after6, "pins": [{k: p.get(k) for k in ("marker", "diagnostics")} for p in comp_pins],
           "close": comp_close, "reader": comp_reader.get("rows"), "nodeReader": comp_node.get("rows")})

    # --- Cancellation, failed preparation and failed publication release ordinary staging ownership ---
    failure_conditions = {}
    failure_details = {}
    for label, writer_override, expected_reason, with_base in [
        ("cancel", {**WRITER_A, "interlocks": [
            {"stage": "map_prepare_before", "after": 1, "action": "cancel"}]}, "cancelled", False),
        ("preparation", {**WRITER_A, "faults": [
            {"stage": "preparation_begin", "reason": "injected_preparation_failure"}]},
         "injected_preparation_failure", False),
        ("publication", {**WRITER_A, "faults": [
            {"stage": "receipt_rename", "reason": "injected_publication_failure"}]},
         "injected_publication_failure", True),
    ]:
        fixture = Fixture(mad, work, f"L-fail-{label}")
        clean_cache(fixture)
        base_bytes = b""
        base_generation = ""
        if with_base:
            with StagingSession(harness, fixture.case, fixture.home, {}, f"L-base-{label}") as base_session:
                base_open = base_session.request(
                    "open", id="base", path=str(fixture.doc.resolve()), writer=WRITER_A)
                update_source_label(fixture, "L_BASE")
                base_refresh = base_session.request("refresh", doc="base")
                base_session.request("close", doc="base")
            base_receipt = json.loads((fixture.cache / "generation.json").read_text(encoding="utf-8")) \
                if (fixture.cache / "generation.json").exists() else {}
            base_bytes = (fixture.cache / "generation.json").read_bytes() \
                if (fixture.cache / "generation.json").exists() else b""
            base_generation = base_receipt.get("generation", "")
            failure_details[f"base-{label}"] = {
                "open": base_open.get("ok"), "refresh": base_refresh.get("ok"),
                "outcome": (base_refresh.get("writerResult") or {}).get("outcome"),
            }
        with StagingSession(harness, fixture.case, fixture.home, {}, f"L-fail-{label}") as session:
            opened = session.request("open", id="doc", path=str(fixture.doc.resolve()), writer=writer_override)
            update_source_label(fixture, f"L_FAIL_{label}")
            resp = session.request("refresh", doc="doc")
            writer_result = resp.get("writerResult") or {}
            diagnostics = resp.get("diagnostics") or {}
            candidate = writer_result.get("generation", "")
            close_resp = session.request("close", doc="doc")
            after_close = session.request("diagnostics").get("diagnostics") or {}
            receipt_path = fixture.cache / "generation.json"
            expected_previous = (not with_base and not receipt_path.exists()) or (
                with_base and base_bytes and receipt_path.exists() and
                receipt_path.read_bytes() == base_bytes)
            candidate_files_absent = candidate == "" or no_files_present(fixture.cache, [candidate])
            previous_survives = True if not with_base else (
                bool(base_generation) and all_files_present(fixture.cache, [base_generation]))
            failure_conditions[label] = {
                "open": opened.get("ok") is True,
                "refreshFailed": resp.get("ok") is False and writer_result.get("outcome") == "failed_before_commit"
                    and writer_result.get("committed") is False
                    and writer_result.get("possiblyCommitted") is False
                    and (writer_result.get("error") or {}).get("reason") == expected_reason,
                "noStageLeak": stage_clean(diagnostics) and stage_clean(after_close)
                    and not stage_markers(fixture.cache),
                "noCandidateLeftovers": candidate_files_absent
                    and not any(p.name.startswith(".mad-receipt-") or p.name.startswith(".mad-stable-")
                                for p in fixture.cache.iterdir()),
                "previousState": expected_previous and previous_survives,
                "close": close_resp.get("ok") is True,
            }
            failure_details[label] = {
                "writer": writer_result, "diagnostics": diagnostics,
                "afterClose": after_close, "files": sorted(p.name for p in fixture.cache.iterdir()),
            }
    failure_conditions = {k: all(v.values()) if isinstance(v, dict) else v for k, v in failure_conditions.items()}
    check("L cancellation, failed preparation and failed publication leave no ordinary staging ownership or candidate files",
          all(failure_conditions.values()),
          {"failed": [k for k, v in failure_conditions.items() if not v],
           "conditions": failure_conditions, "details": failure_details})

    # --- Unconfirmed publication retains protection until safely reconciled ---
    uncertain = Fixture(mad, work, "L-unconfirmed")
    clean_cache(uncertain)
    previous_path = uncertain.case / "L-unconfirmed-previous.json"
    with StagingSession(harness, uncertain.case, uncertain.home, {}, "L-uncertain-base") as session:
        opened_base = session.request("open", id="base", path=str(uncertain.doc.resolve()), writer=WRITER_A)
        update_source_label(uncertain, "L_UNC_BASE")
        base_refresh = session.request("refresh", doc="base")
        base_receipt = json.loads((uncertain.cache / "generation.json").read_text(encoding="utf-8"))
        previous_path.write_bytes((uncertain.cache / "generation.json").read_bytes())
        close_base = session.request("close", doc="base")
    base_generation = base_receipt.get("generation", "")
    base_publication = base_receipt.get("publicationId", "")
    unc = {}
    with StagingSession(harness, uncertain.case, uncertain.home, {}, "L-uncertain") as session:
        opened = session.request("open", id="doc", path=str(uncertain.doc.resolve()),
                                 writer={**WRITER_A, "faults": [
                                     {"stage": "receipt_rename_visible_failure", "reason": "injected_visible"}]})
        update_source_label(uncertain, "L_UNC_B")
        resp = session.request("refresh", doc="doc")
        wr = resp.get("writerResult") or {}
        diag = resp.get("diagnostics") or {}
        visible = json.loads((uncertain.cache / "generation.json").read_text(encoding="utf-8")) \
            if (uncertain.cache / "generation.json").exists() else {}
        new_generation = visible.get("generation", "")
        lease_after_initial = (uncertain.cache / f".mad-stage-{new_generation}").exists()
        same_process_recover = session.request(
            "recover", cache=str(uncertain.cache), stableMap=str(stable_map(uncertain)),
            doc="doc", previousManifestPath=str(previous_path))
        recover_diag = session.request("diagnostics").get("diagnostics") or {}
        lease_after_recover = (uncertain.cache / f".mad-stage-{new_generation}").exists()
        close_resp = session.request("close", doc="doc")
        close_diag = session.request("diagnostics").get("diagnostics") or {}
        lease_after_close = (uncertain.cache / f".mad-stage-{new_generation}").exists()
        files_after_close = {
            "old": all_files_present(uncertain.cache, [base_generation]),
            "new": all_files_present(uncertain.cache, [new_generation]),
        }
    unc_report = read_report(session)
    fresh_recover = recover_cache(
        harness, uncertain, "L-uncertain-fresh-recover", doc=uncertain.doc,
        extra={"previousManifestPath": str(previous_path)})
    fresh_proc, fresh_rep = fresh_recover
    lease_after_fresh = (uncertain.cache / f".mad-stage-{new_generation}").exists()
    old_files_fresh = all_files_present(uncertain.cache, [base_generation])
    new_files_fresh = all_files_present(uncertain.cache, [new_generation])
    receipt_fresh = json.loads((uncertain.cache / "generation.json").read_text(encoding="utf-8")) \
        if (uncertain.cache / "generation.json").exists() else {}
    unc_conditions = {
        "base": opened_base.get("ok") is True and base_refresh.get("ok") is True
            and close_base.get("ok") is True,
        "unconfirmed": resp.get("ok") is False
            and wr.get("outcome") == "unconfirmed_possibly_committed"
            and wr.get("possiblyCommitted") is True and wr.get("committed") is False
            and (wr.get("error") or {}).get("reason") == "rename_ambiguous"
            and visible.get("version") == 3 and visible.get("publicationId") == wr.get("publicationId")
            and visible.get("publicationId") != base_publication
            and not receipt_entry_files_match(uncertain.cache, visible)
            and all_files_present(uncertain.cache, [base_generation, new_generation]),
        "retainedProtection": (not stage_clean(diag)) and lease_after_initial
            and new_generation in (diag.get("protectedGenerations") or []),
        "sameProcessRecoveryPreserves": (
            same_process_recover.get("ok") is True and same_process_recover.get("reconciled") is True
            and (same_process_recover.get("inspection") or {}).get("publicationId") == wr.get("publicationId")
            and lease_after_recover is True
            and not stage_clean(recover_diag)
            and new_generation in (recover_diag.get("protectedGenerations") or [])),
        "closeRetainsProtection": (close_resp.get("ok") is True and lease_after_close is True
                                   and not stage_clean(close_diag)
                                   and files_after_close["old"] and files_after_close["new"]),
        "reportRetainsProtection": not stage_clean(unc_report.get("stagingDiagnostics") or {}),
        "freshRecoveryReconciles": (
            fresh_proc.returncode == 0 and fresh_rep.get("ok") is True
            and fresh_rep.get("reconciled") is True
            and (fresh_rep.get("inspection") or {}).get("publicationId") == wr.get("publicationId")
            and lease_after_fresh is False
            and receipt_fresh.get("publicationId") == wr.get("publicationId")
            and old_files_fresh and new_files_fresh),
    }
    check("L unconfirmed publication retains required staging protection in-process and after same-process recovery until fresh-process reconciliation",
          all(unc_conditions.values()),
          {"failed": [k for k, v in unc_conditions.items() if not v], "conditions": unc_conditions,
           "writer": wr, "diagnostics": diag, "recover": same_process_recover,
           "recoverDiag": recover_diag, "closeDiag": close_diag,
           "freshRecover": fresh_rep, "newGeneration": new_generation})

    # --- Composed unconfirmed publication preserves root and node staging ownership ---
    comp_unc_f = Fixture(mad, work, "L-composed-unconfirmed", composed=True)
    clean_cache(comp_unc_f)
    comp_unc_prev = comp_unc_f.case / "L-composed-unconfirmed-previous.json"
    with StagingSession(harness, comp_unc_f.case, comp_unc_f.home, {}, "L-comp-unc-base") as session:
        opened = session.request("open", id="base", path=str(comp_unc_f.doc.resolve()), writer=WRITER_A)
        update_composed_source(comp_unc_f, "411.00")
        resp = session.request("refresh", doc="base")
        base_ok = opened.get("ok") is True and resp.get("ok") is True
        comp_unc_prev.write_bytes((comp_unc_f.cache / "generation.json").read_bytes())
    comp_unc_base = json.loads(comp_unc_prev.read_text(encoding="utf-8"))
    comp_unc = {}
    with StagingSession(harness, comp_unc_f.case, comp_unc_f.home, {}, "L-comp-unc") as session:
        opened = session.request(
            "open", id="doc", path=str(comp_unc_f.doc.resolve()),
            writer={**WRITER_A, "faults": [
                {"stage": "receipt_rename_visible_failure", "reason": "injected_visible"}]})
        update_composed_source(comp_unc_f, "422.00")
        resp = session.request("refresh", doc="doc")
        wr = resp.get("writerResult") or {}
        diag = resp.get("diagnostics") or {}
        visible = json.loads((comp_unc_f.cache / "generation.json").read_text(encoding="utf-8")) \
            if (comp_unc_f.cache / "generation.json").exists() else {}
        new_gens = all_receipt_generations(visible)
        old_gens = all_receipt_generations(comp_unc_base)
        new_active = {g: sum(int(v) for k, v in (diag.get("activeStageRegistrations") or {}).items()
                             if k.endswith("\n" + g)) for g in new_gens}
        markers_before = [f".mad-stage-{g}" for g in new_gens if (comp_unc_f.cache / f".mad-stage-{g}").exists()]
        recover_resp = session.request(
            "recover", cache=str(comp_unc_f.cache), stableMap=str(stable_map(comp_unc_f)),
            doc="doc", previousManifestPath=str(comp_unc_prev))
        recover_diag = session.request("diagnostics").get("diagnostics") or {}
        markers_after_recover = [f".mad-stage-{g}" for g in new_gens
                                 if (comp_unc_f.cache / f".mad-stage-{g}").exists()]
        close_resp = session.request("close", doc="doc")
        close_diag = session.request("diagnostics").get("diagnostics") or {}
        markers_after_close = [f".mad-stage-{g}" for g in new_gens
                               if (comp_unc_f.cache / f".mad-stage-{g}").exists()]
        comp_unc = {
            "open": opened.get("ok"), "resp": resp, "writer": wr, "diag": diag,
            "visible": visible, "newGens": new_gens, "oldGens": old_gens, "newActive": new_active,
            "markersBefore": markers_before, "recover": recover_resp, "recoverDiag": recover_diag,
            "markersAfterRecover": markers_after_recover, "close": close_resp,
            "closeDiag": close_diag, "markersAfterClose": markers_after_close,
            "filesBefore": all_files_present(comp_unc_f.cache, old_gens + new_gens),
            "filesAfterClose": all_files_present(comp_unc_f.cache, old_gens + new_gens),
        }
    comp_fresh_proc, comp_fresh_rep = recover_cache(
        harness, comp_unc_f, "L-comp-unc-fresh", doc=comp_unc_f.doc,
        extra={"previousManifestPath": str(comp_unc_prev)})
    comp_fresh_receipt = json.loads((comp_unc_f.cache / "generation.json").read_text(encoding="utf-8")) \
        if (comp_unc_f.cache / "generation.json").exists() else {}
    comp_fresh_markers = [p.name for p in comp_unc_f.cache.iterdir() if p.name.startswith(".mad-stage-")]
    comp_unc_conditions = {
        "base": base_ok,
        "unconfirmed": comp_unc["resp"].get("ok") is False
            and comp_unc["writer"].get("outcome") == "unconfirmed_possibly_committed"
            and comp_unc["writer"].get("possiblyCommitted") is True
            and comp_unc["writer"].get("committed") is False
            and (comp_unc["writer"].get("error") or {}).get("reason") == "rename_ambiguous"
            and comp_unc["visible"].get("version") == 3
            and comp_unc["visible"].get("publicationId") == comp_unc["writer"].get("publicationId")
            and len(comp_unc["newGens"]) > 1,
        "allEntriesProtected": (
            comp_unc["filesBefore"]
            and len(comp_unc["markersBefore"]) == len(comp_unc["newGens"])
            and all(comp_unc["newActive"].get(g, 0) == 1 for g in comp_unc["newGens"])
            and all(g in (comp_unc["diag"].get("protectedGenerations") or [])
                    for g in comp_unc["newGens"])),
        "sameProcessRecoveryPreserves": (
            comp_unc["recover"].get("ok") is True and comp_unc["recover"].get("reconciled") is True
            and (comp_unc["recover"].get("inspection") or {}).get("publicationId")
                == comp_unc["writer"].get("publicationId")
            and len(comp_unc["markersAfterRecover"]) == len(comp_unc["newGens"])
            and all(comp_unc["recoverDiag"].get("activeStageRegistrations", {})
                    .get(k, 0) >= 1 for k, v in comp_unc["recoverDiag"]
                    .get("activeStageRegistrations", {}).items() if any(k.endswith("\n" + g)
                                                                       for g in comp_unc["newGens"]))
            and len(comp_unc["recoverDiag"].get("activeStageRegistrations") or {}) >= len(comp_unc["newGens"])),
        "closeRetainsProtection": (
            comp_unc["close"].get("ok") is True
            and len(comp_unc["markersAfterClose"]) == len(comp_unc["newGens"])
            and comp_unc["filesAfterClose"]),
        "freshRecoveryReconciles": (
            comp_fresh_proc.returncode == 0 and comp_fresh_rep.get("ok") is True
            and comp_fresh_rep.get("reconciled") is True
            and (comp_fresh_rep.get("inspection") or {}).get("publicationId")
                == comp_unc["writer"].get("publicationId")
            and comp_fresh_receipt.get("publicationId") == comp_unc["writer"].get("publicationId")
            and comp_fresh_receipt.get("version") == 3
            and not comp_fresh_markers
            and all_files_present(comp_unc_f.cache, comp_unc["oldGens"] + comp_unc["newGens"])),
    }
    check("L composed unconfirmed publication preserves root and node leases/protection in-process until fresh-process reconciliation",
          all(comp_unc_conditions.values()),
          {"failed": [k for k, v in comp_unc_conditions.items() if not v],
           "conditions": comp_unc_conditions,
           "newActive": comp_unc["newActive"], "markersBefore": comp_unc["markersBefore"],
           "markersAfterRecover": comp_unc["markersAfterRecover"],
           "markersAfterClose": comp_unc["markersAfterClose"],
           "freshMarkers": comp_fresh_markers, "freshRecover": comp_fresh_rep})

    # --- Same-process recovery cannot remove an active writer's lease ---
    active_f = Fixture(mad, work, "L-active-recovery")
    clean_cache(active_f)
    active_writer = {**WRITER_A, "stableMapURL": str(stable_map(active_f)), "interlocks": [
        {"stage": "preparation_before_digest", "after": 1, "action": "run_recovery",
         "path": str(active_f.cache), "stableMapURL": str(stable_map(active_f))},
    ]}
    with StagingSession(harness, active_f.case, active_f.home, {}, "L-active-recovery") as session:
        opened = session.request("open", id="doc", path=str(active_f.doc.resolve()), writer=active_writer)
        resp = session.request("refresh", doc="doc")
        wr = resp.get("writerResult") or {}
        diag = resp.get("diagnostics") or {}
        close_resp = session.request("close", doc="doc")
    active_report = read_report(session)
    active_events = [e for e in (active_report.get("interlockEvents") or [])
                     if e.get("kind") == "writer" and e.get("action") == "run_recovery"]
    active_receipt, active_errs = verify_publication(
        active_f, "L-active-recovery", expected_parameterized=False, expect_nodes=[])
    active_read_proc, _ = run_reader_cli(harness, active_f, ["result", active_f.doc.name, "--json"],
                                         tag="L-active-read")
    active_read = d3b.run_json(active_read_proc)
    active_conditions = {
        "opened": opened.get("ok") is True,
        "committed": resp.get("ok") is True and wr.get("outcome") == "committed" and not active_errs,
        "recoveryPreservedLease": len(active_events) == 1
            and active_events[0].get("recoveryOK") is True
            and active_events[0].get("reconciled") is True
            and active_events[0].get("activeLeaseBefore") is True
            and active_events[0].get("activeLeaseAfter") is True
            and active_events[0].get("activeFilesAfter") is True
            and active_events[0].get("recoveryInspectionState") == "absent",
        "baselineAfterCommit": stage_clean(diag) and not stage_markers(active_f.cache)
            and stage_clean(active_report.get("stagingDiagnostics") or {}),
        "reader": active_read_proc.returncode == 0 and active_read.get("ok") is True
            and active_read.get("rows") == expected_plain_machine_rows(ROWS),
        "close": close_resp.get("ok") is True,
    }
    check("L same-process recovery during an active writer preserves its lease and files, and the writer commits",
          all(active_conditions.values()),
          {"failed": [k for k, v in active_conditions.items() if not v],
           "conditions": active_conditions, "events": active_events, "writer": wr,
           "errors": active_errs, "reader": active_read.get("rows")})

    # --- Direct nested staging registration: marker survives until the final release ---
    nested_f = Fixture(mad, work, "L-nested-stage")
    clean_cache(nested_f)
    nested_generation = str(uuid.uuid4())
    nested = {}
    with StagingSession(harness, nested_f.case, nested_f.home, {}, "L-nested-stage") as session:
        for step, cmd in [("begin1", "stage-begin"), ("begin2", "stage-begin"),
                          ("end1", "stage-end"), ("end2", "stage-end"), ("end3", "stage-end")]:
            nested[step] = session.request(
                cmd, cache=str(nested_f.cache), generation=nested_generation)
    nested_report = read_report(session)
    nested_marker = nested_f.cache / f".mad-stage-{nested_generation}"
    nested_conditions = {
        "begin1": nested["begin1"].get("ok") is True and nested["begin1"].get("markerExists") is True
            and (nested["begin1"].get("diagnostics") or {}).get("activeStageTotal") == 1
            and nested_generation in (nested["begin1"].get("diagnostics") or {}).get("protectedGenerations", []),
        "begin2": nested["begin2"].get("ok") is True and nested["begin2"].get("markerExists") is True
            and (nested["begin2"].get("diagnostics") or {}).get("activeStageTotal") == 2,
        "end1KeepsMarker": nested["end1"].get("ok") is True and nested["end1"].get("markerExists") is True
            and (nested["end1"].get("diagnostics") or {}).get("activeStageTotal") == 1
            and nested_generation in (nested["end1"].get("diagnostics") or {}).get("protectedGenerations", []),
        "end2RemovesMarker": nested["end2"].get("ok") is True and nested["end2"].get("markerExists") is False
            and not nested_marker.exists()
            and (nested["end2"].get("diagnostics") or {}).get("activeStageTotal") == 0
            and nested_generation not in (nested["end2"].get("diagnostics") or {}).get("protectedGenerations", []),
        "end3Idempotent": nested["end3"].get("ok") is True and nested["end3"].get("markerExists") is False
            and (nested["end3"].get("diagnostics") or {}).get("activeStageTotal") == 0
            and stage_clean(nested["end3"].get("diagnostics") or {}),
        "reportBaseline": stage_clean(nested_report.get("stagingDiagnostics") or {}),
    }
    check("L nested staging registrations keep the physical marker and protection until the final release",
          all(nested_conditions.values()),
          {"failed": [k for k, v in nested_conditions.items() if not v],
           "conditions": nested_conditions,
           "responses": {k: {"ok": v.get("ok"), "marker": v.get("markerExists"),
                             "diagnostics": v.get("diagnostics")} for k, v in nested.items()}})

    # --- Preview promotion: repeated in-process promotions balance staging and retain current/previous ---
    promotion = Fixture(mad, work, "L-promotion")
    clean_cache(promotion)
    promo_steps = []
    with ServeHarness(harness, promotion.case, promotion.home, writer_spec(promotion.doc), "L-promotion") as serve:
        opened = serve.request("open", {"path": str(promotion.doc.resolve())})
        handle = (opened.get("result") or {}).get("handle")
        for index in range(1, 4):
            layout = serve.request("layout-model", {"handle": handle}).get("result") or {}
            detail = next(s for s in layout.get("sections", []) if s.get("title") == "Report Detail")
            edit = serve.request("set-section", {"handle": handle, "section": detail["id"],
                                                 "height": detail["height"] + index})
            update_source_label(promotion, f"L_PROMO_{index}")
            preview = serve.request("refresh", {"handle": handle})
            saved = serve.request("write", {"handle": handle, "out": str(promotion.doc.resolve())})
            receipt, errs = verify_publication(
                promotion, f"L-promotion-{index}", expected_parameterized=False, expect_nodes=[])
            promo_steps.append({
                "edit": edit,
                "preview": preview,
                "saved": saved,
                "receipt": receipt,
                "errors": errs,
                "previewGeneration": (preview.get("result") or {}).get("generation"),
                "activeStageMarkers": stage_markers(promotion.cache),
            })
            if index == 3:
                promo_final_gen = receipt.get("generation", "")
                promo_final_publication = receipt.get("publicationId", "")
    promo_report = read_report(serve)
    promo_reader_proc, _ = run_reader_cli(harness, promotion, ["result", promotion.doc.name, "--json"],
                                          tag="L-promotion-read")
    promo_reader = d3b.run_json(promo_reader_proc)
    promo_gens = [s["receipt"].get("generation", "") for s in promo_steps]
    promo_conditions = {
        "opened": opened.get("ok") is True,
        "threePromotions": all(
            s["edit"].get("ok") is True and s["preview"].get("ok") is True
            and (s["preview"].get("result") or {}).get("published") is False
            and s["saved"].get("ok") is True and (s["saved"].get("result") or {}).get("promoted") is True
            and not (s["saved"].get("result") or {}).get("promotionError")
            and s["receipt"].get("version") == 3 and not s["errors"]
            and s["receipt"].get("generation") == s["previewGeneration"]
            and not s["activeStageMarkers"]
            for s in promo_steps),
        "distinctPublications": len(set(s["receipt"].get("publicationId") for s in promo_steps)) == 3
            and len(set(promo_gens)) == 3 and all(promo_gens),
        "retention": promo_steps[2]["receipt"].get("generation") == promo_final_gen
            and no_files_present(promotion.cache, promo_gens[:1])
            and all_files_present(promotion.cache, promo_gens[1:3]),
        "reportBaseline": (len(promo_report.get("writerResults") or []) == 3
                           and all(r.get("outcome") == "committed" for r in promo_report.get("writerResults") or [])
                           and stage_clean(promo_report.get("stagingDiagnostics") or {})),
        "reader": (promo_reader_proc.returncode == 0 and promo_reader.get("ok") is True
                   and promo_reader.get("rows") == expected_plain_machine_rows(
                       rows_with_first_label("L_PROMO_3"))
                   and promo_reader.get("generation") == promo_final_gen),
    }
    check("L preview promotion: three in-process promotions keep staging baseline, prune obsolete generations and preserve current/previous",
          all(promo_conditions.values()),
          {"failed": [k for k, v in promo_conditions.items() if not v],
           "conditions": promo_conditions,
           "steps": [{"preview": (s["preview"].get("result") or {}).get("generation"),
                      "promoted": (s["saved"].get("result") or {}).get("promoted"),
                      "errors": s["errors"]} for s in promo_steps],
           "report": promo_report.get("stagingDiagnostics")})

    # --- Shipping v1/v2 regression controls for the shared publication primitives ---
    ship = Fixture(mad, work, "L-shipping-v12")
    clean_cache(ship)
    ship_steps = []
    for index in range(1, 4):
        update_source_label(ship, f"L_SHIP_{index}")
        proc = mad.run(["refresh", ship.doc.name, "--json"], ship.case, ship.home)
        receipt = json.loads((ship.cache / "generation.json").read_text(encoding="utf-8")) \
            if (ship.cache / "generation.json").exists() else {}
        read_proc = mad.run(["result", ship.doc.name, "--json"], ship.case, ship.home)
        payload = d3b.run_json(read_proc)
        ship_steps.append({
            "refresh": proc.returncode,
            "version": receipt.get("version"),
            "receipt": receipt,
            "read": read_proc.returncode,
            "rows": payload.get("rows"),
            "markers": stage_markers(ship.cache),
        })
    ship_composed = Fixture(mad, work, "L-shipping-composed", composed=True)
    clean_cache(ship_composed)
    update_composed_source(ship_composed, "321.00")
    ship_comp_proc = mad.run(["refresh", ship_composed.doc.name, "--json"], ship_composed.case, ship_composed.home)
    ship_comp_receipt = json.loads((ship_composed.cache / "generation.json").read_text(encoding="utf-8")) \
        if (ship_composed.cache / "generation.json").exists() else {}
    ship_comp_read_proc = mad.run(["result", ship_composed.doc.name, "--json"],
                                  ship_composed.case, ship_composed.home)
    ship_comp_payload = d3b.run_json(ship_comp_read_proc)
    ship_conditions = {
        "threeRefreshes": all(
            s["refresh"] == 0 and s["version"] in (1, 2) and s["read"] == 0
            and s["rows"] == expected_plain_machine_rows(rows_with_first_label(f"L_SHIP_{i + 1}"))
            and not s["markers"]
            and s["receipt"].get("version") in (1, 2)
            for i, s in enumerate(ship_steps)),
        "composed": ship_comp_proc.returncode == 0 and ship_comp_receipt.get("version") in (1, 2)
            and ship_comp_read_proc.returncode == 0 and ship_comp_payload.get("ok") is True
            and ship_comp_payload.get("rows") == [[1, "321.00", "2.00", 5],
                                                  [2, "250.00", "3.00", -2],
                                                  [3, "50.00", "4.00", 10]]
            and not stage_markers(ship_composed.cache),
    }
    check("L shipping mad keeps emitting and reading v1/v2 publications across repeated ordinary and composed refreshes without staging leftovers",
          all(ship_conditions.values()),
          {"failed": [k for k, v in ship_conditions.items() if not v],
           "steps": [{"refresh": s["refresh"], "version": s["version"], "read": s["read"],
                      "markers": s["markers"]} for s in ship_steps],
           "composed": {"refresh": ship_comp_proc.returncode,
                        "version": ship_comp_receipt.get("version"),
                        "read": ship_comp_read_proc.returncode,
                        "rows": ship_comp_payload.get("rows")}})


# ---------------------------------------------------------------------------
# N: cache namespace stability and filesystem case policy controls
# ---------------------------------------------------------------------------

def section_namespace(mad, harness, work):
    fixture = Fixture(mad, work, "N-namespace")

    def inspect_cache_dir(doc_name: str):
        proc = fixture.run(["inspect", doc_name, "--json"])
        payload = d3b.run_json(proc)
        path_text = None
        if isinstance(payload, dict):
            cache = payload.get("cache")
            if isinstance(cache, dict) and isinstance(cache.get("path"), str):
                path_text = cache["path"]
        cache_dir = Path(path_text).parent.resolve() if path_text else None
        return proc, payload, cache_dir

    original = fixture.doc.read_bytes()
    p0, pay0, dir0 = inspect_cache_dir(fixture.doc.name)
    expected_dir = fixture.cache.resolve()
    check("N shipping inspect reports the fixture publication namespace",
          p0.returncode == 0 and dir0 == expected_dir,
          {"rc": p0.returncode, "payload": pay0, "dir": str(dir0), "expected": str(expected_dir)})
    atomic_tmp = fixture.case / ".Doc.atomic-replace.mad"
    atomic_tmp.write_bytes(original)
    os.replace(atomic_tmp, fixture.doc)
    p1, pay1, dir1 = inspect_cache_dir(fixture.doc.name)
    check("N cache namespace stays stable across same-path atomic document replacement",
          p1.returncode == 0 and dir1 == dir0 == expected_dir
          and (fixture.cache / "generation.json").is_file(),
          {"rc": p1.returncode, "payload": pay1, "before": str(dir0), "after": str(dir1)})

    # Independent filesystem case-policy controls: on a case-insensitive volume,
    # alternate-case spellings must fold to the same namespace; on a
    # case-sensitive volume, distinct spellings must keep distinct namespaces
    # and remain stable under atomic replacement.
    probe = fixture.case / "CaseProbe.tmp"
    probe.write_bytes(b"probe")
    alternate_probe = fixture.case / "cASEpROBE.TMP"
    case_insensitive = alternate_probe.exists()
    try:
        probe.unlink()
    except OSError:
        pass
    if case_insensitive:
        alternate_doc = fixture.case / "dOC.MAD"
        check("N case-insensitive volume exposes the alternate document spelling",
              alternate_doc.exists(), str(alternate_doc))
        p2, pay2, dir2 = inspect_cache_dir(alternate_doc.name)
        check("N case-insensitive volume folds alternate spelling to the same namespace",
              p2.returncode == 0 and dir2 == dir0,
              {"rc": p2.returncode, "payload": pay2, "dir": str(dir2), "expected": str(dir0)})
    else:
        lower_doc = fixture.case / "doc.mad"
        shutil.copyfile(fixture.doc, lower_doc)
        p3, pay3, dir3 = inspect_cache_dir(lower_doc.name)
        check("N case-sensitive volume keeps distinct spellings in distinct namespaces",
              p3.returncode == 0 and dir3 is not None and dir3 != dir0 and dir3 != expected_dir,
              {"rc": p3.returncode, "payload": pay3, "lower": str(dir3), "upper": str(dir0)})
        lower_bytes = lower_doc.read_bytes()
        lower_tmp = fixture.case / ".doc.atomic-replace.mad"
        lower_tmp.write_bytes(lower_bytes)
        os.replace(lower_tmp, lower_doc)
        p4, pay4, dir4 = inspect_cache_dir(lower_doc.name)
        check("N case-sensitive alternate spelling namespace stays stable across atomic replacement",
              p4.returncode == 0 and dir4 == dir3,
              {"rc": p4.returncode, "payload": pay4, "before": str(dir3), "after": str(dir4)})

    # Mount-boundary fixture: report directly inside a mounted volume whose case
    # policy is opposite its parent.  Linux privileged containers can build real
    # vfat (case-insensitive) and root-fs/bind (case-sensitive) mounts; other
    # environments skip this OS-level fixture while the controls above still run.
    if sys.platform.startswith("linux") and hasattr(os, "geteuid") and os.geteuid() == 0 and \
            shutil.which("mount") and shutil.which("mkfs.vfat"):
        # The container's own /tmp is a case-sensitive root filesystem; a host
        # bind-mounted work directory may inherit a case-insensitive host volume.
        mount_root = Path(tempfile.mkdtemp(prefix="mad-mount-boundary-", dir="/tmp"))
        vfat_img = mount_root / "vfat.img"
        with open(vfat_img, "wb") as handle:
            handle.truncate(64 * 1024 * 1024)
        mkfs = subprocess.run(["mkfs.vfat", "-F", "32", str(vfat_img)], capture_output=True, text=True)
        vfat_mount = mount_root / "vfat-mount"
        vfat_mount.mkdir()
        mounted_vfat = False
        bind_source = mount_root / "case-sensitive-bind-source"
        bind_source.mkdir()
        bind_mount = vfat_mount / "ChildMount"
        mounted_bind = False
        mount_env = dict(os.environ)
        try:
            if mkfs.returncode == 0:
                attach = subprocess.run(["mount", "-t", "vfat", "-o", "loop", str(vfat_img), str(vfat_mount)],
                                        capture_output=True, text=True)
                mounted_vfat = attach.returncode == 0
            if mounted_vfat:
                # Verify the fixture really has opposite policies before exercising the engine.
                vfat_probe = vfat_mount / "CaseProbe.tmp"
                vfat_probe.write_bytes(b"probe")
                vfat_insensitive = (vfat_mount / "cASEpROBE.TMP").exists()
                vfat_probe.unlink()
                bind_probe = bind_source / "CaseProbe.tmp"
                bind_probe.write_bytes(b"probe")
                bind_sensitive = not (bind_source / "cASEpROBE.TMP").exists()
                bind_probe.unlink()
                bind_mount.mkdir(exist_ok=True)
                bind_attach = subprocess.run(["mount", "--bind", str(bind_source), str(bind_mount)],
                                             capture_output=True, text=True)
                mounted_bind = bind_attach.returncode == 0
                if mounted_bind:
                    # Direction 1: parent case-sensitive (root fs), report directly in
                    # the mounted case-insensitive vfat root.
                    ins_dir = vfat_mount
                    ins_doc = ins_dir / "CaseDoc.mad"
                    ins_doc.write_bytes(fixture.doc.read_bytes())
                    shutil.copyfile(fixture.source, ins_dir / fixture.source.name)
                    ins_home = mount_root / "home-insensitive"
                    (ins_home / "tmp").mkdir(parents=True)
                    (ins_home / "Library" / "Caches").mkdir(parents=True)

                    def inspect_ins(name, cwd, home):
                        proc = subprocess.run([str(mad.binary), "inspect", name, "--json"], cwd=str(cwd),
                                              env=mad.env(home), input="", capture_output=True, text=True,
                                              timeout=120)
                        payload = d3b.run_json(proc)
                        path_text = None
                        if isinstance(payload, dict):
                            cache_obj = payload.get("cache")
                            if isinstance(cache_obj, dict) and isinstance(cache_obj.get("path"), str):
                                path_text = cache_obj["path"]
                        return proc, payload, (Path(path_text).parent.resolve() if path_text else None)

                    p_ins1, pay_ins1, dir_ins1 = inspect_ins(ins_doc.name, ins_dir, ins_home)
                    p_ins2, pay_ins2, dir_ins2 = inspect_ins("cASEdOC.MAD", ins_dir, ins_home)
                    refresh_ins = subprocess.run([str(mad.binary), "refresh", ins_doc.name, "--json"],
                                                 cwd=str(ins_dir), env=mad.env(ins_home), input="",
                                                 capture_output=True, text=True, timeout=180)
                    refresh_pay = d3b.run_json(refresh_ins)
                    ins_result = subprocess.run([str(mad.binary), "result", ins_doc.name, "--json"],
                                                cwd=str(ins_dir), env=mad.env(ins_home), input="",
                                                capture_output=True, text=True, timeout=120)
                    ins_result_pay = d3b.run_json(ins_result)
                    ins_bytes = ins_doc.read_bytes()
                    ins_tmp = ins_dir / ".CaseDoc.atomic.mad"
                    ins_tmp.write_bytes(ins_bytes)
                    os.replace(ins_tmp, ins_doc)
                    p_ins3, pay_ins3, dir_ins3 = inspect_ins(ins_doc.name, ins_dir, ins_home)
                    check("N mount boundary: parent case-sensitive, report directly in case-insensitive mount converges aliases and keeps atomic identity",
                          vfat_insensitive and bind_sensitive
                          and p_ins1.returncode == 0 and dir_ins1 is not None
                          and p_ins2.returncode == 0 and dir_ins2 == dir_ins1
                          and p_ins3.returncode == 0 and dir_ins3 == dir_ins1
                          and refresh_ins.returncode == 0 and refresh_pay.get("ok") is True
                          and refresh_pay.get("published") is True
                          and ins_result.returncode == 0 and ins_result_pay.get("ok") is True
                          and ins_result_pay.get("rows") == expected_plain_machine_rows(ROWS),
                          {"vfatInsensitive": vfat_insensitive, "bindSensitive": bind_sensitive,
                           "dirs": [str(dir_ins1), str(dir_ins2), str(dir_ins3)],
                           "inspect": pay_ins1, "refreshRc": refresh_ins.returncode,
                           "refresh": refresh_pay})

                    # Direction 2: parent case-insensitive (vfat), mounted child case-sensitive (root fs bind).
                    child_doc = bind_mount / "CaseDoc.mad"
                    child_alias = bind_mount / "caseDoc.mad"
                    child_doc.write_bytes(fixture.doc.read_bytes())
                    child_alias.write_bytes(fixture.doc.read_bytes())
                    shutil.copyfile(fixture.source, bind_mount / fixture.source.name)
                    child_home = mount_root / "home-sensitive"
                    (child_home / "tmp").mkdir(parents=True)
                    (child_home / "Library" / "Caches").mkdir(parents=True)
                    p_ch1, pay_ch1, dir_ch1 = inspect_ins(child_doc.name, bind_mount, child_home)
                    p_ch2, pay_ch2, dir_ch2 = inspect_ins(child_alias.name, bind_mount, child_home)
                    refresh_ch = subprocess.run([str(mad.binary), "refresh", child_doc.name, "--json"],
                                                cwd=str(bind_mount), env=mad.env(child_home), input="",
                                                capture_output=True, text=True, timeout=180)
                    refresh_ch_pay = d3b.run_json(refresh_ch)
                    ch_result = subprocess.run([str(mad.binary), "result", child_doc.name, "--json"],
                                               cwd=str(bind_mount), env=mad.env(child_home), input="",
                                               capture_output=True, text=True, timeout=120)
                    ch_result_pay = d3b.run_json(ch_result)
                    ch_bytes = child_doc.read_bytes()
                    ch_tmp = bind_mount / ".CaseDoc.atomic.mad"
                    ch_tmp.write_bytes(ch_bytes)
                    os.replace(ch_tmp, child_doc)
                    p_ch3, pay_ch3, dir_ch3 = inspect_ins(child_doc.name, bind_mount, child_home)
                    # Lowercase alias must resolve to its own file inside the case-sensitive child,
                    # while the mount-point name resolves through the case-insensitive vfat parent.
                    mountpoint_alias_visible = (vfat_mount / "cHILDmOUNT" / "CaseDoc.mad").exists()
                    child_sensitive = not (bind_mount / "cASEDOC.MAD").exists()
                    check("N mount boundary: parent case-insensitive, report directly in case-sensitive mount keeps distinct siblings and atomic identity",
                          vfat_insensitive and child_sensitive and mountpoint_alias_visible
                          and p_ch1.returncode == 0 and p_ch2.returncode == 0
                          and dir_ch1 is not None and dir_ch2 is not None and dir_ch1 != dir_ch2
                          and p_ch3.returncode == 0 and dir_ch3 == dir_ch1
                          and refresh_ch.returncode == 0 and refresh_ch_pay.get("ok") is True
                          and refresh_ch_pay.get("published") is True
                          and ch_result.returncode == 0 and ch_result_pay.get("ok") is True
                          and ch_result_pay.get("rows") == expected_plain_machine_rows(ROWS),
                          {"vfatInsensitive": vfat_insensitive, "childSensitive": child_sensitive,
                           "mountpointAlias": mountpoint_alias_visible,
                           "dirs": [str(dir_ch1), str(dir_ch2), str(dir_ch3)],
                           "refreshRc": refresh_ch.returncode, "refresh": refresh_ch_pay})
                else:
                    skip("N mount boundary fixtures", "bind mount failed: " + (bind_attach.stderr or "")[:200])
            else:
                skip("N mount boundary fixtures",
                     "vfat mount unavailable: " + ((attach.stderr if 'attach' in locals() else mkfs.stderr) or "")[:200])
        finally:
            if mounted_bind:
                subprocess.run(["umount", str(bind_mount)], capture_output=True, text=True)
            if mounted_vfat:
                subprocess.run(["umount", str(vfat_mount)], capture_output=True, text=True)
            shutil.rmtree(mount_root, ignore_errors=True)
    else:
        skip("N mount boundary real fixtures", "requires privileged Linux container with mkfs.vfat")


# ---------------------------------------------------------------------------
# X: cost and responsiveness (including multi-GB scaling)
# ---------------------------------------------------------------------------

def stream_sha256(path: Path, chunk: int = 1 << 20) -> tuple[str, int]:
    digest = hashlib.sha256()
    total = 0
    with open(path, "rb") as handle:
        while True:
            block = handle.read(chunk)
            if not block:
                break
            total += len(block)
            digest.update(block)
    return digest.hexdigest(), total


def verify_large_publication(fixture: Fixture, label: str, expected_rows: int) -> tuple[dict, list[str]]:
    errors = []
    cache = fixture.cache
    receipt_path = cache / "generation.json"
    errors.extend(canonical_checks(receipt_path))
    receipt = json.loads(receipt_path.read_text(encoding="utf-8")) if receipt_path.exists() else {}
    if receipt.get("version") != 3 or receipt.get("rowCount") != expected_rows:
        errors.append(f"receipt version/rowCount mismatch: {receipt.get('version')}/{receipt.get('rowCount')}")
    gen = receipt.get("generation", "")
    row_path = cache / f"{gen}.maddb"
    map_path = cache / f"{gen}.mdcache"
    if not row_path.is_file() or not map_path.is_file():
        errors.append("large row or map file missing")
        return receipt, errors
    integrity = receipt.get("integrity") or {}
    size = row_path.stat().st_size
    if size != integrity.get("rowFileBytes"):
        errors.append(f"row size {size} != declared {integrity.get('rowFileBytes')}")
    row_sha, read_bytes = stream_sha256(row_path)
    if row_sha != integrity.get("rowFileSha256") or read_bytes != size:
        errors.append("large row digest mismatch")
    map_bytes = map_path.read_bytes()
    if len(map_bytes) != integrity.get("columnMapBytes") or sha256_bytes(map_bytes) != integrity.get("columnMapSha256"):
        errors.append("large map integrity mismatch")
    try:
        pl = plistlib.loads(map_bytes)
        marker = pl.get("madPublication") or {}
        if marker.get("publicationId") != receipt.get("publicationId") or marker.get("entryGeneration") != gen:
            errors.append("large map marker mismatch")
        if pl.get("rowCounter") != expected_rows:
            errors.append("large map rowCounter mismatch")
    except Exception as exc:
        errors.append(f"large map unreadable: {exc}")
    try:
        con = sqlite3.connect(f"file:{row_path}?mode=ro", uri=True)
        table_name = "t" + str(pl.get("tag"))
        count = con.execute('SELECT COUNT(*) FROM "%s"' % table_name).fetchone()[0]
        con.close()
        if count != expected_rows:
            errors.append(f"large SQLite count {count} != {expected_rows}")
    except Exception as exc:
        errors.append(f"large SQLite check failed: {exc}")
    stable = stable_map(fixture)
    if stable.is_file():
        try:
            smarker = plistlib.loads(stable.read_bytes()).get("madPublication") or {}
            if smarker.get("publicationId") != receipt.get("publicationId"):
                errors.append("stable map marker mismatch after large publish")
        except Exception as exc:
            errors.append(f"stable map unreadable: {exc}")
    else:
        errors.append("stable map missing after large publish")
    for path in cache.iterdir():
        if path.name.startswith(".mad-stage-") or path.name.startswith(".mad-receipt-") or path.name.startswith(".mad-stable-"):
            errors.append(f"leftover temporary {path.name}")
    return receipt, errors


def section_scaling(mad: d3b.Mad, harness: Harness, work: Path):
    blob_bytes = int(os.environ.get("MAD_R10D4_SCALING_BLOB_BYTES", "8192"))
    large_rows = int(os.environ.get("MAD_R10D4_SCALING_ROWS", "135000"))
    measurements = {
        "hardware": {
            "platform": sys.platform,
            "machine": os.uname().machine if hasattr(os, "uname") else "",
            "cpuCount": os.cpu_count(),
        },
        "parameters": {"blobBytes": blob_bytes, "largeRows": large_rows},
    }

    # Small publication metrics.
    small = Fixture(mad, work, "X-small")
    clean_cache(small)
    sp, srep = run_writer_refresh(harness, small, "x-small-write")
    sres = first_writer_result(srep)
    sreceipt, serrs = verify_publication(small, "X-small", expected_parameterized=False, expect_nodes=[])
    small_row_bytes = sreceipt.get("integrity", {}).get("rowFileBytes", 0) if sreceipt else 0
    small_rss = srep.get("maxRSSKiB", 0)
    measurements["small"] = {
        "rc": sp.returncode, "bytes": small_row_bytes,
        "preparationSeconds": sres.get("preparationSeconds"),
        "lockWaitSeconds": sres.get("lockWaitSeconds"),
        "lockHoldSeconds": sres.get("lockHoldSeconds"),
        "maxRSSKiB": small_rss,
        "resultBytesDigested": sres.get("resultBytesDigested"),
    }
    check("X small publication baseline metrics collected",
          sp.returncode == 0 and sres.get("outcome") == "committed" and not serrs
          and sres.get("lockHoldSeconds", 0) > 0 and sres.get("preparationSeconds", 0) > 0,
          measurements["small"])

    # Large fixture: publish a small base A, bulk insert rows into the source, then publish B while
    # pausing deterministically inside streaming hashing (outside the shared lock).
    large = Fixture(mad, work, "X-large")
    clean_cache(large)
    ap, arep = run_writer_refresh(harness, large, "x-large-base")
    areceipt, aerrs = verify_publication(large, "X-large-base", expected_parameterized=False, expect_nodes=[])
    con = sqlite3.connect(str(large.source), timeout=120)
    con.execute("PRAGMA journal_mode=OFF")
    con.execute("PRAGMA synchronous=OFF")
    con.execute(
        "WITH RECURSIVE c(i) AS (SELECT 13 UNION ALL SELECT i + 1 FROM c WHERE i < ?) "
        "INSERT INTO ledger SELECT i, CASE WHEN i % 2 THEN 'North' ELSE 'South' END, "
        "'label-' || printf('%08d', i) || '-' || hex(randomblob(?)), i % 7, printf('%d.00', i), "
        "'note-' || printf('%08d', i) FROM c",
        (large_rows + 6, blob_bytes))
    con.commit()
    con.close()
    expected_row_bytes_min = large_rows * (blob_bytes * 2)
    readyH = large.case / "readyHash"
    goH = large.case / "goHash"
    writer_large = {**WRITER_A, "interlocks": [
        {"stage": "digest_row_hashing", "after": 1, "action": "touch_file", "file": str(readyH)},
        {"stage": "digest_row_hashing", "after": 1, "action": "wait_file", "file": str(goH), "timeout": 300},
    ]}
    wall_start = time.time()
    lw = spawn_writer(harness, large, writer_spec(large.doc, writer_large),
                      ["refresh", large.doc.name, "--json"], "x-large-B")
    mid_hash = wait_for_file(readyH, 300)
    wall_to_hash = time.time() - wall_start
    receipt_during = json.loads((large.cache / "generation.json").read_text(encoding="utf-8")) \
        if (large.cache / "generation.json").exists() else {}
    writer_alive_mid = lw["proc"].poll() is None
    srv_trace = large.case / "trace-x-large-read.tsv"
    srv_trace.write_text("", encoding="utf-8")
    read_start = time.time()
    rp = subprocess.run(
        [str(harness.binary), "--spec", str(large.case / "spec-x-large-read.json"),
         "--report", str(large.case / "report-x-large-read.json"), "--",
         "result", large.doc.name, "--json"],
        cwd=str(large.case), env=harness.env(large.home, {"MAD_CLI_TEST_TRACE": str(srv_trace)}),
        input="", capture_output=True, text=True, timeout=180) if False else None
    # Build the reader spec before invoking it.
    reader_large = reader_spec(large.doc)
    (large.case / "spec-x-large-read.json").write_text(json.dumps(reader_large), encoding="utf-8")
    read_start = time.time()
    rp = subprocess.run(
        [str(harness.binary), "--spec", str(large.case / "spec-x-large-read.json"),
         "--report", str(large.case / "report-x-large-read.json"), "--",
         "result", large.doc.name, "--json"],
        cwd=str(large.case), env=harness.env(large.home, {"MAD_CLI_TEST_TRACE": str(srv_trace)}),
        input="", capture_output=True, text=True, timeout=180)
    reader_seconds = time.time() - read_start
    read_payload = d3b.run_json(rp)
    receipt_still_a = json.loads((large.cache / "generation.json").read_text(encoding="utf-8")).get("publicationId") \
        if (large.cache / "generation.json").exists() else None
    writer_alive_after_reader = lw["proc"].poll() is None
    goH.write_text("go", encoding="utf-8")
    lproc, lrep, lout, lerr = finish_writer(lw, timeout=900)
    wall_total = time.time() - wall_start
    lres = first_writer_result(lrep)
    large_rss = lrep.get("maxRSSKiB", 0)
    lreceipt, lerrs = verify_large_publication(large, "X-large", large_rows)
    actual_row_bytes = lreceipt.get("integrity", {}).get("rowFileBytes", 0) if lreceipt else 0
    measurements["large"] = {
        "rc": lproc.returncode, "bytes": actual_row_bytes,
        "preparationSeconds": lres.get("preparationSeconds"),
        "lockWaitSeconds": lres.get("lockWaitSeconds"),
        "lockHoldSeconds": lres.get("lockHoldSeconds"),
        "maxRSSKiB": large_rss,
        "resultBytesDigested": lres.get("resultBytesDigested"),
        "wallSecondsToHash": wall_to_hash,
        "wallSecondsTotal": wall_total,
        "readerSecondsDuringHash": reader_seconds,
        "readerTrace": trace_events(srv_trace)[:200],
        "writerAliveMidHash": writer_alive_mid,
        "writerAliveAfterReader": writer_alive_after_reader,
        "receiptDuringRead": receipt_still_a,
    }
    expect_multi_gb = large_rows >= 135000 and blob_bytes >= 8192
    min_bytes_required = 2 * 1024 ** 3 if expect_multi_gb else max(1, expected_row_bytes_min // 2)
    check("X multi-GB publication commits with independent canonical, map, row digest and SQLite count checks",
          ap.returncode == 0 and not aerrs and mid_hash and lproc.returncode == 0
          and lres.get("outcome") == "committed" and not lerrs
          and actual_row_bytes >= min_bytes_required
          and lreceipt.get("rowCount") == large_rows,
          {"rc": lproc.returncode, "errors": lerrs[:4], "bytes": actual_row_bytes,
           "expectedMin": expected_row_bytes_min, "result": lres, "stderr": lerr[:300]})
    check("X verified selection of the previous publication progresses while hashing is paused outside the lock",
          mid_hash and writer_alive_mid and writer_alive_after_reader
          and receipt_during.get("publicationId") == areceipt.get("publicationId")
          and receipt_still_a == areceipt.get("publicationId")
          and rp.returncode == 0 and read_payload.get("ok") is True
          and read_payload.get("rows") == expected_plain_machine_rows(ROWS)
          and read_payload.get("generation") == areceipt.get("generation")
          and "source-open" not in trace_events(srv_trace)
          and reader_seconds < max(5.0, (lres.get("preparationSeconds") or 0) / 2),
          {"aliveMid": writer_alive_mid, "aliveAfter": writer_alive_after_reader,
           "receiptDuring": receipt_during.get("publicationId"), "base": areceipt.get("publicationId"),
           "readerRc": rp.returncode, "readerSeconds": reader_seconds,
           "prep": lres.get("preparationSeconds"), "payload": read_payload})
    small_lock = sres.get("lockHoldSeconds") or 0.0
    large_lock = lres.get("lockHoldSeconds") or 0.0
    large_prep = lres.get("preparationSeconds") or 0.0
    check("X publication lock hold stays small and independent of row-file size while preparation scales",
          large_lock > 0 and large_lock < 0.5 and large_lock < max(0.05, large_prep / 10.0)
          and large_prep > small_lock and large_lock < max(0.05, small_lock * 20.0 + 0.02)
          and large_rss > 0 and large_rss < max(small_rss * 8, 512 * 1024) + 64 * 1024,
          {"smallLockHold": small_lock, "largeLockHold": large_lock, "largePrep": large_prep,
           "smallRSSKiB": small_rss, "largeRSSKiB": large_rss, "bytes": actual_row_bytes})

    # Cancellation while hashing a large result: bounded latency, no commit, cleanup.
    cancel_delay = min(0.05, max(0.002, large_prep * 0.25))
    measurements["cancelDelaySeconds"] = cancel_delay
    cstart = time.time()
    cp, crep = run_writer_refresh(harness, large, "x-large-cancel", writer={
        **WRITER_A, "cancelAfterPollSeconds": cancel_delay}, timeout=900)
    cwall = time.time() - cstart
    cres = first_writer_result(crep)
    creceipt = json.loads((large.cache / "generation.json").read_text(encoding="utf-8"))
    measurements["cancelDuringHash"] = {
        "rc": cp.returncode, "wallSeconds": cwall,
        "preparationSeconds": cres.get("preparationSeconds"),
        "cancelled": cres.get("cancelled"), "outcome": cres.get("outcome"),
        "error": cres.get("error"),
    }
    stable_marker = plistlib.loads(stable_map(large).read_bytes()).get("madPublication", {})
    leftovers = [p.name for p in large.cache.iterdir()
                 if p.name.startswith(".mad-stage-") or p.name.startswith(".mad-receipt-")
                 or p.name.startswith(".mad-stable-")]
    check("X cancellation during large-result hashing refuses before commit with bounded latency and cleanup",
          cp.returncode != 0 and cres.get("outcome") == "failed_before_commit"
          and cres.get("cancelled") is True and cres.get("committed") is False
          and (cres.get("error") or {}).get("reason") == "cancelled"
          and creceipt.get("publicationId") == lreceipt.get("publicationId")
          and stable_marker.get("publicationId") == lreceipt.get("publicationId")
          and not leftovers
          and (cres.get("preparationSeconds") or 999) < large_prep * 0.9 + 0.1
          and (cres.get("preparationSeconds") or 0) > 0,
          {"result": cres, "receipt": creceipt.get("publicationId"), "stable": stable_marker,
           "leftovers": leftovers, "wall": cwall, "largePrep": large_prep})
    try:
        from pathlib import Path as _P
        (Path(work) / "X-measurements.json").write_text(json.dumps(measurements, indent=2), encoding="utf-8")
    except Exception:
        pass
    print("X_MEASUREMENTS " + json.dumps(measurements, separators=(",", ":")))

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli/mad"))
    parser.add_argument("--harness", default=os.environ.get("MAD_HARNESS_BIN") or
                        str(Path(__file__).resolve().parents[2] / "Mac/build/mad-cli-test-hooks/mad-verified-delivery-harness"))
    parser.add_argument("--work", default=None)
    parser.add_argument("--sections", default="NRMCFSPXL",
                        help="subset of section letters to run (default: all)")
    args = parser.parse_args()
    mad_bin = Path(args.mad)
    harness_bin = Path(args.harness)
    if not mad_bin.is_file() or not harness_bin.is_file():
        print(f"missing binary: mad={mad_bin} harness={harness_bin}", file=sys.stderr)
        return 2
    mad = d3b.Mad(mad_bin)
    harness = Harness(harness_bin)
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-r10d4-"))
    work.mkdir(parents=True, exist_ok=True)
    sections = args.sections.upper()
    if "N" in sections:
        section_namespace(mad, harness, work)
    if "R" in sections:
        section_real_data(mad, harness, work)
    if "M" in sections:
        section_eligibility_mutation(mad, harness, work)
    if "P" in sections:
        section_production_isolation(mad, harness, work)
    if "C" in sections:
        section_concurrent(mad, harness, work)
    if "F" in sections:
        section_failure_cancellation(mad, harness, work)
    if "S" in sections:
        section_save_promotion(mad, harness, work)
    if "L" in sections:
        section_staging_lifecycle(mad, harness, work)
    if "X" in sections:
        section_scaling(mad, harness, work)
    print(f"\n{PASS} passed, {FAIL} failed")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
