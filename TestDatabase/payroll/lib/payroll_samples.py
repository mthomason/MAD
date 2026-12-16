# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Build the payroll .mad sample documents from the deterministic fixtures.

The native tool TestDatabase/payroll/Tools/MADPayrollSampleMaker.m does the
store and layout authoring through the production writers.  This script
prepares its non-secret source configuration (SQLite files beside the sample or
the lab's live endpoints), runs the tool, and verifies the portable documents.
"""

from __future__ import annotations

import argparse
import bz2
import io
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_recipe as recipe  # noqa: E402
import payroll_generate as generate  # noqa: E402
import payroll_live as live  # noqa: E402
import payroll_oracle as oracle_mod  # noqa: E402

TOOL = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-sample-maker"
DEFAULT_CLI = live.repo_root() / "Mac" / "build" / "mad-cli" / "mad"

FAMILIES = ["flagship", "control", "exceptions", "budget"]
FAMILY_FILES = {
    "flagship": "Payroll Allocation by Region.mad",
    "control": "Payroll Control Statement.mad",
    "exceptions": "Payroll Exceptions.mad",
    "budget": "Regional Budget Review.mad",
}

SQLITE_FILES = {
    "postings": "payroll-postings.sqlite3",
    "employees": "payroll-employees.sqlite3",
    "assignments": "payroll-assignments.sqlite3",
    "centers": "payroll-centers.sqlite3",
}

# Variant -> (posting variant, employee variant, assignment variant, center variant)
SQLITE_VARIANTS = {
    "base": ("base", "base", "base", "base"),
    "missing_assignment": ("base", "base", "missing", "base"),
    "duplicate_assignment": ("base", "base", "duplicate", "base"),
    "invalid_center": ("base", "base", "invalid_center", "base"),
    "negative_adjustment": ("negative", "base", "base", "base"),
    "empty_centers": ("base", "base", "base", "empty_centers"),
    "empty_employees": ("base", "empty_employees", "base", "base"),
    "collision_b": ("collision_b", "base", "collision_b", "collision_b"),
    "swapped_bindings": ("base", "base", "collision_b", "base"),
}

LIVE_VARIANTS = {
    "base": {"postings": "payroll", "employees": "employees", "assignments": "assignments",
             "centers": "centers", "periods": "periods", "budgets": "budgets"},
    "missing_assignment": {"postings": "payroll", "employees": "employees",
                           "assignments": "assignments_missing", "centers": "centers"},
    "duplicate_assignment": {"postings": "payroll", "employees": "employees",
                             "assignments": "assignments_duplicate", "centers": "centers"},
    "invalid_center": {"postings": "payroll", "employees": "employees",
                       "assignments": "assignments_invalid", "centers": "centers"},
    "negative_adjustment": {"postings": "payroll_negative", "employees": "employees",
                            "assignments": "assignments", "centers": "centers"},
    "empty_centers": {"postings": "payroll", "employees": "employees",
                      "assignments": "assignments", "centers": "centers_empty"},
    "empty_employees": {"postings": "payroll", "employees": "employees_empty",
                        "assignments": "assignments", "centers": "centers"},
    "collision_b": {"postings": "payroll_b", "employees": "employees_b",
                    "assignments": "collision_b_assignments", "centers": "collision_b_centers"},
    "swapped_bindings": {"postings": "payroll", "employees": "employees",
                         "assignments": "collision_b_assignments", "centers": "collision_a_centers"},
}


class SampleError(RuntimeError):
    pass


def _sqlite_source_path(state_dir: Path, scale: str, key: str, variant: str) -> Path:
    posting_variant, employee_variant, assignment_variant, center_variant = SQLITE_VARIANTS[variant]
    if key == "postings":
        directory = posting_variant
        filename = "postings.sqlite3"
    elif key == "employees":
        directory = employee_variant
        filename = "employees.sqlite3"
    elif key == "assignments":
        directory = assignment_variant
        filename = "assignments.sqlite3"
    else:
        directory = center_variant
        filename = "centers.sqlite3"
    path = state_dir / "sqlite" / scale / directory / filename
    if not path.exists():
        # A variant directory holds only its changed table; a missing file is an
        # error rather than a fallback.
        if directory == "base":
            raise SampleError(f"missing SQLite fixture {path}; run payroll-lab.sh seed first")
        raise SampleError(f"missing variant SQLite fixture {path}")
    return path


def prepare_sqlite_sources(state_dir: Path, scale: str, variant: str, directory: Path) -> dict:
    directory.mkdir(parents=True, exist_ok=True)
    sources = {}
    files = {}
    for key in ("postings", "employees", "assignments", "centers"):
        source = _sqlite_source_path(state_dir, scale, key, variant)
        target = directory / SQLITE_FILES[key]
        if not target.exists() or target.read_bytes() != source.read_bytes():
            shutil.copyfile(source, target)
        files[key] = str(target.resolve())
    for key in ("postings", "employees", "assignments", "centers"):
        sources[key] = {"driver": "sqlite3", "file": files[key]}
    sources["periods"] = {"driver": "sqlite3", "file": files["employees"]}
    sources["budgets"] = {"driver": "sqlite3", "file": files["centers"]}
    return sources


def load_targets(state_dir: Path) -> dict:
    credentials = live.load_credentials(state_dir)
    return live.build_targets(credentials, credentials.get("scale"))


def prepare_live_sources(state_dir: Path, variant: str) -> dict:
    targets = load_targets(state_dir)
    mapping = LIVE_VARIANTS[variant]
    sources = {}
    for key in ("postings", "employees", "assignments", "centers", "periods", "budgets"):
        if key not in mapping:
            continue
        target = targets[mapping[key]]
        entry = {
            "driver": target["driver"],
            "host": target["host"],
            "port": target["port"],
            "database": target["database"],
            "username": target["username"],
            "password": target["password"],
        }
        if target["driver"] == "sqlserver":
            entry["server"] = target["host"]
        sources[key] = entry
    return sources


def run_maker(output_dir: Path, config_path: Path, family: str, variant: str) -> None:
    if not TOOL.exists():
        raise SampleError(f"native sample maker missing: {TOOL}; run TestDatabase/payroll/build-tools.sh maker")
    proc = subprocess.run([str(TOOL), str(output_dir), str(config_path), family, variant],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        raise SampleError(f"sample maker failed for {family} ({variant}): "
                          + live.sanitize(proc.stderr.strip() or proc.stdout.strip()))
    if proc.stdout.strip():
        print(proc.stdout.strip())


def build_variant(state_dir: Path, out_root: Path, mode: str, scale: str, variant: str,
                  families: list[str]) -> dict:
    label = variant if variant == "base" else variant
    target_dir = out_root / ("sqlite" if variant == "base" else f"sqlite-variants/{variant}") \
        if mode == "sqlite" else out_root / ("live" if variant == "base" else f"live-variants/{variant}")
    target_dir.mkdir(parents=True, exist_ok=True)
    if mode == "sqlite":
        sources = prepare_sqlite_sources(state_dir, scale, variant, target_dir)
    else:
        sources = prepare_live_sources(state_dir, variant)
    config = {"mode": mode, "variant": variant, "scale": scale, "sources": sources}
    config_path = state_dir / "tmp" / f"config-{mode}-{scale}-{variant}-{os.getpid()}.json"
    config_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(config_path.parent, 0o700)
    config_payload = (json.dumps(config, indent="\t") + "\n").encode("utf-8")
    config_fd = os.open(str(config_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(config_fd, config_payload)
        os.fchmod(config_fd, 0o600)
    finally:
        os.close(config_fd)
    built = []
    try:
        for family in families:
            run_maker(target_dir, config_path, family, variant)
            built.append(FAMILY_FILES[family])
    finally:
        config_path.unlink(missing_ok=True)
    return {"mode": mode, "scale": scale, "variant": variant, "directory": str(target_dir),
            "documents": built}


def build(state_dir: Path, scale: str, mode: str, outputs: dict | None = None) -> dict:
    if not TOOL.exists():
        raise SampleError(f"native sample maker missing: {TOOL}; run TestDatabase/payroll/build-tools.sh maker")
    out_root = state_dir / "samples"
    if outputs is not None:
        out_root = outputs
    results = []
    variant_scale = scale == "small"
    if mode in ("sqlite", "all"):
        # The small all-SQLite sample is the primary portable deliverable.
        results.append(build_variant(state_dir, out_root, "sqlite", scale, "base", FAMILIES))
        if variant_scale:
            for variant in ("missing_assignment", "duplicate_assignment", "collision_b", "swapped_bindings"):
                results.append(build_variant(state_dir, out_root, "sqlite", scale, variant, ["flagship"]))
            for variant in ("missing_assignment", "duplicate_assignment", "invalid_center",
                            "negative_adjustment", "empty_centers", "empty_employees"):
                results.append(build_variant(state_dir, out_root, "sqlite", scale, variant, ["exceptions"]))
    if mode in ("live", "all"):
        results.append(build_variant(state_dir, out_root, "live", scale, "base", FAMILIES))
        if variant_scale:
            for variant in ("missing_assignment", "duplicate_assignment", "collision_b", "swapped_bindings"):
                results.append(build_variant(state_dir, out_root, "live", scale, variant, ["flagship"]))
            for variant in ("missing_assignment", "duplicate_assignment", "invalid_center",
                            "negative_adjustment", "empty_centers", "empty_employees"):
                results.append(build_variant(state_dir, out_root, "live", scale, variant, ["exceptions"]))
    summary = {"scale": scale, "mode": mode, "out": str(out_root), "built": results,
               "finishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    record = state_dir / f"samples-{mode}-{scale}.json"
    record.write_text(json.dumps(summary, indent="\t") + "\n", encoding="utf-8")
    return summary


def default_distribution_directory() -> Path:
    return live.repo_root() / "Samples" / "Reports" / "Payroll"


def build_distribution(out_dir: Path) -> dict:
    """Rebuilds the four redistributable samples and their local SQLite files.

    The sources use deterministic synthetic employee records (same employee ids
    and totals as the small lab fixture) so the folder contains no third-party
    data.  Source bindings are rewritten to bare filenames beside each .mad.
    """
    if not TOOL.exists():
        raise SampleError(f"native sample maker missing: {TOOL}; run TestDatabase/payroll/build-tools.sh maker")
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    employees = recipe.synthetic_employees()
    source_info = generate.write_distribution_sources(out_dir, "small", employees)
    sources = {}
    for key in ("postings", "employees", "assignments", "centers"):
        sources[key] = {"driver": "sqlite3", "file": source_info["files"][key]}
    sources["periods"] = {"driver": "sqlite3", "file": source_info["files"]["employees"]}
    sources["budgets"] = {"driver": "sqlite3", "file": source_info["files"]["centers"]}
    built = []
    with tempfile.TemporaryDirectory(prefix="mad-payroll-distribution-") as temporary:
        config_path = Path(temporary) / "config.json"
        config = {"mode": "sqlite", "variant": "base", "scale": "small", "sources": sources}
        config_path.write_text(json.dumps(config, indent="\t") + "\n", encoding="utf-8")
        os.chmod(config_path, 0o600)
        for family in FAMILIES:
            run_maker(out_dir, config_path, family, "base")
            built.append(FAMILY_FILES[family])
    leftovers = [path.name for path in out_dir.iterdir()
                 if path.name.startswith((".leaf-", ".single-"))]
    if leftovers:
        raise SampleError("sample maker left temporary files: " + ", ".join(sorted(leftovers)))
    return {
        "mode": "distribution",
        "out": str(out_dir),
        "documents": built,
        "sources": source_info["files"],
        "rows": source_info["rows"],
        "finishedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


# ---------------------------------------------------------------- verifying ---

def _run_cli(cli: str, args: list[str], check: bool = True):
    env = os.environ.copy()
    env.setdefault("MAD_CLI_MESSAGES", str(live.repo_root() / "CLI" / "Resources" / "Messages.json"))
    proc = subprocess.run([cli] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, env=env)
    if check and proc.returncode != 0:
        raise SampleError("mad " + " ".join(args[:2]) + " failed: " + live.sanitize(proc.stderr.strip()[:1000]))
    return proc


def _entry_digest(columns, rows, domain):
    import hashlib
    digest = hashlib.sha256()
    digest.update(domain.encode("utf-8"))
    digest.update(b"\n")
    digest.update(recipe.canonical_json(list(columns)).encode("utf-8"))
    digest.update(b"\n")
    for row in rows:
        digest.update(recipe.canonical_json(list(row)).encode("utf-8"))
        digest.update(b"\n")
    return digest.hexdigest()


def _project_rows(payload, expected_columns):
    columns = payload["columns"]
    names = [column["name"] for column in columns]
    index = {name: i for i, name in enumerate(names)}
    type_by_name = {column["name"]: column["type"] for column in columns}
    missing = [name for name in expected_columns if name not in index]
    if missing:
        raise SampleError("result is missing expected columns: " + ", ".join(missing))
    projected = []
    for row in payload["rows"]:
        values = []
        for name in expected_columns:
            value = row[index[name]]
            kind = type_by_name[name]
            if value is None:
                values.append(None)
            elif kind == "Integer":
                if not isinstance(value, int) or isinstance(value, bool):
                    raise SampleError(f"column {name} is not a JSON integer: {value!r}")
                values.append(value)
            elif kind in ("Number", "Numeric", "Decimal"):
                # Exact decimals may be canonical plain text without trailing
                # fraction zeros ("3090.3"); accept only an exact value at two
                # decimal places.  More than two digits (including binary
                # artifacts such as 1158.3799999999999) must fail verification.
                if not isinstance(value, str):
                    raise SampleError(f"column {name} is not a decimal string: {value!r}")
                match = re.fullmatch(r"(-?(?:0|[1-9]\d*))(?:\.(\d+))?", value)
                if not match:
                    raise SampleError(f"column {name} is not a decimal string: {value!r}")
                fraction = match.group(2) or ""
                if len(fraction) > 2:
                    raise SampleError(f"column {name} has more than 2 decimal digits: {value!r}")
                values.append(f"{match.group(1)}.{fraction.ljust(2, '0')}")
            else:
                if not isinstance(value, str):
                    raise SampleError(f"column {name} is not a string: {value!r}")
                values.append(value)
        projected.append(tuple(values))
    return projected


def _sort_projected(rows, columns, kind):
    def optional(value):
        return (1, 0) if value is None else (0, value)
    if kind == "allocation":
        return sorted(rows, key=lambda r: (optional(r[9]), optional(r[7]), r[0], r[1]))
    if kind == "control":
        return sorted(rows, key=lambda r: (r[0], r[1]))
    if kind == "budget_detail":
        return sorted(rows, key=lambda r: (optional(r[9]), r[2], optional(r[7]), r[0]))
    if kind == "control_report":
        def report_key(row):
            values = dict(zip(columns, row))
            return (optional(values["RegionId"]), values["CenterName"],
                    values["PostingId"], values["EmployeeId"])
        return sorted(rows, key=report_key)
    raise SampleError(f"unknown sort kind {kind}")


def _check_payload(payload, expected_entry, domain, columns, sort_kind, check, label):
    check(f"{label}.rowCount", payload["rowCount"] == expected_entry["rows"],
          f"observed {payload['rowCount']} expected {expected_entry['rows']}")
    try:
        projected = _project_rows(payload, columns)
    except SampleError as exc:
        raise SampleError(f"{label}: {exc}")
    ordered = _sort_projected(projected, columns, sort_kind)
    digest = _entry_digest(columns, ordered, domain)
    check(f"{label}.contentDigest", digest == expected_entry["digest"],
          f"observed {digest} expected {expected_entry['digest']}")
    return projected


def _verify_entry(cli, doc, expected_entry, domain, columns, sort_kind, check, label):
    refreshed = _run_cli(cli, ["refresh", str(doc), "--json"])
    info = json.loads(refreshed.stdout)
    check(f"{label}.refresh", info.get("ok") is True and info.get("published") is True,
          json.dumps(info.get("error", {}))[:300])
    result = _run_cli(cli, ["result", str(doc), "--format", "json"])
    payload = json.loads(result.stdout)
    _check_payload(payload, expected_entry, domain, columns, sort_kind, check, label)
    return payload


def _rendered_pages(cli, doc):
    exported = _run_cli(cli, ["export", str(doc), "--format", "json-report"])
    report = json.loads(exported.stdout)
    return report.get("report", {}).get("pages", [])


def _rendered_lines(cli, doc):
    return _rendered_pages(cli, doc)


def _line_texts(section):
    texts = []
    for row in section.get("rows", []):
        texts.append([line.get("text", "") for line in row.get("lines", [])])
    return texts


def _section_texts(section):
    return [line.get("text", "") for row in section.get("rows", [])
            for line in row.get("lines", [])]


def _nonempty_texts(section):
    return [text for text in _section_texts(section) if text != ""]


def _section_entries(section):
    entries = []
    for row in section.get("rows", []):
        for line in row.get("lines", []):
            frame = line.get("frame") or [0.0, 0.0, 0.0, 0.0]
            try:
                x, y, w, h = (float(frame[i]) for i in range(4))
            except (TypeError, ValueError, IndexError):
                x = y = w = h = 0.0
            entries.append({"text": line.get("text", ""), "x": x, "y": y, "w": w, "h": h,
                            "centerY": y + h / 2.0})
    return entries


def _sections_of_type(pages, section_type, level=None, visible=True):
    sections = []
    for page in pages:
        for section in page.get("sections", []):
            if section.get("type") != section_type:
                continue
            if level is not None and section.get("groupLevel") != level:
                continue
            if visible is not None and bool(section.get("visible", True)) != visible:
                continue
            sections.append(section)
    return sections


def _values_on_label_row(section, label_text, min_x):
    entries = _section_entries(section)
    label = next((entry for entry in entries if entry["text"] == label_text), None)
    if label is None:
        return None, []
    values = [entry for entry in entries
              if entry is not label and entry["text"] != "" and entry["x"] >= min_x
              and abs(entry["centerY"] - label["centerY"]) <= 2.5]
    values.sort(key=lambda entry: (entry["x"], entry["y"]))
    return label, [entry["text"] for entry in values]


def _usd(cents):
    sign = "-" if cents < 0 else ""
    value = abs(int(cents))
    return f"{sign}${value // 100:,}.{value % 100:02d}"


def _verify_base_documents(cli, doc_dir: Path, expected: dict, domain_base: str, check) -> None:
    # Base documents: row content against the independent oracle, then the
    # rendered report (group headers, subtotals and totals from the layout).
    flagship_payload = _verify_entry(
        cli, doc_dir / FAMILY_FILES["flagship"],
        expected["flagship"]["nodes"]["PayrollAllocation"],
        domain_base + ":flagship-base.PayrollAllocation",
        oracle_mod.ALLOCATION_COLS, "allocation", check, "flagship")
    flagship_totals = {}
    for row in flagship_payload["rows"]:
        entry = flagship_totals.setdefault(row[9], {"postings": 0, "cents": 0})
        entry["postings"] += 1
        entry["cents"] += int(row[3])
    expected_totals = {r["regionId"]: {"postings": r["postings"], "cents": r["grossCents"]}
                       for r in expected["flagship"]["summary"]["regionTotals"]}
    check("flagship.regionTotals", flagship_totals == expected_totals,
          f"observed {flagship_totals} expected {expected_totals}")
    check("flagship.grandTotal",
          sum(item["cents"] for item in flagship_totals.values()) == expected["flagship"]["summary"]["grandTotalCents"],
          "grand total differs")
    pages = _rendered_pages(cli, doc_dir / FAMILY_FILES["flagship"])
    expected_regions = expected["flagship"]["summary"]["regionTotals"]
    region_headers = [_nonempty_texts(section)
                      for section in _sections_of_type(pages, "GroupHeader", level=0)]
    check("flagship.renderedRegionHeaders",
          region_headers == [["Region", str(r["regionId"])] for r in expected_regions],
          f"observed {region_headers}")
    region_footers = [_nonempty_texts(section)
                      for section in _sections_of_type(pages, "GroupFooter", level=0)]
    check("flagship.renderedRegionFooters",
          len(region_footers) == len(expected_regions)
          and region_footers == [["Region subtotal", str(r["grossCents"]), _usd(r["grossCents"])]
                                 for r in expected_regions],
          f"observed {region_footers}")
    grand = _sections_of_type(pages, "ReportFooter")
    expected_grand = expected["flagship"]["summary"]["grandTotalCents"]
    expected_postings = expected["flagship"]["nodes"]["PayrollAllocation"]["rows"]
    check("flagship.renderedGrandTotal",
          len(grand) == 1
          and _nonempty_texts(grand[0]) == ["Grand total", "Postings", str(expected_postings),
                                            str(expected_grand), _usd(expected_grand)],
          f"observed {[_nonempty_texts(section) for section in grand]}")

    control_payload = _verify_entry(
        cli, doc_dir / FAMILY_FILES["control"],
        expected["controlStatement"]["report"],
        domain_base + ":control-statement.report",
        oracle_mod.CONTROL_REPORT_COLS, "control_report", check, "control")
    period_totals = {}
    for row in control_payload["rows"]:
        entry = period_totals.setdefault(row[2], {"postings": 0, "cents": 0})
        entry["postings"] += 1
        entry["cents"] += int(row[3])
    expected_periods = {item["PeriodCode"]: {"postings": item["PostingCount"],
                                             "cents": item["PeriodGrossCents"]}
                        for item in expected["controlStatement"]["periodTotals"]}
    check("control.periodTotals", period_totals == expected_periods,
          f"observed {period_totals} expected {expected_periods}")
    pages = _rendered_pages(cli, doc_dir / FAMILY_FILES["control"])
    period_footers = [_nonempty_texts(section)
                      for section in _sections_of_type(pages, "GroupFooter", level=0)]
    check("control.renderedPeriodFooters",
          period_footers == [["Period total", "Postings", str(item["PostingCount"]),
                              str(item["PeriodGrossCents"]), _usd(item["PeriodGrossCents"])]
                             for item in expected["controlStatement"]["periodTotals"]],
          f"observed {period_footers}")
    control_grand = _sections_of_type(pages, "ReportFooter")
    control_grand_cents = expected["controlStatement"]["grandTotalCents"]
    control_postings = sum(item["PostingCount"] for item in expected["controlStatement"]["periodTotals"])
    check("control.renderedGrandTotal",
          len(control_grand) == 1
          and _nonempty_texts(control_grand[0]) == ["Grand total", "Postings", str(control_postings),
                                                    str(control_grand_cents), _usd(control_grand_cents)],
          f"observed {[_nonempty_texts(section) for section in control_grand]}")
    check("control.repeatedTotalIsNotSummed",
          sum(item["cents"] for item in period_totals.values()) == expected["controlStatement"]["grandTotalCents"]
          and expected["controlStatement"]["wrongSumOfRepeatedPeriodTotalsCents"] != expected["controlStatement"]["grandTotalCents"],
          "repeated total check")

    _verify_entry(
        cli, doc_dir / FAMILY_FILES["exceptions"],
        expected["exceptions"]["variants"]["base"]["full"],
        domain_base + ":exceptions-base.PayrollAllocation",
        oracle_mod.ALLOCATION_COLS, "allocation", check, "exceptions")
    pages = _rendered_pages(cli, doc_dir / FAMILY_FILES["exceptions"])
    exception_regions = expected["exceptions"]["variants"]["base"]["summary"]["regionTotals"]
    exception_region_footers = [_nonempty_texts(section)
                                for section in _sections_of_type(pages, "GroupFooter", level=0)]
    check("exceptions.renderedRegionFooters",
          exception_region_footers == [["Region subtotal", str(r["grossCents"]), _usd(r["grossCents"])]
                                       for r in exception_regions],
          f"observed {exception_region_footers}")
    exception_grand = _sections_of_type(pages, "ReportFooter")
    base_grand = expected["exceptions"]["variants"]["base"]["summary"]["grandTotalCents"]
    check("exceptions.renderedGrandTotal",
          len(exception_grand) == 1
          and _nonempty_texts(exception_grand[0]) == ["Grand total", str(base_grand), _usd(base_grand)],
          f"observed {[_nonempty_texts(section) for section in exception_grand]}")

    budget_payload = _verify_entry(
        cli, doc_dir / FAMILY_FILES["budget"],
        expected["budgetReview"]["detail"],
        domain_base + ":budget-review.detail",
        oracle_mod.BUDGET_DETAIL_COLS, "budget_detail", check, "budget")
    seen_budgets = {}
    for row in budget_payload["rows"]:
        key = (row[9], row[2])
        value = row[12]
        seen_budgets.setdefault(key, set()).add(value)
    for cell in expected["budgetReview"]["cells"]:
        key = (cell["RegionId"], cell["PeriodCode"])
        check(f"budget.grain.{key}", len(seen_budgets.get(key, set())) == 1,
              f"budget values {seen_budgets.get(key)}")
    pages = _rendered_pages(cli, doc_dir / FAMILY_FILES["budget"])
    expected_columns = ["Posting #", "Employee", "Cost center", "Period", "Gross (cents)", "Gross (USD)"]
    page_headers = [_nonempty_texts(section)
                    for section in _sections_of_type(pages, "PageHeader")]
    check("budget.pageHeaderColumns",
          len(page_headers) > 0 and all(texts == expected_columns for texts in page_headers),
          f"observed {page_headers[:1]}")
    body_sections = _sections_of_type(pages, "Body")
    budget_amounts = {_usd(cell["BudgetCents"]) for cell in expected["budgetReview"]["cells"]
                      if cell["BudgetCents"] is not None and cell["BudgetCents"] != 0}
    check("budget.detailHasNoBudgetColumn",
          len(body_sections) > 0
          and all(len(_nonempty_texts(section)) == 6 for section in body_sections)
          and not any(text in budget_amounts for section in body_sections
                      for text in _section_texts(section)),
          f"observed body sample {[_nonempty_texts(s) for s in body_sections[:1]]}")
    visible_period_headers = _sections_of_type(pages, "GroupHeader", level=1, visible=True)
    check("budget.periodHeaderHidden", not visible_period_headers,
          f"observed {len(visible_period_headers)} visible period headers")

    cells = expected["budgetReview"]["cells"]
    period_footers = _sections_of_type(pages, "GroupFooter", level=1)
    budget_period_ok = len(period_footers) == len(cells)
    seen_cells = []
    if budget_period_ok:
        for section in period_footers:
            actual_label, actual_values = _values_on_label_row(
                section, "Period total actual", min_x=400)
            budget_label, budget_values = _values_on_label_row(
                section, "Budget target (USD) for this region and period", min_x=400)
            if actual_label is None or budget_label is None or len(actual_values) != 2:
                budget_period_ok = False
                break
            actual_cents_text, actual_usd = actual_values
            matches = [cell for cell in cells if str(cell["ActualCents"]) == actual_cents_text]
            if len(matches) != 1:
                budget_period_ok = False
                break
            cell = matches[0]
            if actual_usd != _usd(cell["ActualCents"]):
                budget_period_ok = False
                break
            if cell["BudgetCents"] is None:
                if budget_values:
                    budget_period_ok = False
                    break
            elif budget_values != [_usd(cell["BudgetCents"])]:
                budget_period_ok = False
                break
            seen_cells.append((cell["RegionId"], cell["PeriodCode"]))
        if sorted(seen_cells) != sorted((cell["RegionId"], cell["PeriodCode"]) for cell in cells):
            budget_period_ok = False
    check("budget.renderedPeriodFooters", budget_period_ok,
          f"observed {[_nonempty_texts(section) for section in period_footers[:4]]} "
          f"expected {len(cells)} cells")
    budget_grand = _sections_of_type(pages, "ReportFooter")
    budget_grand_cents = expected["budgetReview"]["detail"]["summary"]["grandTotalCents"]
    check("budget.renderedGrandTotal",
          len(budget_grand) == 1
          and _nonempty_texts(budget_grand[0]) == ["Grand total actual", str(budget_grand_cents),
                                                    _usd(budget_grand_cents)],
          f"observed {[_nonempty_texts(section) for section in budget_grand]}")
    expected_region_cents = {}
    for cell in cells:
        expected_region_cents[cell["RegionId"]] = (expected_region_cents.get(cell["RegionId"], 0)
                                                   + cell["ActualCents"])
    region_footers = _sections_of_type(pages, "GroupFooter", level=0)
    expected_region_texts = [["Region total actual (budgets are shown per period)",
                              str(cents), _usd(cents)]
                             for _region, cents in sorted(
                                 expected_region_cents.items(),
                                 key=lambda item: (item[0] is None, item[0]))]
    actual_region_texts = [_nonempty_texts(section) for section in region_footers]
    check("budget.regionFootersPresent",
          len(region_footers) == len(expected_region_cents),
          f"observed {len(region_footers)} region footers for {len(expected_region_cents)} regions")
    check("budget.regionFooterHasNoBudget",
          actual_region_texts == expected_region_texts,
          f"observed {actual_region_texts[:2]} expected {expected_region_texts[:2]}")


def verify_sqlite(state_dir: Path, scale: str, cli: str | None = None) -> dict:
    cli = cli or os.environ.get("MAD_PAYROLL_CLI", str(DEFAULT_CLI))
    expected = json.loads((state_dir / f"expected-{scale}.json").read_text(encoding="utf-8"))
    out_root = state_dir / "samples"
    checks = []

    def check(name, ok, detail=""):
        checks.append({"name": name, "ok": bool(ok), "detail": detail})
        if not ok:
            raise SampleError(f"sample verification failed: {name}: {detail}")

    doc_dir = out_root / "sqlite"
    domain_base = f"payroll:{recipe.RECIPE_ID}:{scale}"
    _verify_base_documents(cli, doc_dir, expected, domain_base, check)

    # Variant documents: flagship variants in sqlite-variants/<name>, exceptions
    # variants in the same directory.  The oracle's exceptions.empty_employees
    # full row shape is employee-first (flagship shape), while the exceptions
    # report keeps its two side queries; verify that variant's rows separately.
    variant_dirs = out_root / "sqlite-variants"
    verify_variants = scale == "small"

    def variant_file(family, variant):
        base = FAMILY_FILES[family]
        return base[:-4] + f" ({variant}).mad"

    flagship_variants = ("missing_assignment", "duplicate_assignment", "collision_b", "swapped_bindings") if verify_variants else ()
    for variant in flagship_variants:
        doc = variant_dirs / variant / variant_file("flagship", variant)
        expected_entry = expected["variants"][variant]["nodes"]["PayrollAllocation"]
        _verify_entry(cli, doc, expected_entry,
                      domain_base + f":flagship-{variant}.PayrollAllocation",
                      oracle_mod.ALLOCATION_COLS, "allocation", check, f"variant.{variant}")
    exception_variants = ("missing_assignment", "duplicate_assignment", "invalid_center",
                          "negative_adjustment", "empty_centers", "empty_employees") if verify_variants else ()
    for variant in exception_variants:
        doc = variant_dirs / variant / variant_file("exceptions", variant)
        expected_entry = expected["exceptions"]["variants"][variant]["full"]
        _verify_entry(cli, doc, expected_entry,
                      domain_base + f":exceptions-{variant}.PayrollAllocation",
                      oracle_mod.ALLOCATION_COLS, "allocation", check, f"variant.{variant}")

    report = {"ok": True, "scale": scale, "checks": len(checks),
              "skipped": ([] if verify_variants else
                          ["variant documents are generated only at the small scale"]),
              "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
              "results": checks}
    (state_dir / f"samples-sqlite-verify-{scale}.json").write_text(
        json.dumps(report, indent="\t") + "\n", encoding="utf-8")
    return report


def _store_sqlite_bytes(mad_path: Path) -> bytes:
    data = mad_path.read_bytes()
    if not data.startswith(b"MADFILE"):
        raise SampleError(f"{mad_path.name} is not a portable MAD document")
    offset = data.find(b"BZh9")
    if offset < 0:
        raise SampleError(f"{mad_path.name} has no compressed store archive")
    with bz2.BZ2File(io.BytesIO(data[offset:])) as handle:
        archive_bytes = handle.read()
    with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as archive:
        try:
            member = archive.getmember("StoreContent/store.sqlite")
        except KeyError as exc:
            raise SampleError(f"{mad_path.name} has no StoreContent/store.sqlite") from exc
        extracted = archive.extractfile(member)
        if extracted is None:
            raise SampleError(f"{mad_path.name} store member is not a file")
        return extracted.read()


def _verify_distribution_documents(out_dir: Path, check) -> None:
    expected_docs = set(FAMILY_FILES.values())
    expected_sqlite = set(SQLITE_FILES.values())
    files = {path.name for path in out_dir.iterdir() if path.is_file()}
    check("distribution.documentsPresent", expected_docs <= files,
          f"missing {sorted(expected_docs - files)}")
    check("distribution.sourcesPresent", expected_sqlite <= files,
          f"missing {sorted(expected_sqlite - files)}")
    extra = {name for name in files if name.endswith((".mad", ".sqlite3"))} - expected_docs - expected_sqlite
    check("distribution.noExtraDataFiles", not extra and "reference.sqlite3" not in files,
          f"extra {sorted(extra)}")
    leftovers = sorted(name for name in files if name.startswith((".leaf-", ".single-")))
    check("distribution.noTemporaryLeaves", not leftovers, f"leftovers {leftovers}")
    forbidden_paths = [str(out_dir).encode("utf-8"), str(live.repo_root()).encode("utf-8"),
                       b"/Users/", b"/private/", b"/tmp/", b"password"]
    for name in sorted(expected_docs):
        doc = out_dir / name
        raw = _store_sqlite_bytes(doc)
        with tempfile.TemporaryDirectory(prefix="mad-payroll-store-") as temporary:
            store_path = Path(temporary) / "store.sqlite"
            store_path.write_bytes(raw)
            connection = sqlite3.connect(store_path)
            try:
                rows = connection.execute(
                    "SELECT dbname, host, server, url, domain, key FROM RptqDatabaseCredentals").fetchall()
            finally:
                connection.close()
        names = {row[0] for row in rows}
        bad_rows = [row for row in rows
                    if row[0] not in expected_sqlite
                    or any(value not in (None, "") for value in row[1:5])
                    or row[5] != f"(Sqlite 3)[{row[0]}]"]
        leaks = [marker.decode("utf-8", "replace").lower() for marker in forbidden_paths
                 if marker in raw or (marker == b"password" and marker in raw.lower())]
        check(f"distribution.bindings.{name}",
              len(rows) > 0 and names == expected_sqlite and not bad_rows,
              f"rows {rows}")
        check(f"distribution.noAbsolutePaths.{name}", not leaks, f"found {leaks}")


def verify_distribution(out_dir: Path | None = None, cli: str | None = None) -> dict:
    cli = cli or os.environ.get("MAD_PAYROLL_CLI", str(DEFAULT_CLI))
    out_dir = (out_dir or default_distribution_directory()).resolve()
    expected = oracle_mod.generate_expected(
        "small", recipe.synthetic_employees(),
        sections=["flagship", "control", "exceptions", "budget"])
    checks = []

    def check(name, ok, detail=""):
        checks.append({"name": name, "ok": bool(ok), "detail": detail})
        if not ok:
            raise SampleError(f"distribution verification failed: {name}: {detail}")

    _verify_distribution_documents(out_dir, check)
    _verify_base_documents(cli, out_dir, expected, f"payroll:{recipe.RECIPE_ID}:small", check)
    return {
        "ok": True,
        "mode": "distribution",
        "out": str(out_dir),
        "checks": len(checks),
        "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "results": checks,
    }


LEAF_SOURCE_KEYS = {
    "Payroll postings": "postings",
    "Employee directory": "employees",
    "Assignments": "assignments",
    "Cost centers": "centers",
    "Fiscal periods": "periods",
    "Regional budgets": "budgets",
}

HARNESS_TOOL = live.repo_root() / "TestDatabase" / "payroll" / "build" / "mad-payroll-lab-harness"


def _write_private_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, (json.dumps(data, indent="\t", sort_keys=True) + "\n").encode("utf-8"))
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)


def _live_harness_refresh(state_dir: Path, scale: str, cli: str, doc: Path, variant: str,
                          work: Path) -> tuple[dict, list[dict]]:
    """Runs one live document refresh in the native harness with per-leaf credentials.

    The harness uses the real drivers and the same MADOperationRefreshComposed the
    CLI and app use, records the server principal/database/session observed on the
    actual source connection per leaf, and writes the root rows for comparison.
    """
    if not HARNESS_TOOL.exists():
        raise SampleError(f"native harness missing: {HARNESS_TOOL}; run TestDatabase/payroll/build-tools.sh harness")
    targets = load_targets(state_dir)
    inspected = json.loads(_run_cli(cli, ["inspect", str(doc), "--json"]).stdout)
    leaf_queries = [q for q in inspected.get("document", {}).get("queries", []) if not q.get("isComposing")]
    if not leaf_queries:
        raise SampleError(f"live document {doc.name} has no leaf sources")
    credentials = {}
    expected = {}
    for query in leaf_queries:
        name = query.get("name") or ""
        source_key = LEAF_SOURCE_KEYS.get(name)
        if source_key is None:
            raise SampleError(f"live document {doc.name} has unexpected leaf source {name!r}")
        target_name = LIVE_VARIANTS[variant].get(source_key)
        if target_name is None:
            raise SampleError(f"variant {variant!r} has no target for {source_key!r}")
        target = targets[target_name]
        password = target["password"]
        if password:
            live.SECRETS.add(password)
        query_id = int(query["id"])
        credentials[str(query_id)] = {"username": target["username"], "password": password}
        expected[query_id] = {"name": name, "target": target}
    work.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(work, 0o700)
    rows_path = work / "rows.json"
    events_path = work / "events.jsonl"
    output_path = work / "output.json"
    scenario_path = work / "scenario.json"
    scenario = {
        "runId": f"live-sample-{variant}-{doc.stem}",
        "eventsPath": str(events_path),
        "outputPath": str(output_path),
        "watchdogSeconds": 180,
        "identity": True,
        "documents": {"doc": {
            "path": str(doc.resolve()),
            "cacheDirectory": str(work / "cache"),
            "transportMode": "prefer",
        }},
        "operations": [{
            "alias": "live",
            "documentAlias": "doc",
            "credentialsByQueryIdentifier": credentials,
            "rowsPath": str(rows_path),
        }],
    }
    _write_private_json(scenario_path, scenario)
    try:
        proc = subprocess.run([str(HARNESS_TOOL), str(scenario_path)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=240)
    except subprocess.TimeoutExpired as exc:
        raise SampleError(f"live harness timed out for {doc.name}: {live.sanitize(str(exc))}")
    if proc.returncode != 0:
        raise SampleError(f"live harness failed for {doc.name}: "
                          f"{live.sanitize((proc.stderr or proc.stdout or '')[:500])}")
    if not output_path.exists():
        raise SampleError(f"live harness wrote no output for {doc.name}")
    output = json.loads(output_path.read_text(encoding="utf-8"))
    op = output.get("operations", {}).get("live", {})
    if not op.get("success"):
        errors = live.sanitize(json.dumps(op.get("errors", [])))
        raise SampleError(f"live refresh failed for {doc.name}: {errors[:500]}")
    observed = {}
    for line in events_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        event = json.loads(line)
        if event.get("event") != "identity":
            continue
        node_id = int(event.get("nodeId", -1))
        if node_id not in expected:
            raise SampleError(f"identity event for unexpected node {node_id} in {doc.name}")
        connection_string = event.get("connectionString") or ""
        ports = re.findall(r"(\d+)\]", connection_string)
        port = int(ports[-1]) if ports else 0
        record = {
            "nodeId": node_id,
            "nodeName": event.get("nodeName", ""),
            "principal": event.get("principal"),
            "database": event.get("database"),
            "session": event.get("session"),
            "expectedPrincipal": event.get("expectedPrincipal"),
            "identityError": event.get("identityError"),
            "connectionString": connection_string,
            "port": port,
        }
        observed.setdefault(node_id, []).append(record)
    identities = []
    for query_id, entry in sorted(expected.items()):
        records = observed.get(query_id, [])
        if len(records) != 1:
            raise SampleError(f"{doc.name}: expected one identity observation for leaf {query_id} "
                              f"({entry['name']}), saw {len(records)}: {records}")
        record = records[0]
        target = entry["target"]
        principal = record.get("principal") or ""
        username = target["username"]
        if record.get("identityError") or not principal:
            raise SampleError(f"{doc.name}: identity query failed for {entry['name']}: {record}")
        if not (principal == username or principal.startswith(username + "@")):
            raise SampleError(f"{doc.name}: leaf {entry['name']} ran as principal {principal!r}, expected {username!r}")
        if record.get("database") != target["database"]:
            raise SampleError(f"{doc.name}: leaf {entry['name']} ran in database {record.get('database')!r}, "
                              f"expected {target['database']!r}")
        if not record.get("session"):
            raise SampleError(f"{doc.name}: leaf {entry['name']} recorded no server session")
        if record.get("port") != int(target["port"]):
            raise SampleError(f"{doc.name}: leaf {entry['name']} connected to port {record.get('port')}, "
                              f"expected {target['port']}")
        record["driver"] = target["driver"]
        identities.append(record)
    if not rows_path.exists():
        raise SampleError(f"live harness wrote no rows for {doc.name}")
    return json.loads(rows_path.read_text(encoding="utf-8")), identities


def _verify_live_doc(cli: str, doc: Path, expected_entry: dict, domain: str,
                     columns: list[str], sort_kind: str, variant: str, state_dir: Path,
                     scale: str, check, label: str) -> tuple[dict, list[dict]]:
    work = state_dir / "tmp" / f"live-verify-{variant}-{doc.stem}-{os.getpid()}"
    try:
        payload, identities = _live_harness_refresh(state_dir, scale, cli, doc, variant, work)
        check(f"{label}.refresh", True, "native harness refresh published")
        _check_payload(payload, expected_entry, domain, columns, sort_kind, check, label)
        check(f"{label}.identity", len(identities) > 0,
              "; ".join(f"{i['nodeId']}:{i['nodeName']}={i['principal']}/{i['database']}/{i['session']}" for i in identities))
        check(f"{label}.distinctSessions",
              len({i["session"] for i in identities}) == len(identities),
              f"sessions {[i['session'] for i in identities]}")
        return payload, identities
    finally:
        if work.exists():
            shutil.rmtree(work)


def verify_live(state_dir: Path, scale: str, cli: str | None = None) -> dict:
    cli = cli or os.environ.get("MAD_PAYROLL_CLI", str(DEFAULT_CLI))
    credentials = live.load_credentials(state_dir)
    if credentials.get("scale") not in (None, scale):
        raise SampleError(f"live lab state is seeded for {credentials.get('scale')}, not {scale}")
    expected = json.loads((state_dir / f"expected-{scale}.json").read_text(encoding="utf-8"))
    out_root = state_dir / "samples" / "live"
    variant_root = state_dir / "samples" / "live-variants"
    checks = []
    identity_evidence = {}

    def check(name, ok, detail=""):
        checks.append({"name": name, "ok": bool(ok), "detail": detail})
        if not ok:
            raise SampleError(f"live sample verification failed: {name}: {detail}")

    def variant_file(family, variant):
        base = FAMILY_FILES[family]
        return base[:-4] + f" ({variant}).mad"

    verify_variants = scale == "small"
    domain_base = f"payroll:{recipe.RECIPE_ID}:{scale}"
    expected_entries = {
        "flagship": ("flagship-base.PayrollAllocation",
                     expected["flagship"]["nodes"]["PayrollAllocation"]),
        "control": ("control-statement.report", expected["controlStatement"]["report"]),
        "exceptions": ("exceptions-base.PayrollAllocation",
                       expected["exceptions"]["variants"]["base"]["full"]),
        "budget": ("budget-review.detail", expected["budgetReview"]["detail"]),
    }
    column_map = {
        "flagship": (oracle_mod.ALLOCATION_COLS, "allocation"),
        "control": (oracle_mod.CONTROL_REPORT_COLS, "control_report"),
        "exceptions": (oracle_mod.ALLOCATION_COLS, "allocation"),
        "budget": (oracle_mod.BUDGET_DETAIL_COLS, "budget_detail"),
    }
    for family in FAMILIES:
        doc = out_root / FAMILY_FILES[family]
        check(f"live.{family}.exists", doc.exists(), str(doc))
        suffix, entry = expected_entries[family]
        columns, sort_kind = column_map[family]
        _payload, identities = _verify_live_doc(
            cli, doc, entry, domain_base + ":" + suffix, columns, sort_kind,
            "base", state_dir, scale, check, f"live.{family}")
        identity_evidence[family] = [
            {"nodeId": i["nodeId"], "nodeName": i["nodeName"], "driver": i["driver"],
             "principal": i["principal"], "database": i["database"], "session": i["session"]}
            for i in identities
        ]
        principals = {i["principal"].split("@")[0] for i in identities}
        check(f"live.{family}.distinctPrincipals", len(principals) == len(identities),
              f"principals {sorted(principals)} leaves {len(identities)}")
    for variant in (("missing_assignment", "duplicate_assignment", "collision_b", "swapped_bindings")
                    if verify_variants else ()):
        doc = variant_root / variant / variant_file("flagship", variant)
        entry = expected["variants"][variant]["nodes"]["PayrollAllocation"]
        _verify_live_doc(cli, doc, entry, domain_base + f":flagship-{variant}.PayrollAllocation",
                         oracle_mod.ALLOCATION_COLS, "allocation", variant,
                         state_dir, scale, check, f"live.variant.{variant}")
    for variant in (("missing_assignment", "duplicate_assignment", "invalid_center",
                    "negative_adjustment", "empty_centers", "empty_employees")
                    if verify_variants else ()):
        doc = variant_root / variant / variant_file("exceptions", variant)
        entry = expected["exceptions"]["variants"][variant]["full"]
        _verify_live_doc(cli, doc, entry,
                         domain_base + f":exceptions-{variant}.PayrollAllocation",
                         oracle_mod.ALLOCATION_COLS, "allocation", variant,
                         state_dir, scale, check, f"live.variant.{variant}")

    report = {"ok": True, "scale": scale, "mode": "live", "checks": len(checks),
              "skipped": ([] if verify_variants else
                          ["variant documents are generated only at the small scale"]),
              "identities": identity_evidence,
              "verifiedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
              "results": checks}
    (state_dir / f"samples-live-verify-{scale}.json").write_text(
        json.dumps(report, indent="\t") + "\n", encoding="utf-8")
    return report

def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Payroll sample builder")
    parser.add_argument("command", choices=[
        "build", "verify-sqlite", "verify-live",
        "build-distribution", "verify-distribution",
    ])
    parser.add_argument("--state", default=str(live.default_state()))
    parser.add_argument("--scale", choices=sorted(recipe.SCALES), default="small")
    parser.add_argument("--mode", choices=["sqlite", "live", "all"], default="all")
    parser.add_argument("--docker", default="docker")
    parser.add_argument("--cli", default=None)
    parser.add_argument("--out", default=None)
    args = parser.parse_args(argv)
    state_dir = Path(args.state).resolve()
    try:
        if args.command == "build":
            outputs = Path(args.out).resolve() if args.out else None
            result = build(state_dir, args.scale, args.mode, outputs=outputs)
        elif args.command == "verify-sqlite":
            result = verify_sqlite(state_dir, args.scale, cli=args.cli)
        elif args.command == "verify-live":
            result = verify_live(state_dir, args.scale, cli=args.cli)
        elif args.command == "build-distribution":
            result = build_distribution(Path(args.out).resolve() if args.out
                                        else default_distribution_directory())
        else:
            result = verify_distribution(Path(args.out).resolve() if args.out else None,
                                         cli=args.cli)
        print(json.dumps(result, indent="\t"))
        return 0
    except SampleError as error:
        print(f"error: {live.sanitize(str(error))}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
