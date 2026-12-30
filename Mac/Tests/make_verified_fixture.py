#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Test-only synthetic receipt-v3 publication builder for the macOS smoke suite.

This script never runs in a shipping configuration.  It reads a genuine
v1/v2 publication produced by the real CLI refresh (template column maps and
row-database layout), independently queries the fixture's SQLite sources for
the expected rows, writes a synthetic receipt-v3 publication into a staging
directory, and reports the expected CSV bytes and JSON rows computed from the
SQLite oracle.  The compiled smoke suite provisions the staged files through
the production owner-private storage helper and injects a test-only
MADVerifiedResultDeliveryProvider.  No writer implementation is added to the
product by this fixture tooling.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import plistlib
import sqlite3
import time
import uuid
from decimal import Decimal
from pathlib import Path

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
CAPABILITIES = [
    "content-integrity-sha-256", "execution-context-binding-v1",
    "execution-definition-digest-v1", "publication-associations-v1",
    "receipt-metadata-sha-256", "row-storage-mad-sqlite-result-v1",
]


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


def csv_field(value) -> str:
    text = "" if value is None else str(value)
    if any(ch in text for ch in ',"\r\n'):
        return '"' + text.replace('"', '""') + '"'
    return text


def expected_csv_bytes(keys, rows) -> bytes:
    lines = [",".join(csv_field(k) for k in keys)]
    for row in rows:
        lines.append(",".join(csv_field(v) for v in row))
    return ("\r\n".join(lines) + "\r\n").encode("utf-8")


def logical_suffix(identifier: str) -> str:
    return identifier.split(".")[-1].strip('"')


def canonical_decimal(text: Decimal) -> str:
    normalized = text.normalize()
    if normalized == normalized.to_integral_value():
        return str(normalized.quantize(Decimal(1)))
    return format(normalized, "f")


def read_amounts(path: Path):
    con = sqlite3.connect(str(path))
    try:
        rows = con.execute("SELECT id, amount FROM amounts").fetchall()
    finally:
        con.close()
    return rows


def build_oracle(request: dict):
    sources = request["sources"]
    invoices_raw = read_amounts(Path(sources["invoices"]))
    rates_raw = read_amounts(Path(sources["rates"]))
    inventory_raw = read_amounts(Path(sources["inventory"]))
    invoices = {int(rid): (None if amount is None else Decimal(str(amount))) for rid, amount in invoices_raw}
    rates = {int(rid): (None if amount is None else Decimal(str(amount))) for rid, amount in rates_raw}
    inventory = {int(rid): amount for rid, amount in inventory_raw}
    ids = sorted(invoices)

    def d2(value):
        return None if value is None else format(value, ".2f")

    def canon(value):
        return None if value is None else canonical_decimal(value)

    storage = {}
    display = {}
    json_rows = {}

    root_storage = []
    root_display = []
    root_json = []
    for rid in ids:
        inv = invoices.get(rid)
        rat = rates.get(rid)
        stock = inventory.get(rid)
        root_storage.append({"id": rid, "invoice_amount": d2(inv), "rate_amount": d2(rat), "stock_amount": stock})
        root_display.append([str(rid), d2(inv) or "", d2(rat) or "", "" if stock is None else str(stock)])
        root_json.append([rid, float(inv) if inv is not None else None,
                          float(rat) if rat is not None else None, stock])
    storage["joined"] = root_storage
    display["joined"] = root_display
    json_rows["joined"] = root_json

    ir_storage = []
    ir_display = []
    ir_json = []
    for rid in ids:
        inv = invoices.get(rid)
        rat = rates.get(rid)
        ir_storage.append({"id": rid, "invoice_amount": d2(inv), "rate_amount": d2(rat)})
        ir_display.append([str(rid), d2(inv) or "", d2(rat) or ""])
        ir_json.append([rid, float(inv) if inv is not None else None,
                        float(rat) if rat is not None else None])
    storage["invoice_rates"] = ir_storage
    display["invoice_rates"] = ir_display
    json_rows["invoice_rates"] = ir_json

    inv_storage = []
    inv_display = []
    inv_json = []
    for rid in sorted(invoices):
        amount = invoices[rid]
        inv_storage.append({"id": rid, "amount": d2(amount)})
        inv_display.append([canon(amount) or "", str(rid)])
        inv_json.append([float(amount) if amount is not None else None, rid])
    storage["invoices"] = inv_storage
    display["invoices"] = inv_display
    json_rows["invoices"] = inv_json

    rates_storage = []
    rates_display = []
    rates_json = []
    for rid in sorted(rates):
        amount = rates[rid]
        rates_storage.append({"id": rid, "amount": d2(amount)})
        rates_display.append([canon(amount) or "", str(rid)])
        rates_json.append([float(amount) if amount is not None else None, rid])
    storage["rates"] = rates_storage
    display["rates"] = rates_display
    json_rows["rates"] = rates_json

    stock_storage = []
    stock_display = []
    stock_json = []
    for rid in sorted(inventory):
        amount = inventory[rid]
        stock_storage.append({"id": rid, "amount": amount})
        stock_display.append(["" if amount is None else str(amount), str(rid)])
        stock_json.append([amount, rid])
    storage["inventory"] = stock_storage
    display["inventory"] = stock_display
    json_rows["inventory"] = stock_json

    return storage, display, json_rows


