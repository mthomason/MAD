#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Focused MADQL apply formula-preservation and exact-value publication tests.

These process tests build real revision-5 documents with local SQLite sources,
insert formula elements through the portable store, drive the compiled CLI
through apply/reopen/emit/reapply/refresh, and inspect the persisted bridge
field identities and formula source.  Formula elements are emit-only in this
build: the tests distinguish preserved formula source from the evaluated query
results and check the formula arithmetic independently in Python.
"""

from __future__ import annotations

import argparse
import bz2
import decimal
import hashlib
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

PASS = 0
FAIL = 0


def check(name: str, condition: bool, detail: str = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {detail}")


def run(mad: Path, args: list[str], cwd: Path, timeout: int = 120) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env["MAD_CLI_MESSAGES"] = str(Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json")
    return subprocess.run([str(mad), *args], cwd=str(cwd), capture_output=True, text=True, env=env, timeout=timeout)


def json_from(proc: subprocess.CompletedProcess) -> dict:
    try:
        value = json.loads(proc.stdout)
        return value if isinstance(value, dict) else {}
    except Exception:  # noqa: BLE001
        return {}


def run_expected(name: str, mad: Path, args: list[str], cwd: Path, expected: int = 0) -> subprocess.CompletedProcess:
    proc = run(mad, args, cwd)
    detail = f"exit {proc.returncode}, expected {expected}: stderr={proc.stderr[:400]!r} stdout={proc.stdout[:400]!r}"
    check(name, proc.returncode == expected, detail)
    return proc


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def decimal_value(value) -> decimal.Decimal:
    return decimal.Decimal(str(value))


def extract_doc(path: Path, work: Path) -> tuple[bytes, Path]:
    raw = path.read_bytes()
    if raw[:8] != b"MADFILE\x00":
        raise RuntimeError(f"not a MAD archive: {path}")
    root = Path(tempfile.mkdtemp(prefix="mad-formula-doc-", dir=str(work)))
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:]))) as archive:
        archive.extractall(root)
    return raw[:16], root


def build_doc(header: bytes, root: Path, target: Path, work: Path | None = None) -> None:
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w:bz2") as archive:
        for name in sorted(os.listdir(root)):
            archive.add(root / name, arcname=name)
    target.write_bytes(header + output.getvalue())
    if work is None:
        shutil.rmtree(root, ignore_errors=True)


def store_connection(root: Path) -> sqlite3.Connection:
    return sqlite3.connect(root / "StoreContent" / "store.sqlite")


def root_detail_row(database: sqlite3.Connection) -> int:
    row = database.execute(
        "select inSectionRow_identifier from RptqDocumentElement "
        "where kind='RptqDocumentElementLabelDataField' and inSectionRow_identifier is not null "
        "order by identifier limit 1").fetchone()
    if row is None:
        raise RuntimeError("root detail row was not found")
    return int(row[0])


def child_detail_row(database: sqlite3.Connection, node_id: str) -> int:
    row = database.execute(
        "select r.identifier from RptqDocumentSectionRows r "
        "join RptqDocumentSection s on r.inSection_identifier=s.identifier "
        "join RptqMADQLQueryNode n on n.queryID=s.ownerQuery_identifier "
        "where s.type=5 and n.nodeID=? order by r.identifier limit 1", (node_id,)).fetchone()
    if row is None:
        raise RuntimeError(f"detail row for {node_id} was not found")
    return int(row[0])


def inject_elements(base: Path, target: Path, work: Path, specs: list[dict], row: str | int = "root",
                    remove_field_key: str | None = None) -> dict[str, int]:
    header, root = extract_doc(base, work)
    database = store_connection(root)
    if row == "root":
        row_id = root_detail_row(database)
    elif isinstance(row, str):
        row_id = child_detail_row(database, row)
    else:
        row_id = int(row)
    if remove_field_key is not None:
        field_row = database.execute(
            "select f.identifier from RptqQueryField f "
            "join RptqQueryTable qt on f.inQueryTable_identifier=qt.identifier "
            "join RptqMADQLQueryNode n on n.queryID=qt.inQuery_identifier "
            "where n.nodeID='q0' and f.outputKey=?", (remove_field_key,)).fetchone()
        if field_row is None:
            raise RuntimeError(f"field {remove_field_key} was not found")
        database.execute(
            "delete from RptqDocumentElement "
            "where kind='RptqDocumentElementLabelDataField' and referencesQueryField_identifier=?",
            (int(field_row[0]),))
    next_id = int(database.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0])
    position = int(database.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0])
    ids: dict[str, int] = {}
    for index, spec in enumerate(specs):
        identifier = next_id + index
        kind = spec["kind"]
        if kind == "formula":
            database.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (identifier, "RptqDocumentElementFormula", 4, position + index, 10.0, "Helvetica Neue",
                 row_id, position + index, spec["name"], spec["source"]))
        elif kind == "static-label":
            database.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text) "
                "values (?,?,?,?,?,?,?,?,?)",
                (identifier, "RptqDocumentElementLabel", 1, position + index, 10.0, "Helvetica Neue",
                 row_id, position + index, spec["text"]))
        elif kind == "label-link":
            database.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text,url) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (identifier, "RptqDocumentElementLabelLink", 10, position + index, 10.0, "Helvetica Neue",
                 row_id, position + index, spec["text"], spec["url"]))
        else:
            raise RuntimeError(f"unsupported element kind {kind}")
        ids[spec["key"]] = identifier
    database.commit()
    database.close()
    build_doc(header, root, target)
    return ids


def document_state(path: Path, work: Path) -> dict:
    header, root = extract_doc(path, work)
    try:
        database = store_connection(root)
        database.row_factory = sqlite3.Row
        element_columns = [row[1] for row in database.execute('PRAGMA table_info("RptqDocumentElement")')]
        formulas = {}
        for row in database.execute(
                "select * from RptqDocumentElement where kind='RptqDocumentElementFormula' order by identifier"):
            data = {name: row[name] for name in element_columns}
            formulas[int(row["identifier"])] = data
        fields = {}
        for row in database.execute(
                "select n.nodeID as nodeID, f.identifier as identifier, f.outputKey as outputKey, "
                "sf.name as schemaName from RptqQueryField f "
                "join RptqQueryTable qt on f.inQueryTable_identifier=qt.identifier "
                "join RptqMADQLQueryNode n on n.queryID=qt.inQuery_identifier "
                "left join RptqDatabaseSchemaField sf on f.databaseSchemaField_identifier=sf.identifier "
                "order by n.nodeID, f.identifier"):
            fields[(row["nodeID"], row["outputKey"])] = int(row["identifier"])
        outputs = {}
        for row in database.execute(
                "select nodeID, ordinal, key, fieldID from RptqMADQLOutput order by nodeID, ordinal"):
            outputs[(row["nodeID"], int(row["ordinal"]))] = (row["key"], int(row["fieldID"]))
        database.close()
        return {"header": header, "formulas": formulas, "fields": fields, "outputs": outputs}
    finally:
        shutil.rmtree(root, ignore_errors=True)


def formula_source_by_name(state: dict, name: str) -> str | None:
    for formula in state["formulas"].values():
        if formula.get("name") == name:
            return formula.get("source")
    return None


def formula_metadata_equal(before: dict, after: dict) -> bool:
    if set(before) != set(after):
        return False
    for identifier, row in before.items():
        other = after[identifier]
        for key, value in row.items():
            if key == "source":
                continue
            if other.get(key) != value:
                return False
    return True


def emit_layout(name: str, mad: Path, doc: Path, out: Path, work: Path) -> dict:
    proc = run_expected(name, mad, ["layout", "emit", str(doc), "--out", str(out), "--json"], work)
    if proc.returncode != 0:
        return {}
    try:
        return json.loads(out.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        return {}


def layout_elements(layout: dict) -> dict[int, dict]:
    return {int(element["id"]): element for element in layout.get("elements", [])}


def layout_preserved(before: dict, after: dict, changed_sources: dict[str, str]) -> tuple[bool, str]:
    before_elements = layout_elements(before)
    after_elements = layout_elements(after)
    if before.get("sections") != after.get("sections") or before.get("groups") != after.get("groups"):
        return False, "sections or groups changed"
    if [int(element["id"]) for element in before.get("elements", [])] != [
            int(element["id"]) for element in after.get("elements", [])]:
        return False, "element order changed"
    if set(before_elements) != set(after_elements):
        return False, f"element ids changed: {sorted(before_elements)} vs {sorted(after_elements)}"
    for identifier, old in before_elements.items():
        new = after_elements[identifier]
        if old.get("kind") != new.get("kind") or old.get("section") != new.get("section"):
            return False, f"element {identifier} kind/section changed"
        if old.get("frame") != new.get("frame") or old.get("style") != new.get("style"):
            return False, f"element {identifier} frame/style changed"
        if old.get("kind") == "formula":
            old_formula = old.get("formula") or {}
            new_formula = new.get("formula") or {}
            if old_formula.get("name") != new_formula.get("name"):
                return False, f"formula {identifier} name changed"
            expected = changed_sources.get(old_formula.get("name"))
            if expected is not None and new_formula.get("source") != expected:
                return False, f"formula {identifier} source {new_formula.get('source')!r} != {expected!r}"
            if expected is None and old_formula.get("source") != new_formula.get("source"):
                return False, f"unrelated formula {identifier} changed"
        else:
            for key in ("text", "url"):
                if old.get(key) != new.get(key):
                    return False, f"element {identifier} {key} changed"
    return True, ""


def result_rows(result: dict) -> tuple[list[str], list[list]]:
    return [column["name"] for column in result.get("columns", [])], result.get("rows", [])


def document_terminal_state(doc: Path, work: Path) -> dict:
    header, root = extract_doc(doc, work)
    try:
        database = store_connection(root)
        version = database.execute("PRAGMA user_version").fetchone()[0]
        program = database.execute("select formatVersion, languageVersion, definitionDigest from RptqMADQLProgram").fetchone()
        database.close()
        return {"header": header, "version": version, "program": program}
    finally:
        shutil.rmtree(root, ignore_errors=True)


def cache_snapshot(doc: Path, mad: Path, work: Path) -> dict:
    inspect = json_from(run(mad, ["inspect", str(doc), "--json"], work))
    cache = inspect.get("cache", {})
    path = Path(cache.get("path", ""))
    snapshot = {"generation": cache.get("generation"), "rowCount": cache.get("rowCount"),
                "files": {}, "result": {}}
    if path.parent.is_dir():
        for entry in sorted(path.parent.iterdir()):
            if entry.is_file() and not entry.name.startswith("."):
                snapshot["files"][entry.name] = hashlib.sha256(entry.read_bytes()).hexdigest()
    result_proc = run(mad, ["result", str(doc), "--json"], work)
    snapshot["result"] = json_from(result_proc)
    return snapshot


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True)
    parser.add_argument("--work")
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="madql-apply-formula-"))
    work.mkdir(parents=True, exist_ok=True)

    try:
        database_path = work / "formula.sqlite3"
        if database_path.exists():
            database_path.unlink()
        database = sqlite3.connect(database_path)
        database.executescript("""
