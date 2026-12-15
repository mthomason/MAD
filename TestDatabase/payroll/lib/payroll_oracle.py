# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Independent expected-result oracle for the payroll lab.

Every expected value is computed here from the recipe's seed rules in exact
integer cents.  It never reads a MAD result, a cache, a report or a SQLite
fixture produced by the application; the verification layer compares observed
MAD outputs and unified SQLite reference queries against this oracle.
"""

from __future__ import annotations

import json
import os
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import payroll_recipe as recipe  # noqa: E402

POSTING_COLS = ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount"]
EMPLOYEE_COLS = ["EmployeeId", "FirstName", "LastName", "FullName", "Gender", "HireDate"]
ASSIGNMENT_COLS = ["EmployeeId", "CostCenterId"]
CENTER_COLS = ["CostCenterId", "CenterName", "RegionId", "RegionName"]
STAFF_COLS = ["EmployeeId", "FirstName", "LastName", "FullName", "Gender", "HireDate", "CostCenterId"]
RSD_COLS = ["EmployeeId", "FullName", "HireDate", "CostCenterId", "CenterName", "RegionId", "RegionName"]
ALLOCATION_COLS = ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount",
                   "FullName", "HireDate", "CostCenterId", "CenterName", "RegionId", "RegionName"]
CONTROL_JOINED_COLS = ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount",
                       "PeriodPostingCount", "PeriodGrossCents", "PeriodGrossAmount"]
CONTROL_REPORT_COLS = ["PostingId", "EmployeeId", "PayPeriod", "GrossCents", "GrossAmount",
                       "FullName", "CenterName", "RegionId", "RegionName"]
EXCEPTION_COLS = ["PostingId", "EmployeeId", "FullName", "PayPeriod", "GrossCents", "GrossAmount",
                  "CostCenterId", "CenterName", "RegionId", "RegionName", "ExceptionKind"]
DUPLICATE_ASSIGNMENT_COLS = ["EmployeeId", "AssignmentRows"]
BUDGET_DETAIL_COLS = ["PostingId", "EmployeeId", "PayPeriod", "PeriodName", "GrossCents", "GrossAmount",
                      "FullName", "CostCenterId", "CenterName", "RegionId", "RegionName",
                      "BudgetCents", "BudgetAmount"]
BUDGET_AGG_COLS = ["RegionId", "PeriodCode", "PeriodName", "PostingCount", "ActualCents",
                   "BudgetCents", "VarianceCents", "BudgetState"]
FILTER_COLS = ["PostingId", "EmployeeId", "GrossCents", "CostCenterId", "CenterName", "RegionId"]

ROW_STORE_LIMIT = 50


def _domain(scale: str, label: str) -> str:
    return f"payroll:{recipe.RECIPE_ID}:{scale}:{label}"


def _entry(columns: list[str], rows_iter, domain: str, store_limit: int = ROW_STORE_LIMIT,
           include_rows: bool = True, extra: dict | None = None) -> dict:
    """Digests a row iterable in the order it yields."""
    import hashlib
    digest = hashlib.sha256()
    digest.update(domain.encode("utf-8"))
    digest.update(b"\n")
    digest.update(recipe.canonical_json(columns).encode("utf-8"))
    digest.update(b"\n")
    count = 0
    preview: list[list] = []
    stored: list[list] = []
    keep = include_rows
    for row in rows_iter:
        values = list(row)
        digest.update(recipe.canonical_json(values).encode("utf-8"))
        digest.update(b"\n")
        count += 1
        if len(preview) < 10:
            preview.append(values)
        if keep:
            if count <= store_limit:
                stored.append(values)
            else:
                keep = False
                stored = []
        # release the value list promptly for large streams
    entry = {
        "columns": columns,
        "rows": count,
        "digest": digest.hexdigest(),
        "preview": preview,
        "rowsStored": keep and include_rows,
    }
    if entry["rowsStored"]:
        entry["data"] = stored
    if extra:
        entry["summary"] = extra
    return entry


def _optional_sort_value(value):
    return (1, 0) if value is None else (0, value)


def _allocation_key(row):
    # row is (PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount,
    #         FullName, HireDate, CostCenterId, CenterName, RegionId, RegionName)
    return (_optional_sort_value(row[9]), _optional_sort_value(row[7]),
            row[0], row[1])


def _prepare_variant(scale: str, employees: list[recipe.Employee],
                     posting_variant: str, assignment_variant: str,
                     center_variant: str, employee_variant: str):
    params = recipe.scale_parameters(scale)
    directory = [] if employee_variant == "empty_employees" else list(employees)
    employee_by_id = {e.employee_id: e for e in directory}
    assignments: dict[int, list[int]] = defaultdict(list)
    for employee_id, center_id in recipe.assignment_rows(scale, employees, assignment_variant):
        assignments[employee_id].append(center_id)
    for center_list in assignments.values():
        center_list.sort()
    centers = {center_id: (name, region_id, region_name)
               for center_id, name, region_id, region_name in recipe.center_rows(center_variant)}
    posting_variant_resolved = posting_variant
    return {
        "params": params,
        "employees": employees,
        "directory": directory,
        "employee_by_id": employee_by_id,
        "assignments": assignments,
        "centers": centers,
        "posting_variant": posting_variant_resolved,
    }


def _staff_rows(prepared):
    for employee in sorted(prepared["directory"], key=lambda e: e.employee_id):
        center_ids = prepared["assignments"].get(employee.employee_id) or [None]
        for center_id in sorted(center_ids, key=_optional_sort_value):
            yield (employee.employee_id, employee.first_name, employee.last_name,
                   employee.full_name, employee.gender, employee.hire_date, center_id)


def _rsd_rows(prepared):
    centers = prepared["centers"]
    for employee in sorted(prepared["directory"], key=lambda e: e.employee_id):
        center_ids = prepared["assignments"].get(employee.employee_id) or [None]
        for center_id in sorted(center_ids, key=_optional_sort_value):
            center = centers.get(center_id) if center_id is not None else None
            if center is None:
                yield (employee.employee_id, employee.full_name, employee.hire_date,
                       center_id, None, None, None)
            else:
                name, region_id, region_name = center
                yield (employee.employee_id, employee.full_name, employee.hire_date,
                       center_id, name, region_id, region_name)


def _exceptions_report_rows(prepared):
    """Rows the exceptions report root produces for a prepared variant.

    The root is employee payroll LEFT OUTER JOIN assignment centers on
    employee id.  An empty employee directory therefore nulls only the employee
    columns; assignment centers still resolve through the assignment side.
    """
    scale = recipe.scale_parameters(prepared["params"]["scale"])["scale"]
    employees_by_id = prepared["employee_by_id"]
    assignments = prepared["assignments"]
    centers = prepared["centers"]
    rows = []
    for posting_id, employee_id, period_code, cents, amount in recipe.posting_rows(
            scale, prepared["employees"], prepared["posting_variant"]):
        employee = employees_by_id.get(employee_id)
        full_name = employee.full_name if employee is not None else None
        hire_date = employee.hire_date if employee is not None else None
        center_ids = assignments.get(employee_id) or [None]
        for center_id in sorted(center_ids, key=_optional_sort_value):
            if center_id is None:
                rows.append((posting_id, employee_id, period_code, cents, amount,
                             full_name, hire_date, None, None, None, None))
                continue
            center = centers.get(center_id)
            if center is None:
                rows.append((posting_id, employee_id, period_code, cents, amount,
                             full_name, hire_date, center_id, None, None, None))
            else:
                name, region_id, region_name = center
                rows.append((posting_id, employee_id, period_code, cents, amount,
                             full_name, hire_date, center_id, name, region_id, region_name))
    rows.sort(key=_allocation_key)
    return rows


def _allocation_rows(prepared):
    """Builds the PayrollAllocation rows in canonical order, with join metadata."""
    rsd_by_employee: dict[int, list[tuple]] = defaultdict(list)
    for row in _rsd_rows(prepared):
        rsd_by_employee[row[0]].append(row)
    rows = []
    unmatched_rows = 0
    for posting_id, employee_id, period_code, cents, amount in recipe.posting_rows(
            recipe.scale_parameters(prepared["params"]["scale"])["scale"],
            prepared["employees"], prepared["posting_variant"]):
        matches = rsd_by_employee.get(employee_id)
        if not matches:
            unmatched_rows += 1
            rows.append((posting_id, employee_id, period_code, cents, amount,
                         None, None, None, None, None, None))
            continue
        for rsd in matches:
            # rsd = (EmployeeId, FullName, HireDate, CostCenterId, CenterName, RegionId, RegionName)
            rows.append((posting_id, employee_id, period_code, cents, amount,
                         rsd[1], rsd[2], rsd[3], rsd[4], rsd[5], rsd[6]))
    rows.sort(key=_allocation_key)
    return rows, unmatched_rows


def _region_center_period_totals(rows):
    region_groups: dict = {}
    center_groups: dict = {}
    period_groups: dict = {}
    posting_counts = Counter()
    for row in rows:
        posting_id, _employee_id, period_code, cents = row[0], row[1], row[2], row[3]
        region_id, center_id = row[9], row[7]
        posting_counts[posting_id] += 1
        rkey = region_id
        rg = region_groups.setdefault(rkey, {"regionId": region_id, "postings": 0, "grossCents": 0,
                                             "postingIds": set()})
        rg["postings"] += 1
        rg["grossCents"] += cents
        rg["postingIds"].add(posting_id)
        ckey = (region_id, center_id)
        cg = center_groups.setdefault(ckey, {"regionId": region_id, "costCenterId": center_id,
                                             "postings": 0, "grossCents": 0})
        cg["postings"] += 1
        cg["grossCents"] += cents
        pg = period_groups.setdefault(period_code, {"periodCode": period_code, "postings": 0,
                                                    "grossCents": 0, "postingIds": set()})
        pg["postings"] += 1
        pg["grossCents"] += cents
        pg["postingIds"].add(posting_id)
    region_totals = []
    for key in sorted(region_groups, key=_optional_sort_value):
        group = region_groups[key]
        region_name = None
        if key is not None:
            region_name = recipe.region_name(key)
        region_totals.append({
            "regionId": group["regionId"],
            "regionName": region_name,
            "postings": group["postings"],
            "distinctPostingIds": len(group["postingIds"]),
            "grossCents": group["grossCents"],
            "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
        })
    center_totals = []
    for key in sorted(center_groups, key=lambda k: (_optional_sort_value(k[0]), _optional_sort_value(k[1]))):
        group = center_groups[key]
        center_totals.append({
            "regionId": group["regionId"],
            "costCenterId": group["costCenterId"],
            "postings": group["postings"],
            "grossCents": group["grossCents"],
            "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
        })
    period_totals = []
    for period_code in sorted(period_groups):
        group = period_groups[period_code]
        period_totals.append({
            "periodCode": period_code,
            "postings": group["postings"],
            "distinctPostingIds": len(group["postingIds"]),
            "grossCents": group["grossCents"],
            "grossAmount": recipe.cents_to_amount_text(group["grossCents"]),
        })
    duplicate_postings = [{"PostingId": pid, "rows": count}
                          for pid, count in sorted(posting_counts.items()) if count > 1]
    return {
        "regionTotals": region_totals,
        "centerTotals": center_totals,
        "periodTotals": period_totals,
        "grandTotalCents": sum(group["grossCents"] for group in region_groups.values()),
        "distinctPostingIds": len(posting_counts),
        "duplicatePostings": duplicate_postings,
        "extraRows": sum(count - 1 for count in posting_counts.values() if count > 1),
    }


def flagship_variant(scale: str, employees: list[recipe.Employee],
                     posting_variant: str = "base", assignment_variant: str = "base",
                     center_variant: str = "base", employee_variant: str = "base",
                     label: str = "flagship-base", return_rows: bool = False):
    prepared = _prepare_variant(scale, employees, posting_variant, assignment_variant,
                                center_variant, employee_variant)
    params = prepared["params"]

    postings_entry = _entry(
        POSTING_COLS,
        recipe.posting_rows(scale, employees, posting_variant),
        _domain(scale, label + ".PayrollPostings"),
    )
    employees_entry = _entry(
        EMPLOYEE_COLS,
        ((e.employee_id, e.first_name, e.last_name, e.full_name, e.gender, e.hire_date)
         for e in sorted(prepared["directory"], key=lambda e: e.employee_id)),
        _domain(scale, label + ".EmployeeDirectory"),
    )
    assignment_entry = _entry(
        ASSIGNMENT_COLS,
        ((employee_id, center_id) for employee_id in sorted(prepared["assignments"])
         for center_id in prepared["assignments"][employee_id]),
        _domain(scale, label + ".EmployeeAssignment"),
    )
    center_entry = _entry(
        CENTER_COLS,
        ((center_id, prepared["centers"][center_id][0], prepared["centers"][center_id][1],
          prepared["centers"][center_id][2]) for center_id in sorted(prepared["centers"])),
        _domain(scale, label + ".CostCenter"),
    )
    staff_entry = _entry(
        STAFF_COLS,
        _staff_rows(prepared),
        _domain(scale, label + ".StaffAssignments"),
    )
    rsd_entry = _entry(
        RSD_COLS,
        _rsd_rows(prepared),
        _domain(scale, label + ".RegionalStaffDirectory"),
    )
    rows, unmatched_rows = _allocation_rows(prepared)
    totals = _region_center_period_totals(rows)
    allocation_summary = {
        "grandTotalCents": totals["grandTotalCents"],
        "grandTotalAmount": recipe.cents_to_amount_text(totals["grandTotalCents"]),
        "distinctPostingIds": totals["distinctPostingIds"],
        "unmatchedEmployeeRows": unmatched_rows,
        "unassignedRegionRows": sum(1 for row in rows if row[9] is None),
        "extraRows": totals["extraRows"],
        "duplicatePostings": totals["duplicatePostings"][:50],
        "duplicatePostingCount": len(totals["duplicatePostings"]),
        "regionTotals": totals["regionTotals"],
        "centerTotals": totals["centerTotals"],
        "periodTotals": totals["periodTotals"],
    }
    allocation_entry = _entry(
        ALLOCATION_COLS,
        rows,
        _domain(scale, label + ".PayrollAllocation"),
        extra=allocation_summary,
    )
    result = {
        "label": label,
        "inputs": {
            "postingVariant": posting_variant,
            "assignmentVariant": assignment_variant,
            "centerVariant": center_variant,
            "employeeVariant": employee_variant,
        },
        "nodes": {
            "PayrollPostings": postings_entry,
            "EmployeeDirectory": employees_entry,
            "EmployeeAssignment": assignment_entry,
            "CostCenter": center_entry,
            "StaffAssignments": staff_entry,
            "RegionalStaffDirectory": rsd_entry,
            "PayrollAllocation": allocation_entry,
        },
        "summary": allocation_summary,
        "expectedPeriods": [code for code, _ in recipe.period_rows(scale)],
        "params": params,
    }
    if return_rows:
        return result, rows
    return result


def _period_totals(scale: str, employees: list[recipe.Employee]):
    totals: dict[str, list[int]] = {}
    for posting_id, _employee_id, period_code, cents, _amount in recipe.posting_rows(
            scale, employees, "base"):
        entry = totals.setdefault(period_code, [0, 0])
        entry[0] += 1
        entry[1] += cents
    return totals


def control_statement(scale: str, employees: list[recipe.Employee]) -> dict:
    totals = _period_totals(scale, employees)
    period_list = []
    for period_code in sorted(totals):
        count, cents = totals[period_code]
        period_list.append({
            "PeriodCode": period_code,
            "PeriodName": recipe.period_name(period_code),
            "PostingCount": count,
            "PeriodGrossCents": cents,
            "PeriodGrossAmount": recipe.cents_to_amount_text(cents),
        })

    def joined_rows():
        for posting_id, employee_id, period_code, cents, amount in recipe.posting_rows(
                scale, employees, "base"):
            count, period_cents = totals[period_code]
            yield (posting_id, employee_id, period_code, cents, amount,
                   count, period_cents, recipe.cents_to_amount_text(period_cents))

    entry = _entry(CONTROL_JOINED_COLS, joined_rows(),
                   _domain(scale, "control-statement.joined"))
    prepared = _prepare_variant(scale, employees, "base", "base", "base", "base")
    allocation_rows, _ = _allocation_rows(prepared)
    report_rows = [(row[0], row[1], row[2], row[3], row[4], row[5],
                    row[8], row[9], row[10]) for row in allocation_rows]
    report_entry = _entry(CONTROL_REPORT_COLS, report_rows,
                          _domain(scale, "control-statement.report"))
    del allocation_rows
    wrong_repeated = sum(
        (totals[code][1] * totals[code][0]) for code in totals)
    grand_total = sum(value[1] for value in totals.values())
    return {
        "periodTotals": period_list,
        "joined": entry,
        "report": report_entry,
        "grandTotalCents": grand_total,
        "wrongSumOfRepeatedPeriodTotalsCents": wrong_repeated,
    }


def exceptions_family(scale: str, employees: list[recipe.Employee]) -> dict:
    variants = {
        "base": dict(posting_variant="base", assignment_variant="base",
                     center_variant="base", employee_variant="base"),
        "missing_assignment": dict(posting_variant="base", assignment_variant="missing",
                                   center_variant="base", employee_variant="base"),
        "duplicate_assignment": dict(posting_variant="base", assignment_variant="duplicate",
                                     center_variant="base", employee_variant="base"),
        "invalid_center": dict(posting_variant="base", assignment_variant="invalid_center",
                               center_variant="base", employee_variant="base"),
        "negative_adjustment": dict(posting_variant="negative", assignment_variant="base",
                                    center_variant="base", employee_variant="base"),
        "empty_centers": dict(posting_variant="base", assignment_variant="base",
                              center_variant="empty_centers", employee_variant="base"),
        "empty_employees": dict(posting_variant="base", assignment_variant="base",
                                center_variant="base", employee_variant="empty_employees"),
    }
    results = {}
    for name, kwargs in variants.items():
        flagship, rows = flagship_variant(scale, employees, label=f"exceptions-{name}",
                                          return_rows=True, **kwargs)
        exception_rows = []
        for row in rows:
            posting_id, employee_id, period_code, cents, amount = row[0], row[1], row[2], row[3], row[4]
            full_name, center_id, center_name, region_id, region_name = row[5], row[7], row[8], row[9], row[10]
            kind = None
            if full_name is None:
                kind = "MISSING_EMPLOYEE"
            elif center_id is None:
                kind = "MISSING_ASSIGNMENT"
            elif center_name is None:
                kind = "INVALID_CENTER"
            elif cents < 0:
                kind = "NEGATIVE_ADJUSTMENT"
            if kind is not None:
                exception_rows.append((posting_id, employee_id, full_name, period_code,
                                       cents, amount, center_id, center_name, region_id,
                                       region_name, kind))
        exception_rows.sort(key=lambda r: (r[0], _optional_sort_value(r[6])))
        exception_entry = _entry(EXCEPTION_COLS, exception_rows,
                                 _domain(scale, f"exceptions-{name}.exceptions"))
        exception_entry["summary"] = {
            "count": len(exception_rows),
            "grossCents": sum(row[4] for row in exception_rows),
            "grossAmount": recipe.cents_to_amount_text(sum(row[4] for row in exception_rows)),
            "kinds": dict(sorted(Counter(row[10] for row in exception_rows).items())),
        }
        duplicate_entry = None
        if name in ("base", "duplicate_assignment"):
            duplicate_rows = []
            for employee_id, center_ids in sorted(
                    _assignment_lists(scale, employees, kwargs["assignment_variant"]).items()):
                if len(center_ids) > 1:
                    duplicate_rows.append((employee_id, len(center_ids)))
            duplicate_entry = _entry(DUPLICATE_ASSIGNMENT_COLS, duplicate_rows,
                                     _domain(scale, f"exceptions-{name}.duplicate-assignments"))
        summary = flagship["summary"]
        full_entry = flagship["nodes"]["PayrollAllocation"]
        full_rows = flagship["nodes"]["PayrollAllocation"]["rows"]
        if name == "empty_employees":
            prepared = _prepare_variant(scale, employees, kwargs["posting_variant"],
                                        kwargs["assignment_variant"], kwargs["center_variant"],
                                        kwargs["employee_variant"])
            report_rows = _exceptions_report_rows(prepared)
            totals = _region_center_period_totals(report_rows)
            report_summary = {
                "grandTotalCents": totals["grandTotalCents"],
                "grandTotalAmount": recipe.cents_to_amount_text(totals["grandTotalCents"]),
                "distinctPostingIds": totals["distinctPostingIds"],
                "unmatchedEmployeeRows": sum(1 for row in report_rows if row[5] is None),
                "unassignedRegionRows": sum(1 for row in report_rows if row[9] is None),
                "extraRows": totals["extraRows"],
                "duplicatePostings": totals["duplicatePostings"][:50],
                "duplicatePostingCount": len(totals["duplicatePostings"]),
                "regionTotals": totals["regionTotals"],
                "centerTotals": totals["centerTotals"],
                "periodTotals": totals["periodTotals"],
            }
            full_entry = _entry(ALLOCATION_COLS, report_rows,
                                _domain(scale, f"exceptions-{name}.PayrollAllocation"),
                                extra=report_summary)
            full_rows = len(report_rows)
            summary = report_summary
        results[name] = {
            "inputs": flagship["inputs"],
            "full": full_entry,
            "summary": {
                "rows": full_rows,
                "grandTotalCents": summary["grandTotalCents"],
                "grandTotalAmount": summary["grandTotalAmount"],
                "distinctPostingIds": summary["distinctPostingIds"],
                "unmatchedEmployeeRows": summary["unmatchedEmployeeRows"],
                "unassignedRegionRows": summary["unassignedRegionRows"],
                "extraRows": summary["extraRows"],
                "duplicatePostings": summary["duplicatePostings"],
                "duplicatePostingCount": summary["duplicatePostingCount"],
                "regionTotals": summary["regionTotals"],
            },
            "exceptions": exception_entry,
            "duplicateAssignments": duplicate_entry,
        }
        del rows
        del flagship

    # ON vs WHERE predicate placement on the base fixture.  Both queries join
    # postings -> assignments -> centers by LEFT OUTER JOIN.  The filter
    # (centers.RegionId = 1) sits in the second join's ON clause in one query
    # and in WHERE in the other.
    centers = {center_id: (name, region_id, region_name)
               for center_id, name, region_id, region_name in recipe.center_rows("base")}
    assignments = recipe.base_assignment_map(employees)

    def on_rows():
        for posting_id, employee_id, _period, cents, _amount in recipe.posting_rows(
                scale, employees, "base"):
            center_id = assignments[employee_id]
            name, region_id, _region_name = centers[center_id]
            if region_id == 1:
                yield (posting_id, employee_id, cents, center_id, name, region_id)
            else:
                yield (posting_id, employee_id, cents, None, None, None)

    def where_rows():
        for posting_id, employee_id, _period, cents, _amount in recipe.posting_rows(
                scale, employees, "base"):
            center_id = assignments[employee_id]
            name, region_id, _region_name = centers[center_id]
            if region_id == 1:
                yield (posting_id, employee_id, cents, center_id, name, region_id)

    on_entry = _entry(FILTER_COLS, on_rows(), _domain(scale, "exceptions.on-filter"))
    where_entry = _entry(FILTER_COLS, where_rows(), _domain(scale, "exceptions.where-filter"))

    def filter_summary(entry_rows):
        return {"rows": len(entry_rows), "grossCents": sum(r[2] for r in entry_rows),
                "grossAmount": recipe.cents_to_amount_text(sum(r[2] for r in entry_rows)),
                "rowsWithRegion": sum(1 for r in entry_rows if r[5] is not None)}

    # Recompute the summaries without relying on stored rows (large scales omit them).
    on_summary = {"rows": 0, "grossCents": 0, "rowsWithRegion": 0}
    for posting_id, employee_id, _p, cents, _a in recipe.posting_rows(scale, employees, "base"):
        center_id = assignments[employee_id]
        region_id = centers[center_id][1]
        on_summary["rows"] += 1
        on_summary["grossCents"] += cents
        if region_id == 1:
            on_summary["rowsWithRegion"] += 1
    where_summary = {"rows": 0, "grossCents": 0, "rowsWithRegion": 0}
    for posting_id, employee_id, _p, cents, _a in recipe.posting_rows(scale, employees, "base"):
        center_id = assignments[employee_id]
        region_id = centers[center_id][1]
        if region_id == 1:
            where_summary["rows"] += 1
            where_summary["grossCents"] += cents
            where_summary["rowsWithRegion"] += 1
    for summary in (on_summary, where_summary):
        summary["grossAmount"] = recipe.cents_to_amount_text(summary["grossCents"])
    on_entry["summary"] = on_summary
    where_entry["summary"] = where_summary
    return {
        "variants": results,
        "onFilter": on_entry,
        "whereFilter": where_entry,
    }


def _assignment_lists(scale: str, employees: list[recipe.Employee], variant: str):
    lists: dict[int, list[int]] = defaultdict(list)
    for employee_id, center_id in recipe.assignment_rows(scale, employees, variant):
        lists[employee_id].append(center_id)
    return lists


def budget_review(scale: str, employees: list[recipe.Employee]) -> dict:
    periods = [{"PeriodCode": code, "PeriodName": name} for code, name in recipe.period_rows(scale)]
    period_names = {item["PeriodCode"]: item["PeriodName"] for item in periods}
    budgets = []
    budget_map: dict[tuple[int, str], tuple[int, str]] = {}
    for budget_id, region_id, period_code, cents, amount in recipe.budget_rows(scale, employees):
        budgets.append({"BudgetId": budget_id, "RegionId": region_id, "PeriodCode": period_code,
                        "BudgetCents": cents, "BudgetAmount": amount})
        budget_map[(region_id, period_code)] = (cents, amount)

    actuals = recipe.actual_by_region_period(scale, employees)
    aggregated_rows = []
    cells = []
    for region_id, period_code in sorted(actuals, key=lambda key: (_optional_sort_value(key[0]), key[1])):
        posting_count, actual_cents = actuals[(region_id, period_code)]
        budget = budget_map.get((region_id, period_code))
        budget_cents = None if budget is None else budget[0]
        budget_amount = None if budget is None else budget[1]
        variance = None if budget_cents is None else actual_cents - budget_cents
        if region_id is None:
            state = "Unassigned"
        elif budget_cents is None:
            state = "Missing target"
        elif budget_cents == 0:
            state = "Zero target"
        elif actual_cents > budget_cents:
            state = "Over budget"
        elif actual_cents < budget_cents:
            state = "Under budget"
        else:
            state = "On target"
        aggregated_rows.append((region_id, period_code, period_names[period_code], posting_count,
                                actual_cents, budget_cents, variance, state))
        cells.append({
            "RegionId": region_id,
            "PeriodCode": period_code,
            "PeriodName": period_names[period_code],
            "PostingCount": posting_count,
            "ActualCents": actual_cents,
            "ActualAmount": recipe.cents_to_amount_text(actual_cents),
            "BudgetCents": budget_cents,
            "BudgetAmount": budget_amount,
            "RepeatedBudgetSumCents": None if budget_cents is None else budget_cents * posting_count,
            "RepeatedBudgetCount": posting_count,
            "OneBudgetIntoSubtotalCents": budget_cents,
            "VarianceCents": variance,
            "BudgetState": state,
        })
    aggregated_entry = _entry(BUDGET_AGG_COLS, aggregated_rows,
                              _domain(scale, "budget-review.aggregated"),
                              store_limit=len(aggregated_rows) or 1)

    centers = {center_id: (name, region_id, region_name)
               for center_id, name, region_id, region_name in recipe.center_rows("base")}
    assignments = recipe.base_assignment_map(employees)
    detail_rows = []
    for posting_id, employee_id, period_code, cents, amount in recipe.posting_rows(
            scale, employees, "base"):
        center_id = assignments[employee_id]
        center_name, region_id, region_name = centers[center_id]
        employee = employees[(posting_id - 1) % len(employees)]
        budget = budget_map.get((region_id, period_code))
        budget_cents = None if budget is None else budget[0]
        budget_amount = None if budget is None else budget[1]
        detail_rows.append((posting_id, employee_id, period_code, period_names[period_code],
                            cents, amount, employee.full_name, center_id, center_name,
                            region_id, region_name, budget_cents, budget_amount))
    detail_rows.sort(key=lambda row: (_optional_sort_value(row[9]), row[2],
                                      _optional_sort_value(row[7]), row[0]))
    detail_entry = _entry(BUDGET_DETAIL_COLS, detail_rows,
                          _domain(scale, "budget-review.detail"))
    detail_entry["summary"] = {
        "grandTotalCents": sum(row[4] for row in detail_rows),
        "grandTotalAmount": recipe.cents_to_amount_text(sum(row[4] for row in detail_rows)),
        "cells": cells,
        "missingTargets": [{"RegionId": cell["RegionId"], "PeriodCode": cell["PeriodCode"]}
                           for cell in cells if cell["BudgetState"] == "Missing target"],
        "zeroTargets": [{"RegionId": cell["RegionId"], "PeriodCode": cell["PeriodCode"]}
                        for cell in cells if cell["BudgetState"] == "Zero target"],
    }
    return {
        "periods": periods,
        "budgets": budgets,
        "aggregated": aggregated_entry,
        "detail": detail_entry,
        "cells": cells,
        "missingTargets": detail_entry["summary"]["missingTargets"],
        "zeroTargets": detail_entry["summary"]["zeroTargets"],
    }


def generate_expected(scale: str, employees: list[recipe.Employee],
                      sections: list[str] | None = None) -> dict:
    sections = sections or ["flagship", "variants", "control", "exceptions", "budget"]
    expected: dict = {
        "recipe": recipe.RECIPE_ID,
        "recipeVersion": recipe.RECIPE_VERSION,
        "scale": scale,
        "manifest": recipe.recipe_manifest(scale, employees),
    }
    if "flagship" in sections:
        expected["flagship"] = flagship_variant(scale, employees, label="flagship-base")
    if "variants" in sections:
        variants = {
            "missing_assignment": dict(assignment_variant="missing"),
            "duplicate_assignment": dict(assignment_variant="duplicate"),
            "invalid_center": dict(assignment_variant="invalid_center"),
            "negative_adjustment": dict(posting_variant="negative"),
            "empty_centers": dict(center_variant="empty_centers"),
            "empty_employees": dict(employee_variant="empty_employees"),
            "collision_b": dict(posting_variant="collision_b",
                                assignment_variant="collision_b",
                                center_variant="collision_b"),
            "swapped_bindings": dict(assignment_variant="collision_b"),
        }
        expected["variants"] = {}
        for name, kwargs in variants.items():
            expected["variants"][name] = flagship_variant(scale, employees, label=f"flagship-{name}",
                                                          **kwargs)
    if "control" in sections:
        expected["controlStatement"] = control_statement(scale, employees)
    if "exceptions" in sections:
        expected["exceptions"] = exceptions_family(scale, employees)
    if "budget" in sections:
        expected["budgetReview"] = budget_review(scale, employees)
    return expected


def main(argv: list[str]) -> int:
    import argparse
    parser = argparse.ArgumentParser(description="Compute independent expected results for the payroll lab.")
    parser.add_argument("--state", required=True)
    parser.add_argument("--scale", choices=sorted(recipe.SCALES), default="small")
    parser.add_argument("--sections", default=None,
                        help="comma-separated: flagship,variants,control,exceptions,budget")
    parser.add_argument("--docker", default="docker")
    args = parser.parse_args(argv)
    state_dir = Path(args.state).resolve()
    employees = recipe.employees_for_scale(args.scale, state_dir, docker_bin=args.docker)
    sections = None
    if args.sections:
        sections = [item.strip() for item in args.sections.split(",") if item.strip()]
    expected = generate_expected(args.scale, employees, sections=sections)
    output = state_dir / f"expected-{args.scale}.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(expected, ensure_ascii=False, separators=(",", ":")) + "\n",
                         encoding="utf-8")
    os.replace(temporary, output)
    summary = {
        "scale": args.scale,
        "output": str(output),
        "bytes": output.stat().st_size,
        "flagshipRows": expected.get("flagship", {}).get("summary", {}).get("distinctPostingIds"),
        "grandTotalCents": expected.get("flagship", {}).get("summary", {}).get("grandTotalCents"),
    }
    print(json.dumps(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
