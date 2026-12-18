#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Flat MADQL pipe/file regression (SQLite source, native oracle comparison).

Runs the real `mad madql run - --bindings ...` stdin path and the equivalent
file path for a flat SELECT and a same-source LEFT JOIN, comparing ordered
columns, exact values, NULL/empty/Unicode distinctions, duplicate multiplicity
and the plan's recorded source/local operations against a native SQLite oracle.
Live-provider evidence is kept outside mandatory CI in Stage 3E.2D artifacts.
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

PASS = 0
FAIL = 0


def check(name: str, condition: bool, detail: object = "") -> None:
    global PASS, FAIL
    if condition:
        PASS += 1
        print(f"ok   {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}: {detail}")


def run(mad: Path, args: list[str], cwd: Path, stdin: str | None = None) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env["NO_COLOR"] = "1"
    env["MAD_LOCALE"] = "en"
    return subprocess.run([str(mad), *args], cwd=str(cwd), env=env,
                          input=stdin, capture_output=True, text=True, timeout=120)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mad", required=True)
    parser.add_argument("--work")
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    work = Path(args.work).resolve() if args.work else Path(tempfile.mkdtemp(prefix="mad-flat-regression-"))
    work.mkdir(parents=True, exist_ok=True)

    source = work / "hr.sqlite3"
    if source.exists():
        source.unlink()
    db = sqlite3.connect(source)
    db.executescript("""
CREATE TABLE employees(emp_no INTEGER PRIMARY KEY, first_name TEXT, last_name TEXT, note TEXT);
CREATE TABLE salaries(salary_id INTEGER PRIMARY KEY, emp_no INTEGER, salary TEXT MAD_DECIMAL(12,2), from_date TEXT);
""")
    employees = []
    for n in range(10001, 10026):
        first, last, note = f"First{n}", f"Last{n}", None
        if n == 10003:
            first, last, note = "Ünïcode 日本語", "O'Brien \"quoted\"", "line1\nline2\ttab"
        elif n == 10004:
            first, last, note = "", "Last10004", ""
        elif n == 10005:
            first, last, note = "First10005", None, None
        elif n == 10006:
            note = "  leading and trailing  "
        employees.append((n, first, last, note))
    db.executemany("INSERT INTO employees VALUES (?,?,?,?)", employees)
    salaries = [
        (1, 10001, "1000.00", "2025-01-01"),
        (2, 10001, "1000.00", "2025-01-01"),
        (3, 10002, "2500.50", "2025-01-01"),
        (10, 10022, "2000.00", "2025-01-01"),
        (11, 10022, "2000.00", "2025-01-01"),
        (12, 10022, None, "2025-02-01"),
        (13, 10023, "-0.01", "2025-01-01"),
    ]
    db.executemany("INSERT INTO salaries VALUES (?,?,?,?)", salaries)
    db.commit()
    db.close()
    bindings = work / "sqlite-sources.json"
    bindings.write_text(json.dumps({"hr": {"driver": "sqlite3", "file": source.name}}, indent="\t"))

    flat = """SELECT e.emp_no, e.first_name, e.last_name, e.note
FROM hr.employees AS e
WHERE e.emp_no >= 10001 AND e.emp_no < 10021
ORDER BY e.emp_no ASC;
"""
    join = """SELECT e.emp_no, e.first_name, s.salary_id, s.salary, s.from_date
FROM hr.employees AS e
LEFT OUTER JOIN hr.salaries AS s ON e.emp_no = s.emp_no
WHERE e.emp_no >= 10022 AND e.emp_no < 10026
ORDER BY e.emp_no ASC, s.salary_id ASC;
"""
    (work / "flat.madql").write_text(flat, encoding="utf-8")
    (work / "join.madql").write_text(join, encoding="utf-8")

    oracle = sqlite3.connect(source)
    flat_native = [list(r) for r in oracle.execute(
        "SELECT e.emp_no, e.first_name, e.last_name, e.note FROM employees AS e "
        "WHERE e.emp_no >= 10001 AND e.emp_no < 10021 ORDER BY e.emp_no ASC").fetchall()]
    join_native = [list(r) for r in oracle.execute(
        "SELECT e.emp_no, e.first_name, s.salary_id, s.salary, s.from_date "
        "FROM employees AS e LEFT OUTER JOIN salaries AS s ON e.emp_no = s.emp_no "
        "WHERE e.emp_no >= 10022 AND e.emp_no < 10026 ORDER BY e.emp_no ASC, s.salary_id ASC").fetchall()]
    oracle.close()

    def payloads(program_file: Path, text: str, label: str) -> tuple[dict, str]:
        pipe = run(mad, ["madql", "run", "-", "--bindings", str(bindings), "--json"], work, stdin=text)
        filep = run(mad, ["madql", "run", str(program_file), "--bindings", str(bindings), "--json"], work)
        check(f"{label} pipe exit 0", pipe.returncode == 0, f"rc={pipe.returncode} {pipe.stderr[:300]}")
        check(f"{label} file exit 0", filep.returncode == 0, f"rc={filep.returncode} {filep.stderr[:300]}")
        check(f"{label} pipe/file stdout identical", pipe.stdout == filep.stdout, "different stdout")
        try:
            return json.loads(pipe.stdout), pipe.stderr
        except Exception as exc:
            check(f"{label} JSON", False, f"{exc}: {pipe.stdout[:300]} {pipe.stderr[:200]}")
            return {}, pipe.stderr

    flat_payload, _ = payloads(work / "flat.madql", flat, "flat")
    if flat_payload:
        check("flat column order", [c["key"] for c in flat_payload["columns"]] == ["emp_no", "first_name", "last_name", "note"])
        check("flat row count native", flat_payload.get("rowCount") == len(flat_native) == 20, flat_payload.get("rowCount"))
        check("flat exact values (NULL/empty/Unicode/newlines)", flat_payload.get("rows") == flat_native,
              (flat_payload.get("rows", [])[:3], flat_native[:3]))
        check("flat types", [(c["key"], c.get("type")) for c in flat_payload["columns"]] ==
              [("emp_no", "Integer"), ("first_name", "String"), ("last_name", "String"), ("note", "String")])

    join_payload, _ = payloads(work / "join.madql", join, "join")
    if join_payload:
        check("join column order", [c["key"] for c in join_payload["columns"]] ==
              ["emp_no", "first_name", "salary_id", "salary", "from_date"])
        rows = join_payload.get("rows", [])
        check("join row count multiplicity", join_payload.get("rowCount") == len(join_native) == 6, join_payload.get("rowCount"))
        check("join exact values and NULLs", rows == join_native, (rows, join_native))
        duplicates = [r for r in rows if r[0] == 10022 and r[2] in (10, 11)]
        check("join duplicate multiplicity preserved", len(duplicates) == 2 and
              duplicates[0][3] == duplicates[1][3] == "2000.00", duplicates)

    plan = run(mad, ["madql", "plan", str(work / "join.madql"), "--bindings", str(bindings), "--json"], work)
    check("join plan exit 0", plan.returncode == 0, plan.stderr[:300])
    try:
        plan_payload = json.loads(plan.stdout)
    except Exception:
        plan_payload = {}
    stages = plan_payload.get("stages", [])
    source_stage = next((s for s in stages if s.get("kind") == "source-read"), {})
    local_stage = next((s for s in stages if s.get("kind") == "return"), {})
    check("plan records actual source/local operations",
          {"join", "predicate", "order", "project"} <= set(source_stage.get("operations", []))
          and "project" in local_stage.get("operations", []),
          {"source": source_stage.get("operations"), "local": local_stage.get("operations")})
    print(f"\n{PASS} passed, {FAIL} failed")
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