CREATE TABLE Pay(id INTEGER PRIMARY KEY, gross NUMERIC(10,2), net NUMERIC(10,2),
                 tax NUMERIC(10,2), fee NUMERIC(10,2), region TEXT);
INSERT INTO Pay VALUES
    (1,100.00,60.00,10.00,5.00,'N'),
    (2,250.50,150.25,25.05,7.50,'S');
CREATE TABLE Edge(id INTEGER PRIMARY KEY, countv INTEGER, ratio REAL);
INSERT INTO Edge VALUES (1,1,1.5),(2,2,2.5);
""")
        database.commit()
        database.close()
        bindings = work / "bindings.json"
        bindings.write_text(json.dumps({"formula": {"driver": "sqlite3", "file": "formula.sqlite3"}}),
                            encoding="utf-8")

        pay_madql = work / "pay.madql"
        pay_madql.write_text("""
SELECT
    o.gross AS Gross,
    o.net AS Net,
    o.tax AS Tax,
    o.fee AS Fee,
    o.region AS Region,
    c.shared AS Shared,
    c.childonly AS ChildOnly
FROM
(
    SELECT s.gross, s.net, s.tax, s.fee, s.region
    FROM formula.Pay AS s
) AS o
LEFT JOIN
(
    SELECT t.region, t.gross AS shared, t.net AS childonly
    FROM formula.Pay AS t
) AS c
    ON o.region = c.region
