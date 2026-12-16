# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Deterministic SQLite fixture generation for the payroll lab.

The all-SQLite sample is copied from these files; live seeding generates CSV
files from the same recipe in payroll_live.py.  The unified reference database
is written for independent inspection and external SQL checks.
"""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_recipe as recipe  # noqa: E402

POSTINGS_SCHEMA = """
CREATE TABLE PayrollPostings (
    PostingId INTEGER PRIMARY KEY,
    EmployeeId INTEGER NOT NULL,
    PayPeriod TEXT NOT NULL,
    GrossCents INTEGER NOT NULL,
    GrossAmount NUMERIC(14,2) NOT NULL
);
"""
EMPLOYEES_SCHEMA = """
CREATE TABLE EmployeeDirectory (
    EmployeeId INTEGER PRIMARY KEY,
    FirstName TEXT NOT NULL,
    LastName TEXT NOT NULL,
    FullName TEXT NOT NULL,
    Gender TEXT NOT NULL,
    HireDate TEXT NOT NULL
);
CREATE TABLE FiscalPeriods (
    PeriodCode TEXT PRIMARY KEY,
    PeriodName TEXT NOT NULL
);
"""
ASSIGNMENTS_SCHEMA = """
CREATE TABLE EmployeeAssignment (
    EmployeeId INTEGER NOT NULL,
    CostCenterId INTEGER NOT NULL,
    PRIMARY KEY (EmployeeId, CostCenterId)
);
"""
CENTERS_SCHEMA = """
CREATE TABLE CostCenter (
    CostCenterId INTEGER PRIMARY KEY,
    CenterName TEXT NOT NULL,
    RegionId INTEGER NOT NULL,
    RegionName TEXT NOT NULL
);
CREATE TABLE RegionalBudgets (
    BudgetId INTEGER PRIMARY KEY,
    RegionId INTEGER NOT NULL,
    PeriodCode TEXT NOT NULL,
    BudgetCents INTEGER NOT NULL,
    BudgetAmount NUMERIC(14,2) NOT NULL
);
CREATE INDEX RegionalBudgetsRegionPeriod ON RegionalBudgets (RegionId, PeriodCode);
"""


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _new_sqlite(path: Path) -> sqlite3.Connection:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    connection = sqlite3.connect(str(path))
    connection.execute("PRAGMA journal_mode=OFF")
    connection.execute("PRAGMA synchronous=OFF")
    connection.execute("PRAGMA temp_store=FILE")
    return connection


def _insert_batched(connection: sqlite3.Connection, sql: str, rows, batch_size: int = 5000) -> int:
    batch = []
    total = 0
    with connection:
        for row in rows:
            batch.append(tuple(row))
            if len(batch) >= batch_size:
                connection.executemany(sql, batch)
                total += len(batch)
                batch.clear()
        if batch:
            connection.executemany(sql, batch)
            total += len(batch)
    return total


def _employee_tuple(employee: recipe.Employee):
    return (employee.employee_id, employee.first_name, employee.last_name,
            employee.full_name, employee.gender, employee.hire_date)


def write_postings(path: Path, scale: str, employees: list[recipe.Employee], variant: str) -> int:
    connection = _new_sqlite(path)
    try:
        connection.executescript(POSTINGS_SCHEMA)
        return _insert_batched(
            connection,
            "INSERT INTO PayrollPostings (PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount) "
            "VALUES (?, ?, ?, ?, ?)",
            recipe.posting_rows(scale, employees, variant),
        )
    finally:
        connection.close()


def write_employees(path: Path, scale: str, employees: list[recipe.Employee],
                    variant: str, with_periods: bool = True) -> tuple[int, int]:
    connection = _new_sqlite(path)
    try:
        connection.executescript(EMPLOYEES_SCHEMA)
        employee_rows = [] if variant == "empty_employees" else [_employee_tuple(e) for e in employees]
        employees_written = _insert_batched(
            connection,
            "INSERT INTO EmployeeDirectory (EmployeeId, FirstName, LastName, FullName, Gender, HireDate) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            employee_rows,
        )
        periods_written = 0
        if with_periods:
            periods_written = _insert_batched(
                connection,
                "INSERT INTO FiscalPeriods (PeriodCode, PeriodName) VALUES (?, ?)",
                recipe.period_rows(scale),
            )
        return employees_written, periods_written
    finally:
        connection.close()


def write_assignments(path: Path, scale: str, employees: list[recipe.Employee], variant: str) -> int:
    connection = _new_sqlite(path)
    try:
        connection.executescript(ASSIGNMENTS_SCHEMA)
        return _insert_batched(
            connection,
            "INSERT INTO EmployeeAssignment (EmployeeId, CostCenterId) VALUES (?, ?)",
            recipe.assignment_rows(scale, employees, variant),
        )
    finally:
        connection.close()


def write_centers(path: Path, scale: str, employees: list[recipe.Employee],
                  variant: str, with_budgets: bool = True) -> tuple[int, int]:
    connection = _new_sqlite(path)
    try:
        connection.executescript(CENTERS_SCHEMA)
        centers_written = _insert_batched(
            connection,
            "INSERT INTO CostCenter (CostCenterId, CenterName, RegionId, RegionName) VALUES (?, ?, ?, ?)",
            recipe.center_rows(variant),
        )
        budgets_written = 0
        if with_budgets:
            budgets_written = _insert_batched(
                connection,
                "INSERT INTO RegionalBudgets (BudgetId, RegionId, PeriodCode, BudgetCents, BudgetAmount) "
                "VALUES (?, ?, ?, ?, ?)",
                recipe.budget_rows(scale, employees),
            )
        return centers_written, budgets_written
    finally:
        connection.close()


DISTRIBUTION_FILES = {
    "postings": "payroll-postings.sqlite3",
    "employees": "payroll-employees.sqlite3",
    "assignments": "payroll-assignments.sqlite3",
    "centers": "payroll-centers.sqlite3",
}


def write_distribution_sources(directory: Path, scale: str,
                               employees: list[recipe.Employee]) -> dict:
    """Writes the four local SQLite source files for the distributable samples.

    No unified reference database and no variant databases are written; the
    sources carry only the tables the four sample reports read.
    """
    directory.mkdir(parents=True, exist_ok=True)
    postings_path = directory / DISTRIBUTION_FILES["postings"]
    employees_path = directory / DISTRIBUTION_FILES["employees"]
    assignments_path = directory / DISTRIBUTION_FILES["assignments"]
    centers_path = directory / DISTRIBUTION_FILES["centers"]
    postings_rows = write_postings(postings_path, scale, employees, "base")
    employee_rows, period_rows = write_employees(employees_path, scale, employees, "base",
                                                  with_periods=True)
    assignment_rows = write_assignments(assignments_path, scale, employees, "base")
    center_rows, budget_rows = write_centers(centers_path, scale, employees, "base",
                                             with_budgets=True)
    return {
        "files": {
            "postings": str(postings_path.resolve()),
            "employees": str(employees_path.resolve()),
            "assignments": str(assignments_path.resolve()),
            "centers": str(centers_path.resolve()),
        },
        "rows": {
            "PayrollPostings": postings_rows,
            "EmployeeDirectory": employee_rows,
            "FiscalPeriods": period_rows,
            "EmployeeAssignment": assignment_rows,
            "CostCenter": center_rows,
            "RegionalBudgets": budget_rows,
        },
    }


def write_reference(path: Path, scale: str, employees: list[recipe.Employee]) -> dict:
    """One unified SQLite database with all base source tables (the SQL oracle copy)."""
    connection = _new_sqlite(path)
    try:
        connection.executescript(POSTINGS_SCHEMA)
        connection.executescript(EMPLOYEES_SCHEMA)
        connection.executescript(ASSIGNMENTS_SCHEMA)
        connection.executescript(CENTERS_SCHEMA)
        counts = {}
        counts["PayrollPostings"] = _insert_batched(
            connection,
            "INSERT INTO PayrollPostings (PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount) "
            "VALUES (?, ?, ?, ?, ?)",
            recipe.posting_rows(scale, employees, "base"),
        )
        counts["EmployeeDirectory"] = _insert_batched(
            connection,
            "INSERT INTO EmployeeDirectory (EmployeeId, FirstName, LastName, FullName, Gender, HireDate) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            [_employee_tuple(e) for e in employees],
        )
        counts["FiscalPeriods"] = _insert_batched(
            connection,
            "INSERT INTO FiscalPeriods (PeriodCode, PeriodName) VALUES (?, ?)",
            recipe.period_rows(scale),
        )
        counts["EmployeeAssignment"] = _insert_batched(
            connection,
            "INSERT INTO EmployeeAssignment (EmployeeId, CostCenterId) VALUES (?, ?)",
            recipe.assignment_rows(scale, employees, "base"),
        )
        counts["CostCenter"] = _insert_batched(
            connection,
            "INSERT INTO CostCenter (CostCenterId, CenterName, RegionId, RegionName) VALUES (?, ?, ?, ?)",
            recipe.center_rows("base"),
        )
        counts["RegionalBudgets"] = _insert_batched(
            connection,
            "INSERT INTO RegionalBudgets (BudgetId, RegionId, PeriodCode, BudgetCents, BudgetAmount) "
            "VALUES (?, ?, ?, ?, ?)",
            recipe.budget_rows(scale, employees),
        )
        return counts
    finally:
        connection.close()


VARIANTS_SMALL = ["base", "missing", "duplicate", "invalid_center", "negative",
                  "empty_centers", "empty_employees", "collision_b"]


def generate(state_dir: Path, scale: str, variants: list[str] | None = None,
             docker_bin: str = "docker", write_reference_database: bool = True) -> dict:
    params = recipe.scale_parameters(scale)
    if variants is None:
        variants = VARIANTS_SMALL if scale == "small" else ["base"]
    unknown = [v for v in variants if v not in VARIANTS_SMALL]
    if unknown:
        raise recipe.RecipeError(f"unknown variant(s): {unknown}")

    employees = recipe.employees_for_scale(scale, state_dir, docker_bin=docker_bin)
    root = state_dir / "sqlite" / scale
    files: dict[str, dict] = {}

    def record(relative: str, path: Path, rows: int, kind: str, variant: str):
        files[relative] = {
            "kind": kind,
            "variant": variant,
            "bytes": path.stat().st_size,
            "sha256": _sha256_file(path),
            "rows": rows,
        }

    for variant in variants:
        directory = root / variant
        if variant in ("base", "negative", "collision_b"):
            posting_variant = {"base": "base", "negative": "negative", "collision_b": "collision_b"}[variant]
            path = directory / "postings.sqlite3"
            count = write_postings(path, scale, employees, posting_variant)
            record(f"{variant}/postings.sqlite3", path, count, "postings", posting_variant)
        if variant in ("base", "empty_employees"):
            path = directory / "employees.sqlite3"
            emp_count, period_count = write_employees(path, scale, employees, variant)
            record(f"{variant}/employees.sqlite3", path, emp_count, "employees", variant)
            files[f"{variant}/employees.sqlite3"]["periodRows"] = period_count
        if variant in ("base", "missing", "duplicate", "invalid_center", "collision_b"):
            assignment_variant = {
                "base": "base",
                "missing": "missing",
                "duplicate": "duplicate",
                "invalid_center": "invalid_center",
                "collision_b": "collision_b",
            }[variant]
            path = directory / "assignments.sqlite3"
            count = write_assignments(path, scale, employees, assignment_variant)
            record(f"{variant}/assignments.sqlite3", path, count, "assignments", assignment_variant)
        if variant in ("base", "empty_centers", "collision_b"):
            center_variant = {"base": "base", "empty_centers": "empty_centers",
                              "collision_b": "collision_b"}[variant]
            path = directory / "centers.sqlite3"
            center_count, budget_count = write_centers(path, scale, employees, center_variant)
            record(f"{variant}/centers.sqlite3", path, center_count, "centers", center_variant)
            files[f"{variant}/centers.sqlite3"]["budgetRows"] = budget_count

    reference_counts = None
    if write_reference_database and ("base" in variants or scale == "small"):
        reference_path = root / "reference.sqlite3"
        reference_counts = write_reference(reference_path, scale, employees)
        record("reference.sqlite3", reference_path, sum(reference_counts.values()), "reference", "base")
        files["reference.sqlite3"]["tables"] = reference_counts

    manifest = recipe.recipe_manifest(scale, employees)
    manifest["files"] = files
    manifest["variants"] = variants
    manifest_path = state_dir / ("manifest-" + scale + ".json")
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = manifest_path.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(manifest, indent="\t", sort_keys=True) + "\n", encoding="utf-8")
    os.replace(temporary, manifest_path)
    return manifest


def main(argv: list[str]) -> int:
    import argparse
    parser = argparse.ArgumentParser(description="Generate deterministic payroll-lab SQLite fixtures.")
    parser.add_argument("--state", required=True)
    parser.add_argument("--scale", choices=sorted(recipe.SCALES), default="small")
    parser.add_argument("--variants", default=None,
                        help="comma-separated variants (default: all for small, base for large)")
    parser.add_argument("--docker", default="docker")
    parser.add_argument("--no-reference", action="store_true")
    args = parser.parse_args(argv)
    variants = None
    if args.variants:
        variants = [item.strip() for item in args.variants.split(",") if item.strip()]
    manifest = generate(Path(args.state).resolve(), args.scale, variants=variants,
                        docker_bin=args.docker,
                        write_reference_database=not args.no_reference)
    print(json.dumps({"scale": args.scale, "files": len(manifest["files"]),
                      "postings": manifest["postings"], "employees": manifest["employees"],
                      "manifest": str(Path(args.state).resolve() / ("manifest-" + args.scale + ".json"))}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
