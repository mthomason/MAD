#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Non-secret source-binding templates for the payroll MADQL programs.

Generates a bindings JSON document (source nickname -> endpoint) for either
the SQLite fixtures in the lab state or the live lab targets recorded in
`credentials.json`.  Passwords never appear in the output; live templates are
meant to be used with `mad credentials template` and a separate envelope
directory.

Usage:
    python3 bindings_template.py --state DIR --scale small --mode sqlite \
        --config base [--relative] [--out FILE]
    python3 bindings_template.py --state DIR --scale small --mode live \
        --config base [--out FILE]
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

SOURCE_NAMES = ["payroll", "employees", "periods", "assignments", "centers", "budgets"]

SQLITE_KIND_FILES = {
    "payroll": "postings.sqlite3",
    "employees": "employees.sqlite3",
    "periods": "employees.sqlite3",
    "assignments": "assignments.sqlite3",
    "centers": "centers.sqlite3",
    "budgets": "centers.sqlite3",
}

# variant -> {source nickname: fixture directory under sqlite/<scale>/}
SQLITE_VARIANT_DIRECTORIES = {
    "base": {},
    "missing_assignment": {"assignments": "missing"},
    "duplicate_assignment": {"assignments": "duplicate"},
    "invalid_center": {"assignments": "invalid_center"},
    "negative_adjustment": {"payroll": "negative"},
    "empty_centers": {"centers": "empty_centers", "budgets": "empty_centers"},
    "empty_employees": {"employees": "empty_employees", "periods": "empty_employees"},
    "collision_b": {"payroll": "collision_b", "assignments": "collision_b",
                    "centers": "collision_b", "budgets": "collision_b"},
    "swapped_bindings": {"assignments": "collision_b"},
}

SQLITE_VARIANT_DESCRIPTIONS = {
    "base": "all base fixtures",
    "missing_assignment": "assignments=missing/assignments.sqlite3; others base",
    "duplicate_assignment": "assignments=duplicate/assignments.sqlite3; others base",
    "invalid_center": "assignments=invalid_center/assignments.sqlite3; others base",
    "negative_adjustment": "postings=negative/postings.sqlite3; others base",
    "empty_centers": "centers=empty_centers/centers.sqlite3 (also supplies budgets table); others base",
    "empty_employees": "employees=empty_employees/employees.sqlite3 (also supplies periods table); others base",
    "collision_b": "postings=collision_b/postings.sqlite3; assignments=collision_b/assignments.sqlite3; "
                   "centers=collision_b/centers.sqlite3; employees base",
    "swapped_bindings": "assignments=collision_b/assignments.sqlite3 (shifted centers); "
                        "centers/postings/employees base",
}

# variant -> {source nickname: credentials.json target name}
LIVE_VARIANT_TARGETS = {
    "base": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments",
        "centers": "centers",
        "budgets": "budgets",
    },
    "missing_assignment": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments_missing",
        "centers": "centers",
        "budgets": "budgets",
    },
    "duplicate_assignment": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments_duplicate",
        "centers": "centers",
        "budgets": "budgets",
    },
    "invalid_center": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments_invalid",
        "centers": "centers",
        "budgets": "budgets",
    },
    "negative_adjustment": {
        "payroll": "payroll_negative",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments",
        "centers": "centers",
        "budgets": "budgets",
    },
    "empty_centers": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "assignments",
        "centers": "centers_empty",
        "budgets": "budgets",
    },
    "empty_employees": {
        "payroll": "payroll",
        "employees": "employees_empty",
        "periods": "periods",
        "assignments": "assignments",
        "centers": "centers",
        "budgets": "budgets",
    },
    "collision_b": {
        "payroll": "payroll_b",
        "employees": "employees_b",
        "periods": "periods",
        "assignments": "collision_b_assignments",
        "centers": "collision_b_centers",
        "budgets": "budgets",
    },
    "swapped_bindings": {
        "payroll": "payroll",
        "employees": "employees",
        "periods": "periods",
        "assignments": "collision_b_assignments",
        "centers": "collision_a_centers",
        "budgets": "budgets",
    },
}