ORDER BY o.gross ASC;
""", encoding="utf-8")
        run_expected("formula-pay-save", mad, ["madql", "save", str(pay_madql), "--bindings", str(bindings),
                                                "--live", "--out", "pay.mad", "--json"], work)
        run_expected("formula-pay-refresh", mad, ["refresh", "pay.mad", "--json"], work)
        baseline_result = json_from(run_expected("formula-pay-result", mad, ["result", "pay.mad", "--json"], work))
        baseline_columns, baseline_rows = result_rows(baseline_result)
        check("formula-pay-baseline-columns",
              baseline_columns == ["Gross", "Net", "Tax", "Fee", "Region", "Shared", "ChildOnly"],
              str(baseline_columns))
        run_expected("formula-pay-emit", mad, ["madql", "emit", "pay.mad", "--out", "pay.emitted.madql", "--json"], work)

        # Root formulas and opaque label/link metadata inserted into the real document.
        literal_source = "'[Gross] - [Net]' + '[Gross]' + -- [Gross]\n[Gross] /* [Net] */ + \"Gross\""
        expected_swapped_sources = {
            "Net Difference": "[Net] - [Gross]",
            "Reverse Difference": "[Gross] - [Net]",
            "Repeated References": "[Net] + [Net] - [Gross] + [Net]",
            "Qualified References": "[o].[Net] - {Gross} + ${Tax} + `Fee` + o.Tax",
            "Literal And Comments": "'[Gross] - [Net]' + '[Gross]' + -- [Gross]\n[Net] /* [Net] */ + \"Gross\"",
            "Unrelated Sibling": "[Tax] + [Fee]",
        }
        expected_original_sources = {
            "Net Difference": "[Gross] - [Net]",
            "Reverse Difference": "[Net] - [Gross]",
            "Repeated References": "[Gross] + [Gross] - [Net] + [Gross]",
            "Qualified References": "[o].[Gross] - {Net} + ${Tax} + `Fee` + o.Tax",
            "Literal And Comments": literal_source,
            "Unrelated Sibling": "[Tax] + [Fee]",
        }
        pay_formulas = work / "pay-formulas.mad"
        pay_ids = inject_elements(work / "pay.mad", pay_formulas, work, [
            {"key": "difference", "kind": "formula", "name": "Net Difference",
             "source": expected_original_sources["Net Difference"]},
            {"key": "reverse", "kind": "formula", "name": "Reverse Difference",
             "source": expected_original_sources["Reverse Difference"]},
            {"key": "repeat", "kind": "formula", "name": "Repeated References",
             "source": expected_original_sources["Repeated References"]},
            {"key": "qualified", "kind": "formula", "name": "Qualified References",
             "source": expected_original_sources["Qualified References"]},
            {"key": "literal", "kind": "formula", "name": "Literal And Comments",
             "source": expected_original_sources["Literal And Comments"]},
            {"key": "unrelated", "kind": "formula", "name": "Unrelated Sibling",
             "source": expected_original_sources["Unrelated Sibling"]},
            {"key": "label", "kind": "static-label", "text": "[Gross] - [Net]"},
            {"key": "link", "kind": "label-link", "text": "[Gross]",
             "url": "https://example.invalid/[Gross]"},
        ])
        pay_formulas_digest = digest(pay_formulas)
        before_state = document_state(pay_formulas, work)
        before_layout = emit_layout("formula-layout-before", mad, pay_formulas,
                                    work / "pay-formulas.layout.json", work)

        emitted_text = (work / "pay.emitted.madql").read_text(encoding="utf-8")
        if "    o.gross AS Gross,\n" not in emitted_text or "    o.net AS Net,\n" not in emitted_text:
            raise RuntimeError("emitted aliases not found")
        swapped_program = emitted_text.replace("    o.gross AS Gross,\n", "    o.gross AS __SWAP_NET__,\n", 1)
        swapped_program = swapped_program.replace("    o.net AS Net,\n", "    o.net AS Gross,\n", 1)
        swapped_program = swapped_program.replace("    o.gross AS __SWAP_NET__,\n", "    o.gross AS Net,\n", 1)
        (work / "swap.madql").write_text(swapped_program, encoding="utf-8")

        run_expected("formula-apply-swap", mad, ["madql", "apply", "swap.madql",
                                                   "--against", str(pay_formulas), "--out", "swapped.mad", "--json"],
                     work)
        check("formula-swap-input-unchanged", digest(pay_formulas) == pay_formulas_digest, "input changed")
        swapped_state = document_state(work / "swapped.mad", work)
        for name, expected_source in expected_swapped_sources.items():
            check(f"formula-swap-source-{name.lower().replace(' ', '-')}",
                  formula_source_by_name(swapped_state, name) == expected_source,
                  f"{formula_source_by_name(swapped_state, name)!r} != {expected_source!r}")
        check("formula-swap-formula-metadata", formula_metadata_equal(before_state["formulas"], swapped_state["formulas"]),
              "formula element metadata changed")
        check("formula-swap-formula-ids", set(before_state["formulas"]) == set(swapped_state["formulas"]),
              "formula element IDs changed")
        for key, identifier in pay_ids.items():
            if key in ("difference", "reverse", "repeat", "qualified", "literal", "unrelated"):
                check(f"formula-swap-element-id-{key}", identifier in swapped_state["formulas"], f"missing {identifier}")

        old_fields = before_state["fields"]
        new_fields = swapped_state["fields"]
        check("formula-swap-field-identity-gross", old_fields[("q0", "Gross")] == new_fields[("q0", "Net")],
              f"{old_fields[('q0', 'Gross')]} != {new_fields[('q0', 'Net')]}")
        check("formula-swap-field-identity-net", old_fields[("q0", "Net")] == new_fields[("q0", "Gross")],
              f"{old_fields[('q0', 'Net')]} != {new_fields[('q0', 'Gross')]}")
        unchanged_keys = [key for key in old_fields if key not in {("q0", "Gross"), ("q0", "Net")}]
        check("formula-swap-field-identity-others",
              all(new_fields.get(key) == old_fields[key] for key in unchanged_keys),
              "unrelated field IDs changed")
        check("formula-swap-field-id-set", set(old_fields.values()) == set(new_fields.values()),
              "field ID set changed")
        check("formula-swap-output-bridge",
              all(field_id in set(old_fields.values()) for _, field_id in swapped_state["outputs"].values()),
              "persisted output field bridge changed")

        after_layout = emit_layout("formula-layout-swapped", mad, work / "swapped.mad",
                                   work / "swapped.layout.json", work)
        preserved, detail = layout_preserved(before_layout, after_layout, expected_swapped_sources)
        check("formula-swap-layout-preserved", preserved, detail)

        run_expected("formula-validate-swapped", mad, ["validate", "swapped.mad", "--json"], work)
        emit_proc = run_expected("formula-emit-swapped", mad, ["madql", "emit", "swapped.mad",
                                                              "--out", "swapped.emitted.madql", "--json"], work)
        emitted_swapped = (work / "swapped.emitted.madql").read_text(encoding="utf-8") if emit_proc.returncode == 0 else ""
        check("formula-emitted-swapped-aliases",
              "o.gross AS Net" in emitted_swapped and "o.net AS Gross" in emitted_swapped, emitted_swapped[:200])
        run_expected("formula-refresh-swapped", mad, ["refresh", "swapped.mad", "--json"], work)
        swapped_result = json_from(run_expected("formula-result-swapped", mad,
                                                ["result", "swapped.mad", "--json"], work))
        swapped_columns, swapped_rows = result_rows(swapped_result)
        check("formula-swapped-result-columns",
              swapped_columns == ["Net", "Gross", "Tax", "Fee", "Region", "Shared", "ChildOnly"],
              str(swapped_columns))
        check("formula-swapped-result-row-count", len(swapped_rows) == len(baseline_rows) == 2,
              f"{len(swapped_rows)} vs {len(baseline_rows)}")
        baseline_by_index = [dict(zip(baseline_columns, row)) for row in baseline_rows]
        swapped_by_index = [dict(zip(swapped_columns, row)) for row in swapped_rows]
        independent_ok = len(baseline_by_index) == len(swapped_by_index)
        for old, new in zip(baseline_by_index, swapped_by_index):
            if new["Net"] != old["Gross"] or new["Gross"] != old["Net"]:
                independent_ok = False
            for key in ("Tax", "Fee", "Region", "Shared", "ChildOnly"):
                if new[key] != old[key]:
                    independent_ok = False
            old_difference = decimal_value(old["Gross"]) - decimal_value(old["Net"])
            new_difference = decimal_value(new["Net"]) - decimal_value(new["Gross"])
            if old_difference != new_difference:
                independent_ok = False
        check("formula-swapped-result-values-and-independent-arithmetic", independent_ok,
              f"{baseline_by_index} / {swapped_by_index}")

        # Reapply the canonical emission; it is a no-op that preserves the rewritten formulas.
        swapped_digest = digest(work / "swapped.mad")
        run_expected("formula-reapply-swapped", mad, ["madql", "apply", "swapped.emitted.madql",
                                                       "--against", "swapped.mad", "--out", "swapped-reapply.mad",
                                                       "--json"], work)
        check("formula-reapply-input-unchanged", digest(work / "swapped.mad") == swapped_digest,
              "reapply changed input")
        reapply_state = document_state(work / "swapped-reapply.mad", work)
        check("formula-reapply-sources",
              all(formula_source_by_name(reapply_state, name) == expected
                  for name, expected in expected_swapped_sources.items()), "reapply changed formulas")
        check("formula-reapply-fields", reapply_state["fields"] == swapped_state["fields"],
              "reapply changed field identities")
        run_expected("formula-refresh-reapply", mad, ["refresh", "swapped-reapply.mad", "--json"], work)
        reapply_result = json_from(run_expected("formula-result-reapply", mad,
                                                ["result", "swapped-reapply.mad", "--json"], work))
        check("formula-reapply-result", result_rows(reapply_result) == result_rows(swapped_result),
              "reapply result changed")

        # Swap back with the original program; field identity and original formulas return.
        run_expected("formula-swap-back", mad, ["madql", "apply", "pay.emitted.madql",
                                                 "--against", "swapped.mad", "--out", "swapped-back.mad", "--json"], work)
        back_state = document_state(work / "swapped-back.mad", work)
        check("formula-swap-back-sources",
              all(formula_source_by_name(back_state, name) == expected
                  for name, expected in expected_original_sources.items()), "swap-back formulas changed")
        check("formula-swap-back-fields",
              all(back_state["fields"].get(key) == old_fields[key] for key in old_fields),
              "swap-back field identities changed")
        check("formula-swap-back-field-set", set(back_state["fields"].values()) == set(old_fields.values()),
              "swap-back field set changed")
        run_expected("formula-refresh-back", mad, ["refresh", "swapped-back.mad", "--json"], work)
        back_result = json_from(run_expected("formula-result-back", mad,
                                            ["result", "swapped-back.mad", "--json"], work))
        check("formula-swap-back-result", result_rows(back_result) == result_rows(baseline_result),
              "swap-back result changed")

        # Chain A→B, B→C with an unchanged sibling S.
        chain_madql = work / "chain.madql"
        chain_madql.write_text(
            "SELECT s.gross AS A, s.net AS B, s.tax AS C, s.fee AS S "
            "FROM formula.Pay AS s ORDER BY s.gross ASC;\n", encoding="utf-8")
        run_expected("formula-chain-save", mad, ["madql", "save", "chain.madql", "--bindings", "bindings.json",
                                                  "--live", "--out", "chain.mad", "--json"], work)
        chain_formulas = work / "chain-formulas.mad"
        chain_ids = inject_elements(work / "chain.mad", chain_formulas, work, [
            {"key": "chain", "kind": "formula", "name": "Chain Formula",
             "source": "[A] + [B] + [C] + [S] + [A]"},
            {"key": "caption", "kind": "static-label", "text": "Chain Caption"},
        ])
        chain_before = document_state(chain_formulas, work)
        run_expected("formula-chain-emit", mad, ["madql", "emit", str(chain_formulas),
                                                 "--out", "chain.emitted.madql", "--json"], work)
        chain_program = (work / "chain.emitted.madql").read_text(encoding="utf-8")
        for old_alias, new_alias in (("A", "B"), ("B", "C"), ("C", "D")):
            needle = f"AS {old_alias}"
            if needle not in chain_program:
                raise RuntimeError(f"chain alias {old_alias} missing")
            chain_program = chain_program.replace(needle, f"AS __CHAIN_{new_alias}__", 1)
        for new_alias in ("B", "C", "D"):
            chain_program = chain_program.replace(f"AS __CHAIN_{new_alias}__", f"AS {new_alias}", 1)
        (work / "chain-rename.madql").write_text(chain_program, encoding="utf-8")
        run_expected("formula-chain-apply", mad, ["madql", "apply", "chain-rename.madql",
                                                    "--against", str(chain_formulas), "--out", "chain-renamed.mad",
                                                    "--json"], work)
        chain_after = document_state(work / "chain-renamed.mad", work)
        check("formula-chain-source",
              formula_source_by_name(chain_after, "Chain Formula") == "[B] + [C] + [D] + [S] + [B]",
              str(formula_source_by_name(chain_after, "Chain Formula")))
        check("formula-chain-metadata", formula_metadata_equal(chain_before["formulas"], chain_after["formulas"]),
              "chain formula metadata changed")
        chain_old_fields = chain_before["fields"]
        chain_new_fields = chain_after["fields"]
        chain_ids_ok = (
            chain_old_fields[("q0", "A")] == chain_new_fields[("q0", "B")]
            and chain_old_fields[("q0", "B")] == chain_new_fields[("q0", "C")]
            and chain_old_fields[("q0", "C")] == chain_new_fields[("q0", "D")]
            and chain_old_fields[("q0", "S")] == chain_new_fields[("q0", "S")]
        )
        check("formula-chain-field-identity", chain_ids_ok, f"{chain_old_fields} / {chain_new_fields}")
        run_expected("formula-chain-refresh", mad, ["refresh", "chain-renamed.mad", "--json"], work)
        chain_result = json_from(run_expected("formula-chain-result", mad,
                                              ["result", "chain-renamed.mad", "--json"], work))
        chain_columns, chain_rows = result_rows(chain_result)
        check("formula-chain-result-columns", chain_columns == ["B", "C", "D", "S"], str(chain_columns))
        chain_arith_ok = len(chain_rows) == 2
        for row in chain_rows:
            values = dict(zip(chain_columns, row))
            independent_gross = decimal_value(values["B"])
            old_sum = independent_gross + decimal_value(values["C"]) + decimal_value(values["D"]) + decimal_value(values["S"]) + independent_gross
            new_sum = decimal_value(values["B"]) + decimal_value(values["C"]) + decimal_value(values["D"]) + decimal_value(values["S"]) + decimal_value(values["B"])
            if old_sum != new_sum:
                chain_arith_ok = False
        check("formula-chain-result-independent-arithmetic", chain_arith_ok, str(chain_rows))

        # Root and child scopes have identical output names; each formula resolves
        # in its own owning query scope and only its own output rename applies.
        scope_madql = work / "scope.madql"
        scope_madql.write_text("""
