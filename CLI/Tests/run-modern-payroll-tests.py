#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3C modern payroll document acceptance over portable SQLite samples.

Builds revision-5 MADQL documents for the four payroll report families from the
standalone programs in TestDatabase/payroll/madql and the sources in
Samples/Reports/Payroll, then verifies save/refresh/result equivalence with
standalone execution, exact financial totals, report grouping, canonical
emit/re-apply, and relocation into a path with spaces and Unicode.
"""

from __future__ import annotations

import argparse
import csv
import glob
import hashlib
import json
import os
import shutil
import subprocess
import sys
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


def run(mad: Path, args: list[str], cwd: Path, timeout: int = 600) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env.pop("MAD_CLI_MESSAGES", None)
    env["MAD_CLI_MESSAGES"] = str(Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json")
    return subprocess.run([str(mad), *args], cwd=str(cwd), capture_output=True, text=True, env=env, timeout=timeout)


def run_ok(name: str, mad: Path, args: list[str], cwd: Path) -> subprocess.CompletedProcess:
    proc = run(mad, args, cwd)
    check(name, proc.returncode == 0, f"exit {proc.returncode}: {proc.stderr[:300]}")
    return proc


def json_out(proc: subprocess.CompletedProcess):
    try:
        return json.loads(proc.stdout)
    except Exception as exc:  # noqa: BLE001
        return {"__parse_error__": str(exc), "__stdout__": proc.stdout[:500]}


def result_columns(result: dict) -> list[str]:
    return [c["name"] for c in result.get("columns", [])]


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_bindings(directory: Path) -> Path:
    bindings = {
        "payroll": {"driver": "sqlite3", "file": "payroll-postings.sqlite3"},
        "employees": {"driver": "sqlite3", "file": "payroll-employees.sqlite3"},
        "periods": {"driver": "sqlite3", "file": "payroll-employees.sqlite3"},
        "assignments": {"driver": "sqlite3", "file": "payroll-assignments.sqlite3"},
        "centers": {"driver": "sqlite3", "file": "payroll-centers.sqlite3"},
        "budgets": {"driver": "sqlite3", "file": "payroll-centers.sqlite3"},
    }
    path = directory / "bindings.json"
    path.write_text(json.dumps(bindings), encoding="utf-8")
    return path


def compare_with_standalone(label: str, mad: Path, work: Path, program: Path,
                            bindings: Path, doc_result: dict) -> None:
    standalone_path = work / f"{label}.standalone.json"
    proc = run_ok(f"{label}-standalone-run", mad, ["run", str(program), "--bindings", str(bindings), "--format", "json"], work)
    try:
        standalone = json.loads(proc.stdout) if proc.returncode == 0 else {}
    except Exception:  # noqa: BLE001
        standalone = {}
    check(f"{label}-standalone-columns",
          result_columns(standalone) == result_columns(doc_result),
          f"{result_columns(standalone)} != {result_columns(doc_result)}")
    check(f"{label}-standalone-rows",
          standalone.get("rows") == doc_result.get("rows"),
          f"row counts {len(standalone.get('rows', []))} vs {len(doc_result.get('rows', []))}")


def make_document(label: str, mad: Path, work: Path, source: Path, bindings: Path) -> dict:
    doc = f"{label}.mad"
    run_ok(f"{label}-save", mad, [
        "madql", "save", str(source), "--bindings", str(bindings), "--live",
        "--out", doc, "--json"], work)
    run_ok(f"{label}-validate", mad, ["validate", doc, "--json"], work)
    run_ok(f"{label}-refresh", mad, ["refresh", doc, "--json"], work)
    proc = run_ok(f"{label}-result", mad, ["result", doc, "--json"], work)
    result = json_out(proc)
    run_ok(f"{label}-emit", mad, ["madql", "emit", doc, "--out", f"{label}.emitted.madql", "--json"], work)
    run_ok(f"{label}-apply", mad, ["madql", "apply", f"{label}.emitted.madql",
                                   "--against", doc, "--out", f"{label}-applied.mad", "--json"], work)
    return result


def sum_column(rows: list[list], columns: list[str], name: str) -> int:
    index = columns.index(name)
    total = 0
    for row in rows:
        value = row[index]
        if value is None:
            continue
        text = str(value)
        if "." in text:
            whole, fraction = text.split(".", 1)
            total += int(whole) * 100 + int((fraction + "00")[:2])
        else:
            total += int(text)
    return total


def build_grouped_layout(work: Path, mad: Path, doc: str) -> dict:
    layout_path = work / f"{doc}.grouped.layout.json"
    run_ok(f"{doc}-layout-emit", mad, ["layout", "emit", doc, "--out", str(layout_path), "--json"], work)
    layout = json.loads(layout_path.read_text(encoding="utf-8"))
    report_footer = next(s["id"] for s in layout["sections"] if s["type"] == "report-footer")
    next_el = max(e["id"] for e in layout["elements"]) + 1
    header_id = max(s["id"] for s in layout["sections"]) + 1
    footer_id = header_id + 1
    layout["groups"] = [{"index": 1, "field": "RegionId", "sections": [header_id, footer_id], "sort": 0, "weight": 1}]
    layout["sections"] += [
        {"group": 1, "groupField": "RegionId", "height": 30, "id": header_id,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 1, "groupField": "RegionId", "height": 30, "id": footer_id,
         "pageBreak": False, "type": "group-footer", "visible": True},
    ]
    layout["elements"] += [
        {"id": next_el, "kind": "group-key", "group": 1, "section": header_id,
         "frame": {"x": 8, "y": 2, "width": 300, "height": 20}, "style": {"bold": True, "size": 12}},
        {"id": next_el + 1, "kind": "aggregate", "section": footer_id,
         "frame": {"x": 8, "y": 2, "width": 200, "height": 20},
         "aggregate": {"function": "sum", "field": "GrossCents", "scope": "group", "group": 1},
         "style": {"size": 10}},
        {"id": next_el + 2, "kind": "aggregate", "section": report_footer,
         "frame": {"x": 8, "y": 2, "width": 200, "height": 20},
         "aggregate": {"function": "sum", "field": "GrossCents", "scope": "report"},
         "style": {"size": 10}},
    ]
    layout_path.write_text(json.dumps(layout, sort_keys=True), encoding="utf-8")
    return layout_path


def verify_grouped_report(work: Path, mad: Path, doc: str, layout_path: Path) -> None:
    run_ok(f"{doc}-layout-check", mad, ["layout", "check", str(layout_path), "--against", doc, "--json"], work)
    run_ok(f"{doc}-layout-apply", mad, ["layout", "apply", str(layout_path), "--against", doc,
                                           "--out", f"{doc}.grouped.mad", "--json"], work)
    run_ok(f"{doc}-grouped-refresh", mad, ["refresh", f"{doc}.grouped.mad", "--json"], work)
    run_ok(f"{doc}-grouped-export", mad, ["export", f"{doc}.grouped.mad", "--format", "json-report",
                                           "--out", f"{doc}.grouped.json", "--cached", "--json"], work)
    report = json.loads((work / f"{doc}.grouped.json").read_text(encoding="utf-8"))["report"]
    bodies = 0
    headers = 0
    aggregates: list[str] = []

    def walk(node):
        nonlocal bodies, headers
        if isinstance(node, dict):
            if node.get("type") == "Body":
                bodies += len(node.get("rows", []))
            if node.get("type") == "GroupHeader":
                headers += 1
            if node.get("kind") == "Aggregate":
                aggregates.append(str(node.get("text")))
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(report)
    check(f"{doc}-grouped-details", bodies == 1000, f"bodies={bodies}")
    check(f"{doc}-grouped-headers", headers == 5, f"headers={headers}")
    check(f"{doc}-grouped-grand-total", "299450090" in aggregates, f"aggregates={aggregates[:10]}")
    region_totals = ["59922426", "59906222", "59890018", "59873814", "59857610"]
    check(f"{doc}-grouped-region-totals", all(t in aggregates for t in region_totals), f"aggregates={aggregates[:10]}")
    label = doc[:-4] if doc.endswith(".mad") else doc
    run_ok(f"{doc}-grouped-emit", mad, ["madql", "emit", f"{doc}.grouped.mad",
                                         "--out", f"{doc}.grouped.emitted.madql", "--json"], work)
    check(f"{doc}-grouped-definition-text-unchanged",
          (work / f"{doc}.grouped.emitted.madql").read_text(encoding="utf-8") ==
          (work / f"{label}.emitted.madql").read_text(encoding="utf-8"))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", default=os.environ.get("MAD_BIN", "Mac/build/mad-cli/mad"))
    parser.add_argument("--samples", default="Samples/Reports/Payroll")
    parser.add_argument("--madql", default="TestDatabase/payroll/madql")
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    mad = (repo / args.mad).resolve() if not os.path.isabs(args.mad) else Path(args.mad)
    samples = (repo / args.samples).resolve()
    madql = (repo / args.madql).resolve()
    if not mad.is_file():
        print(f"ERROR: {mad} is not executable", file=sys.stderr)
        return 2
    work = Path(tempfile.mkdtemp(prefix="mad-modern-payroll-"))
    try:
        for source in sorted(samples.glob("*.sqlite3")):
            shutil.copyfile(source, work / source.name)
        bindings = write_bindings(work)

        # Payroll Allocation by Region (flagship nested + WITH).
        flagship = make_document("flagship", mad, work, madql / "flagship-with.madql", bindings)
        compare_with_standalone("flagship", mad, work, madql / "flagship-with.madql", bindings, flagship)
        cols = result_columns(flagship)
        check("flagship-columns", cols == ["PostingId","EmployeeId","PayPeriod","GrossCents","GrossAmount",
                                           "FullName","HireDate","CostCenterId","CenterName","RegionId","RegionName"], str(cols))
        check("flagship-rows", flagship.get("rowCount") == 1000, str(flagship.get("rowCount")))
        check("flagship-total", sum_column(flagship.get("rows", []), cols, "GrossCents") == 299450090)
        layout_path = build_grouped_layout(work, mad, "flagship.mad")
        verify_grouped_report(work, mad, "flagship.mad", layout_path)
        # Nested and WITH forms produce identical data.
        nested = make_document("flagship-nested", mad, work, madql / "flagship-nested.madql", bindings)
        check("flagship-with-nested-equal", nested.get("rows") == flagship.get("rows"))
        check("flagship-nested-total", sum_column(nested.get("rows", []), result_columns(nested), "GrossCents") == 299450090)
        direct = make_document("flagship-direct", mad, work, madql / "flagship-direct.madql", bindings)
        compare_with_standalone("flagship-direct", mad, work, madql / "flagship-direct.madql", bindings, direct)
        check("flagship-direct-equal-to-with-and-nested",
              direct.get("rows") == flagship.get("rows") and direct.get("rows") == nested.get("rows"))
        check("flagship-direct-total", sum_column(direct.get("rows", []), result_columns(direct), "GrossCents") == 299450090)

        # Payroll Control Statement.
        control = make_document("control", mad, work, madql / "control-with.madql", bindings)
        compare_with_standalone("control", mad, work, madql / "control-with.madql", bindings, control)
        ccols = result_columns(control)
        check("control-columns", ccols == ["PostingId","EmployeeId","PayPeriod","GrossCents","GrossAmount",
                                           "PeriodPostingCount","PeriodGrossCents","PeriodGrossAmount"], str(ccols))
        check("control-rows", control.get("rowCount") == 1000)
        check("control-total", sum_column(control.get("rows", []), ccols, "GrossCents") == 299450090)
        pidx = {name: ccols.index(name) for name in ("PeriodPostingCount","PeriodGrossCents","PeriodGrossAmount")}
        rows = control.get("rows", [])
        check("control-period-once-values",
              all(r[pidx["PeriodPostingCount"]] == 1000 and str(r[pidx["PeriodGrossCents"]]) == "299450090"
                  and str(r[pidx["PeriodGrossAmount"]]) == "2994500.90" for r in rows))
        nested_control = make_document("control-nested", mad, work, madql / "control-nested.madql", bindings)
        check("control-with-nested-equal", nested_control.get("rows") == control.get("rows"))

        # Payroll Exceptions.
        exceptions = make_document("exceptions", mad, work, madql / "exceptions-full-with.madql", bindings)
        compare_with_standalone("exceptions", mad, work, madql / "exceptions-full-with.madql", bindings, exceptions)
        ecols = result_columns(exceptions)
        check("exceptions-columns", ecols == ["PostingId","EmployeeId","PayPeriod","GrossCents","GrossAmount",
                                              "FullName","HireDate","CostCenterId","CenterName","RegionId","RegionName"], str(ecols))
        check("exceptions-rows", exceptions.get("rowCount") == 1000)
        check("exceptions-total", sum_column(exceptions.get("rows", []), ecols, "GrossCents") == 299450090)
        nested_exceptions = make_document("exceptions-nested", mad, work, madql / "exceptions-full-nested.madql", bindings)
        check("exceptions-with-nested-equal", nested_exceptions.get("rows") == exceptions.get("rows"))

        # Regional Budget Review (detail and aggregated).
        budget_detail = make_document("budget-detail", mad, work, madql / "budget-detail-with.madql", bindings)
        compare_with_standalone("budget-detail", mad, work, madql / "budget-detail-with.madql", bindings, budget_detail)
        bcols = result_columns(budget_detail)
        check("budget-detail-rows", budget_detail.get("rowCount") == 1000)
        check("budget-detail-total", sum_column(budget_detail.get("rows", []), bcols, "GrossCents") == 299450090)
        budget_seen: dict[tuple, set] = {}
        ridx = {name: bcols.index(name) for name in ("RegionId", "PeriodName", "BudgetCents", "BudgetAmount")}
        for row in budget_detail.get("rows", []):
            key = (row[ridx["RegionId"]], row[ridx["PeriodName"]])
            budget_seen.setdefault(key, set()).add((row[ridx["BudgetCents"]], row[ridx["BudgetAmount"]]))
        check("budget-detail-targets-constant",
              budget_seen.get((1, "January 2026")) == {(61025000, "610250.00")} and
              budget_seen.get((2, "January 2026")) == {(62050000, "620500.00")} and
              budget_seen.get((3, "January 2026")) == {(None, None)} and
              budget_seen.get((4, "January 2026")) == {(64100000, "641000.00")} and
              budget_seen.get((5, "January 2026")) == {(0, "0.00")}, str(budget_seen))
        nested_budget = make_document("budget-detail-nested", mad, work, madql / "budget-detail-nested.madql", bindings)
        check("budget-detail-with-nested-equal", nested_budget.get("rows") == budget_detail.get("rows"))

        budget_agg = make_document("budget-aggregated", mad, work, madql / "budget-aggregated-with.madql", bindings)
        compare_with_standalone("budget-aggregated", mad, work, madql / "budget-aggregated-with.madql", bindings, budget_agg)
        agg_cols = result_columns(budget_agg)
        expected_agg = [
            [1, "2026-01", "January 2026", 200, "59922426", 61025000, "-1102574", "Under budget"],
            [2, "2026-01", "January 2026", 200, "59906222", 62050000, "-2143778", "Under budget"],
            [3, "2026-01", "January 2026", 200, "59890018", None, None, "Missing target"],
            [4, "2026-01", "January 2026", 200, "59873814", 64100000, "-4226186", "Under budget"],
            [5, "2026-01", "January 2026", 200, "59857610", 0, "59857610", "Zero target"],
        ]
        check("budget-aggregated-columns", agg_cols == ["RegionId","PeriodCode","PeriodName","PostingCount",
                                                        "ActualCents","BudgetCents","VarianceCents","BudgetState"], str(agg_cols))
        check("budget-aggregated-rows", budget_agg.get("rows") == expected_agg, str(budget_agg.get("rows")))
        nested_agg = make_document("budget-aggregated-nested", mad, work, madql / "budget-aggregated-nested.madql", bindings)
        check("budget-aggregated-with-nested-equal", nested_agg.get("rows") == budget_agg.get("rows"))
        direct_agg = make_document("budget-aggregated-direct", mad, work, madql / "budget-aggregated-direct.madql", bindings)
        compare_with_standalone("budget-aggregated-direct", mad, work, madql / "budget-aggregated-direct.madql", bindings, direct_agg)
        check("budget-aggregated-direct-equal-with-and-nested",
              direct_agg.get("rows") == expected_agg and direct_agg.get("rows") == budget_agg.get("rows"))

        # Six-source, four-level shared dependency ledger (WITH and nested).
        ledger_with = make_document("ledger", mad, work, madql / "ledger-with.madql", bindings)
        compare_with_standalone("ledger", mad, work, madql / "ledger-with.madql", bindings, ledger_with)
        lcols = result_columns(ledger_with)
        check("ledger-rows", ledger_with.get("rowCount") == 1000)
        check("ledger-total", sum_column(ledger_with.get("rows", []), lcols, "GrossCents") == 299450090)
        ledger_nested = make_document("ledger-nested", mad, work, madql / "ledger-nested.madql", bindings)
        check("ledger-with-nested-equal", ledger_nested.get("rows") == ledger_with.get("rows"))

        # Relocate modern documents and sources into a path with spaces/Unicode.
        relocated = work / "Relocated Space Ünicode 日本語"
        relocated.mkdir()
        for source in work.glob("*.sqlite3"):
            shutil.copyfile(source, relocated / source.name)
        for doc in ("flagship.mad", "flagship.mad.grouped.mad", "flagship-direct.mad", "ledger.mad",
                    "budget-aggregated.mad", "budget-aggregated-direct.mad", "control.mad"):
            shutil.copyfile(work / doc, relocated / doc)
        run_ok("relocated-flagship-refresh", mad, ["refresh", "flagship.mad", "--json"], relocated)
        proc = run_ok("relocated-flagship-result", mad, ["result", "flagship.mad", "--format", "csv"], relocated)
        if proc.returncode == 0:
            rows = list(csv.DictReader(proc.stdout.splitlines()))
            check("relocated-flagship-total", len(rows) == 1000 and sum(int(r["GrossCents"]) for r in rows) == 299450090)
        run_ok("relocated-grouped-refresh", mad, ["refresh", "flagship.mad.grouped.mad", "--json"], relocated)
        run_ok("relocated-flagship-direct-refresh", mad, ["refresh", "flagship-direct.mad", "--json"], relocated)
        run_ok("relocated-budget-aggregated-direct-refresh", mad, ["refresh", "budget-aggregated-direct.mad", "--json"], relocated)
        run_ok("relocated-ledger-refresh", mad, ["refresh", "ledger.mad", "--json"], relocated)
        run_ok("relocated-budget-refresh", mad, ["refresh", "budget-aggregated.mad", "--json"], relocated)
        run_ok("relocated-control-refresh", mad, ["refresh", "control.mad", "--json"], relocated)

        # Distributed legacy samples remain readable and refreshable from a relocated copy.
        legacy_root = work / "Legacy Samples Ünicode 日本語"
        shutil.copytree(samples, legacy_root)
        for legacy in sorted(legacy_root.glob("*.mad")):
            run_ok(f"legacy-relocated-{legacy.stem}-refresh", mad, ["refresh", str(legacy.name), "--json"], legacy_root)
            run_ok(f"legacy-relocated-{legacy.stem}-validate", mad, ["validate", str(legacy.name), "--json"], legacy_root)
            out_csv = legacy_root / f"{legacy.stem}.csv"
            run_ok(f"legacy-relocated-{legacy.stem}-export", mad, ["export", str(legacy.name),
                                                                    "--format", "csv", "--cached", "--out", str(out_csv), "--json"], legacy_root)
            check(f"legacy-relocated-{legacy.stem}-csv", out_csv.is_file() and out_csv.stat().st_size > 0)

        print(f"\nMODERNPAYROLL {PASS} passed, {FAIL} failed")
        return 0 if FAIL == 0 else 1
    finally:
        if args.keep and FAIL:
            print(f"kept {work}", file=sys.stderr)
        else:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