def display_format_for_role(role: str, identifier: str, value):
    """Format one oracle value the way the data exporter does for this role."""
    suffix = logical_suffix(identifier)
    if value is None:
        return ""
    if role in ("invoices", "rates"):
        if suffix == "amount":
            return format(Decimal(str(value)), ".2f")
        return str(int(value)) if not isinstance(value, str) else value
    if role == "inventory":
        return str(int(value)) if not isinstance(value, str) else value
    if suffix in ("invoice_amount", "rate_amount"):
        return format(Decimal(str(value)), ".2f")
    if suffix == "amount":
        return canonical_decimal(Decimal(str(value)))
    return str(value)


def build_entry(template_entry, template_dir: Path, staging: Path, qid: str, role: str,
                storage_rows: list, publication_id: str, tag: int):
    template_map = template_entry["map"]
    map_plist = dict(template_map)
    physical = list(map_plist["columnKeys"])
    old_tag = map_plist["tag"]
    old_table = f"t{old_tag}"
    template_row = template_entry["rowFile"]
    generation = str(uuid.uuid4()).lower()
    row_path = staging / f"{generation}.maddb"
    row_path.write_bytes(template_row.read_bytes())
    con = sqlite3.connect(str(row_path))
    try:
        identifiers = [map_plist["columns"][p]["identifier"] for p in physical]
        insert_values = []
        for row in storage_rows:
            values = []
            for ident in identifiers:
                suffix = logical_suffix(ident)
                if suffix in row:
                    values.append(row[suffix])
                else:
                    raise RuntimeError(f"role {role} has no value for {ident}")
            insert_values.append(values)
        con.execute(f'DELETE FROM "{old_table}"')
        if insert_values:
            placeholders = ",".join("?" for _ in physical)
            cols_sql = ",".join(f'"{p}"' for p in physical)
            con.executemany(f'INSERT INTO "{old_table}" ({cols_sql}) VALUES ({placeholders})',
                            insert_values)
        new_table = f"t{tag}"
        con.execute(f'ALTER TABLE "{old_table}" RENAME TO "{new_table}"')
        con.commit()
    finally:
        con.close()
    row_bytes = row_path.read_bytes()
    map_plist["tag"] = tag
    map_plist["urlFastCache"] = row_path.name
    map_plist["rowCounter"] = len(storage_rows)
    map_plist["madPublication"] = {
        "schema": "mad-publication-map-marker-v1",
        "publicationId": publication_id,
        "entryGeneration": generation,
        "queryIdentifier": qid,
        "receiptVersion": 3,
    }
    map_bytes = plistlib.dumps(map_plist, fmt=plistlib.FMT_BINARY)
    map_path = staging / f"{generation}.mdcache"
    map_path.write_bytes(map_bytes)
    columns = []
    for p in physical:
        c = map_plist["columns"][p]
        token = TYPE_CODE_TO_TOKEN[c["type"]]
        col = {"key": c["identifier"], "type": token, "encoding": TYPE_TOKEN_ENCODING[token]}
        if token in ("MADDataTypeDecimal", "MADDataTypeNumber") and int(c.get("dataPercision", 0)) > 0:
            col["scale"] = int(c["dataPercision"])
        columns.append(col)
    integrity = {
        "rowFileSha256": hashlib.sha256(row_bytes).hexdigest(),
        "rowFileBytes": len(row_bytes),
        "columnMapSha256": hashlib.sha256(map_bytes).hexdigest(),
        "columnMapBytes": len(map_bytes),
    }
    entry = {
        "generation": generation,
        "queryIdentifier": qid,
        "rowFile": row_path.name,
        "columnMapFile": map_path.name,
        "rowCount": len(storage_rows),
        "columns": columns,
        "integrity": integrity,
    }
    return entry


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--request", required=True)
    parser.add_argument("--report", required=True)
    args = parser.parse_args()
    request = json.loads(Path(args.request).read_text(encoding="utf-8"))
    report = {}
    try:
        document = Path(request["document"])
        cache_dir = Path(request["cache_dir"])
        staging = Path(request["staging_dir"])
        staging.mkdir(parents=True, exist_ok=True)
        for existing in staging.iterdir():
            if existing.is_file():
                existing.unlink()
        genuine = json.loads((cache_dir / "generation.json").read_text(encoding="utf-8"))
        if genuine.get("version") not in (1, 2):
            raise RuntimeError(f"template receipt has no supported version: {genuine.get('version')}")
        facts = request["facts"]
        trusted = facts["trustedContext"]
        publication_id = request.get("publicationId") or str(uuid.uuid4())
        now = int(time.time())
        published_at = request.get("publishedAt") or time.strftime(
            "%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 60))
        executed_at = request.get("executedAt") or time.strftime(
            "%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 360))
        document_sha = hashlib.sha256(document.read_bytes()).hexdigest()
        storage, display, json_rows = build_oracle(request)
        roles = request["roles"]
        empty_roles = set(request.get("empty_roles") or [])
        omit_nodes = {str(x) for x in (request.get("omit_nodes") or [])}

        template_entries = {"0": {"qid": "0", "map": plistlib.load(
            open(cache_dir / genuine["columnMapFile"], "rb")),
            "rowFile": cache_dir / genuine["rowFile"]}}
        for qid, node in sorted((genuine.get("nodes") or {}).items(), key=lambda kv: int(kv[0])):
            template_entries[str(qid)] = {"qid": str(qid), "map": plistlib.load(
                open(cache_dir / node["columnMapFile"], "rb")), "rowFile": cache_dir / node["rowFile"]}

        entries = {}
        for index, (qid, template) in enumerate(template_entries.items()):
            if qid != "0" and qid in omit_nodes:
                continue
            role = roles[qid]
            rows = [] if role in empty_roles else storage[role]
            tag = 6100 + (int(uuid.uuid4().hex[:8], 16) % 100000) + index
            entries[qid] = build_entry(template, cache_dir, staging, qid, role, rows,
                                       publication_id, tag)

        root = entries["0"]
        nodes = {}
        for qid, entry in entries.items():
            if qid == "0":
                continue
            node = dict(entry)
            node["queryIdentifier"] = qid
            nodes[qid] = node

        receipt_sources = []
        for source in facts["sources"]:
            receipt_sources.append({
                "driver": source["driver"],
                "identity": {
                    "scheme": source["identityScheme"],
                    "algorithm": source["identityAlgorithm"],
                    "keyId": source["identityKeyId"],
                    "digest": source["identityDigest"],
                },
            })
        receipt = {
            "version": 3,
            "publication": {"state": "committed"},
            "publicationId": publication_id,
            "queryIdentifier": "0",
            "publishedAt": published_at,
            "execution": {"id": str(uuid.uuid4()), "executedAt": executed_at},
            "documentRevisionSha256": document_sha,
            "executionDefinition": {"scheme": "MAD-EXECUTION-DEFINITION-V1", "digest": facts["definitionDigest"]},
            "executionContext": {
                "scheme": "MAD-EXECUTION-CONTEXT-V1", "scope": "user-local",
                "keyId": trusted["keyId"], "binding": trusted["binding"],
            },
            "rowStorage": {"format": "mad-sqlite-result", "version": 1},
            "requiredCapabilities": CAPABILITIES,
            "integrityAlgorithm": "sha-256",
            "sources": receipt_sources,
            "generation": root["generation"],
            "rowFile": root["rowFile"],
            "columnMapFile": root["columnMapFile"],
            "rowCount": root["rowCount"],
            "columns": root["columns"],
            "integrity": root["integrity"],
            "nodes": nodes,
        }
        receipt_bytes = receipt_file_bytes(receipt)
        (staging / "generation.json").write_bytes(receipt_bytes)

        files = []
        for path in sorted(staging.iterdir()):
            if path.is_file():
                files.append({"name": path.name, "source": str(path)})

        expected = {}
        for qid, template in template_entries.items():
            if qid != "0" and qid in omit_nodes:
                continue
            role = roles[qid]
            keys = [template["map"]["columns"][p]["identifier"]
                    for p in template["map"]["columnKeys"]]
            rows = [] if role in empty_roles else storage[role]
            display_rows = []
            for row in rows:
                display_rows.append([display_format_for_role(role, key, row[logical_suffix(key)])
                                     for key in keys])
            expected[qid] = {
                "role": role,
                "keys": keys,
                "csvBase64": base64.b64encode(expected_csv_bytes(keys, display_rows)).decode("ascii"),
                "rows": display_rows,
                "jsonRows": [] if role in empty_roles else json_rows[role],
            }
        report = {
            "ok": True,
            "publicationId": publication_id,
            "generation": root["generation"],
            "documentSha256": document_sha,
            "files": files,
            "entries": {qid: {"generation": entry["generation"], "rowFile": entry["rowFile"],
                              "columnMapFile": entry["columnMapFile"],
                              "rowCount": entry["rowCount"]}
                        for qid, entry in entries.items()},
            "expected": expected,
        }
    except Exception as exc:  # noqa: BLE001 - test helper reports failure to the suite
        report = {"ok": False, "error": str(exc)}
        Path(args.report).write_text(json.dumps(report), encoding="utf-8")
        return 1
    Path(args.report).write_text(json.dumps(report), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