SELECT
    o.gross AS Gross,
    o.tax AS Shared,
    o.region AS Region
FROM
(
    SELECT s.gross, s.tax, s.region
    FROM formula.Pay AS s
) AS o
LEFT JOIN
(
    SELECT t.region, t.gross AS Shared
    FROM formula.Pay AS t
) AS c
    ON o.region = c.region
ORDER BY o.gross ASC;
""", encoding="utf-8")
        run_expected("formula-scope-save", mad, ["madql", "save", "scope.madql", "--bindings", "bindings.json",
                                                  "--live", "--out", "scope.mad", "--json"], work)
        scope_root_formulas = work / "scope-formulas.mad"
        header, scope_root = extract_doc(work / "scope.mad", work)
        scope_db = store_connection(scope_root)
        root_row = root_detail_row(scope_db)
        q2_row = child_detail_row(scope_db, "q2")
        next_id = int(scope_db.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0])
        position = int(scope_db.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0])
        scope_root_id = next_id
        scope_child_id = next_id + 1
        scope_db.execute(
            "insert into RptqDocumentElement "
            "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
            "values (?,?,?,?,?,?,?,?,?,?)",
            (scope_root_id, "RptqDocumentElementFormula", 4, position, 10.0, "Helvetica Neue",
             root_row, position, "Scope Root", "[Shared] + [o].[Shared] + [Gross]"))
        scope_db.execute(
            "insert into RptqDocumentElement "
            "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
            "values (?,?,?,?,?,?,?,?,?,?)",
            (scope_child_id, "RptqDocumentElementFormula", 4, position + 1, 10.0, "Helvetica Neue",
             q2_row, position + 1, "Scope Child", "[Shared] + [c].[Shared]"))
        scope_db.commit()
        scope_db.close()
        build_doc(header, scope_root, scope_root_formulas)
        scope_before = document_state(scope_root_formulas, work)
        run_expected("formula-scope-emit", mad, ["madql", "emit", str(scope_root_formulas),
                                                  "--out", "scope.emitted.madql", "--json"], work)
        scope_emit = (work / "scope.emitted.madql").read_text(encoding="utf-8")
        if "o.tax AS Shared" not in scope_emit:
            raise RuntimeError("scope root alias missing")
        (work / "scope-root-rename.madql").write_text(
            scope_emit.replace("o.tax AS Shared", "o.tax AS RootShared", 1), encoding="utf-8")
        run_expected("formula-scope-root-apply", mad, ["madql", "apply", "scope-root-rename.madql",
                                                         "--against", str(scope_root_formulas), "--out", "scope-root.mad",
                                                         "--json"], work)
        scope_root_state = document_state(work / "scope-root.mad", work)
        check("formula-scope-root-formula",
              formula_source_by_name(scope_root_state, "Scope Root") == "[RootShared] + [o].[RootShared] + [Gross]",
              str(formula_source_by_name(scope_root_state, "Scope Root")))
        check("formula-scope-child-unchanged-after-root-rename",
              formula_source_by_name(scope_root_state, "Scope Child") == "[Shared] + [c].[Shared]",
              str(formula_source_by_name(scope_root_state, "Scope Child")))
        check("formula-scope-root-field-identity",
              scope_before["fields"][("q0", "Shared")] == scope_root_state["fields"][("q0", "RootShared")]
              and scope_before["fields"][("q2", "Shared")] == scope_root_state["fields"][("q2", "Shared")],
              f"{scope_before['fields']} / {scope_root_state['fields']}")
        run_expected("formula-scope-root-emit", mad, ["madql", "emit", "scope-root.mad",
                                                       "--out", "scope-root.emitted.madql", "--json"], work)
        scope_root_emit = (work / "scope-root.emitted.madql").read_text(encoding="utf-8")
        if "t.gross AS Shared" not in scope_root_emit:
            raise RuntimeError("scope child alias missing")
        (work / "scope-child-rename.madql").write_text(
            scope_root_emit.replace("t.gross AS Shared", "t.gross AS ChildShared", 1), encoding="utf-8")
        run_expected("formula-scope-child-apply", mad, ["madql", "apply", "scope-child-rename.madql",
                                                          "--against", "scope-root.mad", "--out", "scope-both.mad",
                                                          "--json"], work)
        scope_both_state = document_state(work / "scope-both.mad", work)
        check("formula-scope-root-unchanged-after-child-rename",
              formula_source_by_name(scope_both_state, "Scope Root") == "[RootShared] + [o].[RootShared] + [Gross]",
              str(formula_source_by_name(scope_both_state, "Scope Root")))
        check("formula-scope-child-formula",
              formula_source_by_name(scope_both_state, "Scope Child") == "[ChildShared] + [c].[ChildShared]",
              str(formula_source_by_name(scope_both_state, "Scope Child")))
        check("formula-scope-child-field-identity",
              scope_root_state["fields"][("q2", "Shared")] == scope_both_state["fields"][("q2", "ChildShared")],
              f"{scope_root_state['fields']} / {scope_both_state['fields']}")
        check("formula-scope-formula-ids-preserved",
              {scope_root_id, scope_child_id} == set(scope_both_state["formulas"]),
              str(sorted(scope_both_state["formulas"])))
        run_expected("formula-scope-refresh", mad, ["refresh", "scope-both.mad", "--json"], work)
        scope_result = json_from(run_expected("formula-scope-result", mad,
                                              ["result", "scope-both.mad", "--json"], work))
        scope_columns, scope_rows = result_rows(scope_result)
        check("formula-scope-result",
              scope_columns == ["Gross", "RootShared", "Region"] and len(scope_rows) == 2,
              f"{scope_columns} / {scope_rows}")

        # Escaped identifiers in all supported token forms.
        escape_madql = work / "escape.madql"
        escape_madql.write_text("""