def build_sqlite_bindings(state_dir: Path, scale: str, variant: str = "base",
                          absolute: bool = True, sources: list[str] | None = None,
                          require: bool = True) -> dict:
    if variant not in SQLITE_VARIANT_DIRECTORIES:
        raise ValueError(f"unknown variant {variant!r}")
    state_dir = Path(state_dir).resolve()
    selected = sources or SOURCE_NAMES
    bindings = {}
    for source in selected:
        directory = SQLITE_VARIANT_DIRECTORIES[variant].get(source, "base")
        path = state_dir / "sqlite" / scale / directory / SQLITE_KIND_FILES[source]
        if not path.exists():
            if require:
                raise FileNotFoundError(f"SQLite fixture for {source} not found: {path}")
            file_text = str(path) if absolute else os.path.relpath(path, state_dir)
        else:
            file_text = str(path) if absolute else os.path.relpath(path, state_dir)
        bindings[source] = {"driver": "sqlite3", "file": file_text}
    return bindings


def live_targets(state_dir: Path, variant: str = "base") -> dict[str, dict]:
    if variant not in LIVE_VARIANT_TARGETS:
        raise ValueError(f"unknown variant {variant!r}")
    credentials_path = Path(state_dir).resolve() / "credentials.json"
    if not credentials_path.exists():
        raise FileNotFoundError(f"lab credentials state not found: {credentials_path}")
    credentials = json.loads(credentials_path.read_text(encoding="utf-8"))
    targets = credentials.get("targets") or {}
    selected = {}
    for source, target_name in LIVE_VARIANT_TARGETS[variant].items():
        target = targets.get(target_name)
        if target is None:
            raise KeyError(f"credentials.json has no target {target_name!r} for {source!r}")
        selected[source] = target
    return selected


def build_live_bindings(state_dir: Path, variant: str = "base",
                        sources: list[str] | None = None,
                        include_transport: bool = True) -> tuple[dict, dict]:
    """Returns (bindings_without_secrets, source -> target record)."""
    all_targets = live_targets(state_dir, variant)
    selected_sources = sources or [s for s in SOURCE_NAMES if s in all_targets]
    bindings = {}
    target_map = {}
    for source in selected_sources:
        if source not in all_targets:
            raise KeyError(f"variant {variant!r} has no live target mapping for {source!r}")
        target = all_targets[source]
        entry = {
            "driver": target["driver"],
            "host": target["host"],
            "port": int(target["port"]),
            "database": target["database"],
        }
        if target.get("instance"):
            entry["instance"] = target["instance"]
        if include_transport:
            entry["transport"] = "prefer"
        bindings[source] = entry
        target_map[source] = target
    return bindings, target_map


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Emit non-secret payroll MADQL bindings JSON.")
    parser.add_argument("--state", default=str(Path(__file__).resolve().parent.parent / ".state"))
    parser.add_argument("--scale", choices=["small", "large"], default="small")
    parser.add_argument("--mode", choices=["sqlite", "live"], default="sqlite")
    parser.add_argument("--config", default="base")
    parser.add_argument("--sources", default="",
                        help="comma-separated subset of source nicknames (default all)")
    parser.add_argument("--relative", action="store_true",
                        help="SQLite paths relative to --state instead of absolute")
    parser.add_argument("--out", default=None)
    args = parser.parse_args(argv)
    sources = [s.strip() for s in args.sources.split(",") if s.strip()] or None
    if args.mode == "sqlite":
        bindings = build_sqlite_bindings(Path(args.state), args.scale, args.config,
                                         absolute=not args.relative, sources=sources)
    else:
        bindings, _ = build_live_bindings(Path(args.state), args.config, sources=sources)
    text = json.dumps(bindings, indent="\t", sort_keys=True) + "\n"
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