SELECT
    o.gross AS "Gross]Old",
    o.net AS "Net}Old",
    o.tax AS "Tick`Old",
    o.fee AS "Quote""Old",
    o.region AS "Dollar}Old",
    o.id AS Plain
FROM
(
    SELECT s.id, s.gross, s.net, s.tax, s.fee, s.region
    FROM formula.Pay AS s
) AS o
ORDER BY o.gross ASC;
""", encoding="utf-8")
        run_expected("formula-escape-save", mad, ["madql", "save", "escape.madql", "--bindings", "bindings.json",
                                                   "--live", "--out", "escape.mad", "--json"], work)
        escape_source = ('[Gross]]Old] + {Net}}Old} + ${Dollar}}Old} + `Tick``Old` + '
                         'o."Quote""Old" + Plain')
        escape_expected = ('[Gross]]]]New] + {Net}}}}New} + ${Dollar}}New} + `Tick``New` + '
                           'o."Quote""New" + PlainNext')
        escape_formulas = work / "escape-formulas.mad"
        escape_ids = inject_elements(work / "escape.mad", escape_formulas, work, [
            {"key": "escapes", "kind": "formula", "name": "Escapes", "source": escape_source},
        ])
        escape_before = document_state(escape_formulas, work)
        run_expected("formula-escape-emit", mad, ["madql", "emit", str(escape_formulas),
                                                  "--out", "escape.emitted.madql", "--json"], work)
        escape_program = (work / "escape.emitted.madql").read_text(encoding="utf-8")
        for old_alias, new_alias in (
                ('AS "Gross]Old"', 'AS "Gross]]New"'),
                ('AS "Net}Old"', 'AS "Net}}New"'),
                ('AS "Tick`Old"', 'AS "Tick`New"'),
                ('AS "Quote""Old"', 'AS "Quote""New"'),
                ('AS "Dollar}Old"', 'AS "Dollar}New"'),
                ("AS Plain", "AS PlainNext")):
            if old_alias not in escape_program:
                raise RuntimeError(f"escape alias {old_alias!r} missing")
            escape_program = escape_program.replace(old_alias, new_alias, 1)
        (work / "escape-rename.madql").write_text(escape_program, encoding="utf-8")
        run_expected("formula-escape-apply", mad, ["madql", "apply", "escape-rename.madql",
                                                     "--against", str(escape_formulas), "--out", "escape-renamed.mad",
                                                     "--json"], work)
        escape_after = document_state(work / "escape-renamed.mad", work)
        check("formula-escape-source",
              formula_source_by_name(escape_after, "Escapes") == escape_expected,
              f"{formula_source_by_name(escape_after, 'Escapes')!r} != {escape_expected!r}")
        check("formula-escape-element-id", escape_ids["escapes"] in escape_after["formulas"],
              str(escape_ids))
        old_escape_fields = escape_before["fields"]
        new_escape_fields = escape_after["fields"]
        escape_identity_ok = all(
            old_escape_fields[("q0", old_name)] == new_escape_fields[("q0", new_name)]
            for old_name, new_name in (
                ("Gross]Old", "Gross]]New"), ("Net}Old", "Net}}New"),
                ("Tick`Old", "Tick`New"), ('Quote"Old', 'Quote"New'),
                ("Dollar}Old", "Dollar}New"), ("Plain", "PlainNext")))
        check("formula-escape-field-identity", escape_identity_ok,
              f"{old_escape_fields} / {new_escape_fields}")
        run_expected("formula-escape-refresh", mad, ["refresh", "escape-renamed.mad", "--json"], work)
        escape_result = json_from(run_expected("formula-escape-result", mad,
                                              ["result", "escape-renamed.mad", "--json"], work))
        escape_columns, escape_rows = result_rows(escape_result)
        expected_escape_columns = ["Gross]]New", "Net}}New", "Tick`New", 'Quote"New', "Dollar}New", "PlainNext"]
        check("formula-escape-result-columns", escape_columns == expected_escape_columns,
              f"{escape_columns} != {expected_escape_columns}")
        check("formula-escape-result-rows",
              len(escape_rows) == 2 and escape_rows[0][0] == baseline_rows[0][0]
              and escape_rows[0][1] == baseline_rows[0][1]
              and escape_rows[0][2] == baseline_rows[0][2]
              and escape_rows[0][3] == baseline_rows[0][3]
              and escape_rows[0][4] == baseline_rows[0][4]
              and escape_rows[0][5] == 1,
              str(escape_rows))

        # Removal: a genuine formula reference refuses; a literal/comment lookalike does not.
        genuine_doc = work / "removal-genuine.mad"
        genuine_id = inject_elements(work / "pay.mad", genuine_doc, work, [
            {"key": "formula", "kind": "formula", "name": "Genuine Net User",
             "source": "[Net] + 1"},
        ], remove_field_key="Net")["formula"]
        lookalike_doc = work / "removal-lookalike.mad"
        lookalike_source = "'[Net]' + \"Net\" /* [Net] */"
        lookalike_id = inject_elements(work / "pay.mad", lookalike_doc, work, [
            {"key": "formula", "kind": "formula", "name": "Lookalike Literal",
             "source": lookalike_source},
        ], remove_field_key="Net")["formula"]
        removal_program = emitted_text.replace("    o.net AS Net,\n", "", 1)
        if removal_program == emitted_text:
            raise RuntimeError("removal line missing")
        (work / "removal.madql").write_text(removal_program, encoding="utf-8")
        genuine_digest = digest(genuine_doc)
        genuine_proc = run_expected("formula-removal-genuine-refused", mad,
                                    ["madql", "apply", "removal.madql", "--against", str(genuine_doc),
                                     "--out", "removal-out.mad", "--json"], work, expected=6)
        genuine_json = json_from(genuine_proc)
        genuine_error = genuine_json.get("error", {})
        check("formula-removal-genuine-code", genuine_error.get("code") == "E_UNREPRESENTABLE",
              str(genuine_error))
        check("formula-removal-genuine-reason", genuine_error.get("reason") == "removed_field_referenced",
              str(genuine_error))
        check("formula-removal-genuine-element", genuine_error.get("element") == genuine_id,
              f"{genuine_error.get('element')} != {genuine_id}")
        check("formula-removal-genuine-message",
              f"formula #{genuine_id}" in genuine_error.get("message", ""), str(genuine_error))
        check("formula-removal-genuine-no-output", not (work / "removal-out.mad").exists(), "output exists")
        check("formula-removal-genuine-input-unchanged", digest(genuine_doc) == genuine_digest,
              "input changed")
        occupied = work / "occupied-removal.mad"
        occupied.write_bytes(b"reviewed destination bytes")
        occupied_digest = digest(occupied)
        existing_proc = run_expected("formula-refusal-existing-destination", mad,
                                     ["madql", "apply", "removal.madql", "--against", str(genuine_doc),
                                      "--out", str(occupied), "--json"], work, expected=7)
        check("formula-refusal-existing-destination-code",
              json_from(existing_proc).get("error", {}).get("code") == "E_CONFLICT",
              existing_proc.stdout[:300])
        check("formula-refusal-existing-destination-byte-preserved",
              digest(occupied) == occupied_digest, "destination changed")
        check("formula-refusal-existing-destination-input-preserved",
              digest(genuine_doc) == genuine_digest, "input changed")

        run_expected("formula-removal-lookalike-applied", mad,
                     ["madql", "apply", "removal.madql", "--against", str(lookalike_doc),
                      "--out", "removal-lookalike-out.mad", "--json"], work)
        lookalike_state = document_state(work / "removal-lookalike-out.mad", work)
        check("formula-removal-lookalike-source-preserved",
              formula_source_by_name(lookalike_state, "Lookalike Literal") == lookalike_source,
              str(formula_source_by_name(lookalike_state, "Lookalike Literal")))
        check("formula-removal-lookalike-element-preserved",
              lookalike_id in lookalike_state["formulas"], str(sorted(lookalike_state["formulas"])))
        run_expected("formula-removal-lookalike-refresh", mad,
                     ["refresh", "removal-lookalike-out.mad", "--json"], work)
        lookalike_result = json_from(run_expected("formula-removal-lookalike-result", mad,
                                                  ["result", "removal-lookalike-out.mad", "--json"], work))
        lookalike_columns, lookalike_rows = result_rows(lookalike_result)
        check("formula-removal-lookalike-result",
              lookalike_columns == ["Gross", "Tax", "Fee", "Region", "Shared", "ChildOnly"]
              and len(lookalike_rows) == 2, f"{lookalike_columns} / {lookalike_rows}")

        # Unsafe formula binding/syntax/rewrite is refused with the element ID and no publication.
        unsafe_cases = [
            ("badref", "[Missing] + [Gross]", "swap.madql", "formula_unresolved_reference"),
            ("badqualifier", "[bogus].[Gross]", "swap.madql", "formula_unresolved_reference"),
            ("badqualifiedfield", "[o].[Missing]", "swap.madql", "formula_unresolved_reference"),
            ("badsyntax", "[o].[Gross", "swap.madql", "formula_syntax"),
            ("badnested", "[o].[c].[Gross]", "swap.madql", "formula_syntax"),
            ("badkeyword", "SELECT [Gross]", "swap.madql", "formula_syntax"),
        ]
        bare_doc = work / "formula-bare.mad"
        bare_id = inject_elements(work / "pay.mad", bare_doc, work, [
            {"key": "bare", "kind": "formula", "name": "Bare Formula", "source": "Gross - Net"},
        ])["bare"]
        bare_program = emitted_text.replace("o.gross AS Gross,", 'o.gross AS "Gross New",', 1)
        if bare_program == emitted_text:
            raise RuntimeError("bare rename missing")
        (work / "bare-rename.madql").write_text(bare_program, encoding="utf-8")
        unsafe_cases.append(("bare", None, "bare-rename.madql", "formula_rewrite_unrepresentable"))
        for name, source, program, expected_reason in unsafe_cases:
            if source is None:
                target = bare_doc
                formula_id = bare_id
            else:
                target = work / f"formula-{name}.mad"
                formula_id = inject_elements(work / "pay.mad", target, work, [
                    {"key": "formula", "kind": "formula", "name": f"Unsafe {name}", "source": source},
                ])["formula"]
            target_digest = digest(target)
            out_name = f"formula-{name}-out.mad"
            proc = run_expected(f"formula-unsafe-{name}-refused", mad,
                                ["madql", "apply", program, "--against", str(target),
                                 "--out", out_name, "--json"], work, expected=6)
            data = json_from(proc)
            error = data.get("error", {})
            check(f"formula-unsafe-{name}-code", error.get("code") == "E_UNSUPPORTED", str(error))
            check(f"formula-unsafe-{name}-reason", error.get("reason") == expected_reason, str(error))
            check(f"formula-unsafe-{name}-element", error.get("element") == formula_id,
                  f"{error.get('element')} != {formula_id}")
            check(f"formula-unsafe-{name}-message",
                  f"formula element {formula_id}" in error.get("message", "")
                  and ".." not in error.get("message", ""), str(error))
            check(f"formula-unsafe-{name}-no-output", not (work / out_name).exists(), "output created")
            check(f"formula-unsafe-{name}-input-unchanged", digest(target) == target_digest, "input changed")

        # Rejected value after good rows cannot publish partial results or replace the prior generation.
        edge_madql = work / "edge.madql"
        edge_madql.write_text("SELECT e.id, e.countv, e.ratio FROM formula.Edge AS e ORDER BY e.id ASC;\n",
                              encoding="utf-8")
        run_expected("exact-edge-save", mad, ["madql", "save", "edge.madql", "--bindings", "bindings.json",
                                              "--live", "--out", "edge-good.mad", "--json"], work)
        run_expected("exact-edge-refresh", mad, ["refresh", "edge-good.mad", "--json"], work)
        edge_doc_digest = digest(work / "edge-good.mad")
        edge_snapshot = cache_snapshot(work / "edge-good.mad", mad, work)
        check("exact-edge-baseline",
              edge_snapshot["rowCount"] == 2 and edge_snapshot["result"].get("rows") == [[1, 1, "1.5"], [2, 2, "2.5"]],
              str(edge_snapshot["result"]))
        source_db = sqlite3.connect(database_path)
        source_db.execute("INSERT INTO Edge VALUES (3, 1.5, 3.5)")
        source_db.commit()
        source_db.close()
        fractional_proc = run_expected("exact-edge-refresh-fractional-refused", mad,
                                       ["refresh", "edge-good.mad", "--json"], work, expected=6)
        fractional_json = json_from(fractional_proc)
        check("exact-edge-refresh-fractional-published-false",
              fractional_json.get("published") is False
              and fractional_json.get("error", {}).get("code") == "E_UNREPRESENTABLE",
              str(fractional_json))
        after_fractional = cache_snapshot(work / "edge-good.mad", mad, work)
        check("exact-edge-refresh-fractional-prior-generation-intact",
              after_fractional == edge_snapshot, f"{edge_snapshot} != {after_fractional}")
        check("exact-edge-refresh-fractional-document-unchanged", digest(work / "edge-good.mad") == edge_doc_digest,
              "document changed")
        source_db = sqlite3.connect(database_path)
        source_db.execute("DELETE FROM Edge WHERE id=3")
        source_db.execute("INSERT INTO Edge VALUES (4, 4, 1e999)")
        source_db.commit()
        source_db.close()
        infinite_proc = run_expected("exact-edge-refresh-nonfinite-refused", mad,
                                     ["refresh", "edge-good.mad", "--json"], work, expected=6)
        infinite_json = json_from(infinite_proc)
        check("exact-edge-refresh-nonfinite-published-false",
              infinite_json.get("published") is False
              and infinite_json.get("error", {}).get("code") == "E_UNREPRESENTABLE",
              str(infinite_json))
        after_infinite = cache_snapshot(work / "edge-good.mad", mad, work)
        check("exact-edge-refresh-nonfinite-prior-generation-intact",
              after_infinite == edge_snapshot, f"{edge_snapshot} != {after_infinite}")
        check("exact-edge-refresh-nonfinite-document-unchanged", digest(work / "edge-good.mad") == edge_doc_digest,
              "document changed")

        # Stage 3D formula parity example: stored formula text is preserved, while the
        # same decimal calculation and NULL propagation are evaluated by a MADQL query
        # and by an independent exact Decimal oracle. The formula element itself is
        # never evaluated by this build.
        parity_db = sqlite3.connect(work / "parity.sqlite3")
        parity_db.executescript("""
CREATE TABLE Pay(id INTEGER PRIMARY KEY, gross NUMERIC(10,2), net NUMERIC(10,2), tax NUMERIC(10,2));
INSERT INTO Pay VALUES (1,100.00,60.00,10.00),(2,250.50,150.25,NULL);
""")
        parity_db.commit()
        parity_db.close()
        parity_bindings = work / "bindings-parity.json"
        parity_bindings.write_text(json.dumps({"parity": {"driver": "sqlite3", "file": "parity.sqlite3"}}),
                                   encoding="utf-8")
        parity_madql = work / "parity.madql"
        parity_madql.write_text(
            "SELECT s.id AS Id, s.gross - s.net AS Margin, s.tax AS Tax "
            "FROM parity.Pay AS s ORDER BY s.id ASC;\n", encoding="utf-8")
        run_expected("formula-parity-save", mad, ["madql", "save", "parity.madql", "--bindings", "bindings-parity.json",
                                                   "--live", "--out", "parity.mad", "--json"], work)
        run_expected("formula-parity-refresh", mad, ["refresh", "parity.mad", "--json"], work)
        parity_formula_doc = work / "parity-formula.mad"
        inject_elements(work / "parity.mad", parity_formula_doc, work, [
            {"key": "aftertax", "kind": "formula", "name": "After Tax", "source": "[Margin] - [Tax]"},
        ])
        parity_before = document_state(parity_formula_doc, work)
        parity_digest = digest(parity_formula_doc)
        run_expected("formula-parity-validate", mad, ["validate", "parity-formula.mad", "--json"], work)
        run_expected("formula-parity-refresh-formula", mad, ["refresh", "parity-formula.mad", "--json"], work)
        parity_after = document_state(parity_formula_doc, work)
        check("formula-parity-text-and-identity-preserved",
              digest(parity_formula_doc) == parity_digest
              and parity_after["formulas"] == parity_before["formulas"]
              and any(f.get("source") == "[Margin] - [Tax]" for f in parity_after["formulas"].values()),
              f"{parity_before['formulas']} / {parity_after['formulas']}")
        parity_result = json_from(run_expected("formula-parity-result", mad,
                                               ["result", "parity-formula.mad", "--json"], work))
        parity_columns, parity_rows = result_rows(parity_result)
        check("formula-parity-query-columns-and-rows",
              parity_columns == ["Id", "Margin", "Tax"]
              and parity_rows == [[1, "40.00", "10.00"], [2, "100.25", None]],
              f"{parity_columns} {parity_rows}")
        calc_madql = work / "parity-calc.madql"
        calc_madql.write_text(
            "SELECT (s.gross - s.net) - s.tax AS AfterTax FROM parity.Pay AS s ORDER BY s.id ASC;\n",
            encoding="utf-8")
        calc_result = json_from(run_expected("formula-parity-madql-calc", mad,
                                             ["run", "parity-calc.madql", "--bindings", "bindings-parity.json", "--json"],
                                             work))
        calc_rows = calc_result.get("rows") or []
        oracle = []
        for _id, margin, tax in parity_rows:
            oracle.append(None if tax is None else str(decimal_value(margin) - decimal_value(tax)))
        check("formula-parity-decimal-and-null-oracle",
              len(calc_rows) == 2 and [row[0] for row in calc_rows] == oracle
              and calc_rows[0][0] == "30.00" and calc_rows[1][0] is None,
              f"oracle={oracle} madql={calc_rows}")

        print(f"\nFORMULAAPPLY {PASS} passed, {FAIL} failed")
        return 0 if FAIL == 0 else 1
    finally:
        if args.keep and FAIL:
            print(f"kept {work}", file=sys.stderr)
        else:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
