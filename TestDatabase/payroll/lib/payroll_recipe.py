# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Deterministic payroll-lab recipe shared by the generator, oracle and verifier.

Standard library only.  The recipe is the single statement of how the synthetic
payroll data is derived from the pinned employees dataset; the live servers,
the SQLite fixtures and the review samples are all generated from it.  Every
amount is an integer number of cents.
"""

from __future__ import annotations

import calendar
import hashlib
import json
import os
import subprocess
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path

RECIPE_VERSION = 1
RECIPE_ID = "mad-payroll-lab-v1"

# The pinned employees dataset is the one TestDatabase already provisions into
# mad-mysql (MADMySQL/TestDatabase/db.conf, DATASET_COMMIT e324b561...).
STOCK_MYSQL_CONTAINER = "mad-mysql"
DATASET_COMMIT = "e324b56193ca506ab7cc1ab143a9153d8c4535d7"
FULL_EMPLOYEE_COUNT = 300024
FULL_EMPLOYEE_KEY_DIGEST = "5ae5342217899cd61f8ed53b44e044dcfc77ecbf0bfa75b40a1fae093d61f9ab"
SMALL_EMPLOYEE_COUNT = 1000
SMALL_EMPLOYEE_KEY_DIGEST = "3d0ff457f96efc5b635912fe85dbed59fafb49a6b1e44e3e05a521e57cfb2199"
SMALL_EMPLOYEE_FIXTURE = "fixtures/employees-1000.tsv"
SMALL_EMPLOYEE_FIXTURE_SHA256 = "8e23614baa657fd4580e34369fc1cba8f759963a29a7298d974dfc9a0e29e65c"

# Distributable samples use synthetic employee records with the same employee
# ids as the lab fixture, so every posting, assignment, region and total stays
# identical while the distributed folders contain no third-party data.
SYNTHETIC_EMPLOYEE_FIRST_ID = 10001
SYNTHETIC_FEMALE_FIRST_NAMES = (
    "Avery", "Blake", "Cameron", "Dakota", "Elliot",
    "Finley", "Harper", "Indigo", "Jordan", "Kendall",
    "Logan", "Morgan", "Nova", "Oakley", "Parker",
    "Quinn", "Reese", "Sage", "Taylor", "Umber",
    "Vale", "Wren", "Xenia", "Yael", "Zora",
)
SYNTHETIC_MALE_FIRST_NAMES = (
    "Arden", "Birch", "Cedar", "Dorian", "Emory",
    "Flint", "Gideon", "Hollis", "Ira", "Jules",
    "Kieran", "Linden", "Marlowe", "Nolan", "Orson",
    "Porter", "Quincy", "Rowan", "Silas", "Tobias",
    "Ulric", "Vaughn", "Wesley", "Xander", "Yarrow",
)
SYNTHETIC_LAST_NAMES = (
    "Ashby", "Barlow", "Calder", "Dunbar", "Ellery",
    "Fairfax", "Galloway", "Harlow", "Ives", "Jarrow",
    "Kendrick", "Langley", "Marston", "Nash", "Orrell",
    "Pemberton", "Quill", "Radnor", "Sedgwick", "Tanner",
    "Upton", "Vance", "Whitaker", "Yates", "Zeller",
    "Ainsley", "Bramble", "Corbin", "Delaney", "Emberly",
    "Fenwick", "Garrick", "Halstead", "Ingram", "Jessup",
    "Kingsley", "Lowell", "Mercer", "Norwood", "Overton",
    "Prescott", "Quinlan", "Ridley", "Sable", "Thorne",
    "Underhill", "Vickers", "Winslow", "Yardley", "Zephyr",
)

PERIOD_ORIGIN_YEAR = 2026
PERIOD_ORIGIN_MONTH = 1
CENTER_COUNT = 40
REGION_COUNT = 5
GROSS_BASE_CENTS = 100000
GROSS_MODULUS = 400001
GROSS_MULTIPLIER = 7919
DUPLICATE_EXTRA_CENTER_ID = 2
INVALID_CENTER_ID = 999
NEGATIVE_POSTING_ID = 2
NEGATIVE_GROSS_CENTS = -12345
COLLISION_B_POSTING_DELTA_CENTS = 123456
COLLISION_B_CENTER_SHIFT = 7

SCALES = {
    "small": {"postings": 1000, "employees": SMALL_EMPLOYEE_COUNT},
    "large": {"postings": 500000, "employees": FULL_EMPLOYEE_COUNT},
}

MONTH_NAMES = [
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
]


class RecipeError(RuntimeError):
    pass


@dataclass(frozen=True)
class Employee:
    employee_id: int
    first_name: str
    last_name: str
    full_name: str
    gender: str
    hire_date: str


def fixture_directory() -> Path:
    return Path(__file__).resolve().parent.parent / "fixtures"


def parse_employee_tsv(path: Path, header: bool = True) -> list[Employee]:
    rows: list[Employee] = []
    with open(path, "r", encoding="utf-8", newline="") as handle:
        first = True
        for line in handle:
            line = line.rstrip("\r\n")
            if not line:
                continue
            parts = line.split("\t")
            if first and header and parts[0] == "EmployeeId":
                first = False
                continue
            first = False
            if len(parts) != 5:
                raise RecipeError(f"employee row has {len(parts)} columns: {line!r}")
            emp_no = int(parts[0])
            first_name, last_name, gender, hire_date = parts[1], parts[2], parts[3], parts[4]
            rows.append(Employee(
                employee_id=emp_no,
                first_name=first_name,
                last_name=last_name,
                full_name=f"{first_name} {last_name}",
                gender=gender,
                hire_date=hire_date,
            ))
    return rows


def small_employees() -> list[Employee]:
    path = fixture_directory() / "employees-1000.tsv"
    data = path.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != SMALL_EMPLOYEE_FIXTURE_SHA256:
        raise RecipeError(f"small employee fixture digest {digest} != {SMALL_EMPLOYEE_FIXTURE_SHA256}")
    rows = parse_employee_tsv(path, header=True)
    if len(rows) != SMALL_EMPLOYEE_COUNT:
        raise RecipeError(f"small employee fixture has {len(rows)} rows, expected {SMALL_EMPLOYEE_COUNT}")
    if employee_key_digest(rows) != SMALL_EMPLOYEE_KEY_DIGEST:
        raise RecipeError("small employee key digest does not match the recipe")
    return rows


def synthetic_employees() -> list[Employee]:
    """Yields the deterministic synthetic directory used by distributed samples.

    The employee ids match the lab's small fixture (10001...11000), so postings,
    assignments, centers, budgets and every total are identical to the lab base
    scenario.  The names, gender labels and hire dates are generated here and are
    not derived from any third-party dataset.
    """
    rows: list[Employee] = []
    for position in range(SMALL_EMPLOYEE_COUNT):
        employee_id = SYNTHETIC_EMPLOYEE_FIRST_ID + position
        gender = "F" if position % 2 == 0 else "M"
        pair_index = position // 2
        if gender == "F":
            first = SYNTHETIC_FEMALE_FIRST_NAMES[pair_index % len(SYNTHETIC_FEMALE_FIRST_NAMES)]
        else:
            first = SYNTHETIC_MALE_FIRST_NAMES[pair_index % len(SYNTHETIC_MALE_FIRST_NAMES)]
        group = pair_index // len(SYNTHETIC_FEMALE_FIRST_NAMES)
        within = pair_index % len(SYNTHETIC_FEMALE_FIRST_NAMES)
        last = SYNTHETIC_LAST_NAMES[(group * 3 + within) % len(SYNTHETIC_LAST_NAMES)]
        hire_date = date(1985, 1, 1) + timedelta(days=(position * 137 + 41) % 14610)
        rows.append(Employee(
            employee_id=employee_id,
            first_name=first,
            last_name=last,
            full_name=f"{first} {last}",
            gender=gender,
            hire_date=hire_date.isoformat(),
        ))
    if employee_key_digest(rows) != SMALL_EMPLOYEE_KEY_DIGEST:
        raise RecipeError("synthetic employee key digest does not match the recipe")
    return rows


def extract_full_employees(destination: Path, docker_bin: str = "docker") -> None:
    """Streams the pinned employees dataset, ordered by emp_no, into `destination`."""
    destination.parent.mkdir(parents=True, exist_ok=True)
    sql = ("SELECT emp_no, first_name, last_name, gender, DATE_FORMAT(hire_date, '%Y-%m-%d') "
           "FROM employees.employees ORDER BY emp_no")
    temporary = destination.with_suffix(destination.suffix + ".tmp")
    with open(temporary, "wb") as handle:
        env = dict(os.environ)
        env["MYSQL_PWD"] = "root"
        if os.name == "nt":
            env["MSYS_NO_PATHCONV"] = "1"
        proc = subprocess.run(
            [docker_bin, "exec", "-e", "MYSQL_PWD", STOCK_MYSQL_CONTAINER,
             "mysql", "-uroot", "-N", "-B", "-e", sql],
            stdout=handle,
            stderr=subprocess.PIPE,
            check=False,
            env=env,
        )
    if proc.returncode != 0:
        temporary.unlink(missing_ok=True)
        raise RecipeError("could not extract the pinned employees dataset from mad-mysql: "
                          + proc.stderr.decode("utf-8", "replace").strip())
    os.replace(temporary, destination)


def full_employees(state_dir: Path, docker_bin: str = "docker") -> list[Employee]:
    cached = state_dir / "extracted" / "employees-full.tsv"
    if not cached.exists():
        extract_full_employees(cached, docker_bin=docker_bin)
    rows = parse_employee_tsv(cached, header=False)
    if len(rows) != FULL_EMPLOYEE_COUNT:
        raise RecipeError(f"extracted employees has {len(rows)} rows, expected {FULL_EMPLOYEE_COUNT}")
    if employee_key_digest(rows) != FULL_EMPLOYEE_KEY_DIGEST:
        raise RecipeError("extracted employee key digest does not match the pinned dataset")
    return rows


def employee_key_digest(rows: list[Employee]) -> str:
    digest = hashlib.sha256()
    digest.update(b"mad-payroll-employee-keys-v1\n")
    for row in rows:
        digest.update(str(row.employee_id).encode("ascii"))
        digest.update(b"\n")
    return digest.hexdigest()


def employees_for_scale(scale: str, state_dir: Path, docker_bin: str = "docker") -> list[Employee]:
    if scale == "small":
        return small_employees()
    if scale == "large":
        return full_employees(state_dir, docker_bin=docker_bin)
    raise RecipeError(f"unknown scale {scale!r}")


def scale_parameters(scale: str) -> dict:
    if scale not in SCALES:
        raise RecipeError(f"unknown scale {scale!r} (expected small or large)")
    params = dict(SCALES[scale])
    params["scale"] = scale
    return params


def format_period(pass_index: int, origin_year: int = PERIOD_ORIGIN_YEAR,
                  origin_month: int = PERIOD_ORIGIN_MONTH) -> str:
    month_index = origin_month - 1 + pass_index
    year = origin_year + month_index // 12
    month = month_index % 12 + 1
    return f"{year:04d}-{month:02d}"


def period_name(period_code: str) -> str:
    year, month = period_code.split("-")
    return f"{MONTH_NAMES[int(month) - 1]} {int(year)}"


def period_count(posting_count: int, employee_count: int) -> int:
    return (posting_count - 1) // employee_count + 1


def center_for_position(position: int) -> int:
    return 1 + (position % CENTER_COUNT)


def region_for_center(center_id: int) -> int:
    return 1 + ((center_id - 1) % REGION_COUNT)


def center_name(center_id: int, variant: str = "base") -> str:
    if variant == "collision_b":
        return f"Collision B Center {center_id:02d}"
    return f"Center {center_id:02d}"


def region_name(region_id: int, variant: str = "base") -> str:
    if variant == "collision_b":
        return f"Collision B Region {region_id}"
    return f"Region {region_id}"


def collision_b_center_id(center_id: int) -> int:
    return 1 + ((center_id - 1 + COLLISION_B_CENTER_SHIFT) % CENTER_COUNT)


def collision_b_region_for_center(center_id: int) -> int:
    # Center 1 (region 1 in the base fixture) moves to region 2: a known,
    # single region-allocation change that the verifier checks directly.
    return 1 + (((center_id - 1) + 1) % REGION_COUNT)


def gross_cents_for_posting(posting_id: int) -> int:
    return GROSS_BASE_CENTS + ((posting_id * GROSS_MULTIPLIER) % GROSS_MODULUS)


def cents_to_amount_text(cents: int) -> str:
    sign = "-" if cents < 0 else ""
    value = abs(cents)
    return f"{sign}{value // 100}.{value % 100:02d}"


def posting_rows(scale: str, employees: list[Employee], variant: str = "base"):
    """Yields PayrollPostings tuples in PostingId order.

    Tuple: (PostingId, EmployeeId, PayPeriod, GrossCents, GrossAmount)
    """
    params = scale_parameters(scale)
    n_postings = params["postings"]
    employee_count = len(employees)
    if employee_count == 0:
        raise RecipeError("posting generation needs at least one employee key")
    for posting_id in range(1, n_postings + 1):
        position = (posting_id - 1) % employee_count
        pass_index = (posting_id - 1) // employee_count
        period_code = format_period(pass_index)
        cents = gross_cents_for_posting(posting_id)
        if variant == "negative" and posting_id == NEGATIVE_POSTING_ID:
            cents = NEGATIVE_GROSS_CENTS
        elif variant == "collision_b" and posting_id == 1:
            cents += COLLISION_B_POSTING_DELTA_CENTS
        yield (posting_id, employees[position].employee_id, period_code, cents,
               cents_to_amount_text(cents))


def assignment_rows(scale: str, employees: list[Employee], variant: str = "base"):
    """Yields EmployeeAssignment tuples in EmployeeId, CostCenterId order.

    Tuple: (EmployeeId, CostCenterId)
    """
    params = scale_parameters(scale)
    count = len(employees)
    rows: list[tuple[int, int]] = []
    for position in range(count):
        employee_id = employees[position].employee_id
        center_id = center_for_position(position)
        if variant == "missing" and position == 0:
            continue
        if variant == "invalid_center" and position == 1:
            center_id = INVALID_CENTER_ID
        if variant == "collision_b":
            center_id = collision_b_center_id(center_id)
        rows.append((employee_id, center_id))
    if variant == "duplicate":
        rows.append((employees[0].employee_id, DUPLICATE_EXTRA_CENTER_ID))
    rows.sort(key=lambda item: (item[0], item[1]))
    for row in rows:
        yield row


def center_rows(variant: str = "base"):
    """Yields CostCenter tuples in CostCenterId order.

    Tuple: (CostCenterId, CenterName, RegionId, RegionName)
    """
    if variant == "empty_centers":
        return
    for center_id in range(1, CENTER_COUNT + 1):
        if variant == "collision_b":
            region_id = collision_b_region_for_center(center_id)
            yield (center_id, center_name(center_id, variant), region_id,
                   region_name(region_id, variant))
        else:
            region_id = region_for_center(center_id)
            yield (center_id, center_name(center_id, variant), region_id,
                   region_name(region_id, variant))


def period_rows(scale: str):
    params = scale_parameters(scale)
    count = period_count(params["postings"], params["employees"])
    for index in range(count):
        code = format_period(index)
        yield (code, period_name(code))


def base_assignment_map(employees: list[Employee]) -> dict[int, int]:
    return {employees[position].employee_id: center_for_position(position)
            for position in range(len(employees))}


def actual_by_region_period(scale: str, employees: list[Employee]) -> dict[tuple[int, str], tuple[int, int]]:
    """Independent Python oracle for the base fixture: (region, period) -> (postings, cents)."""
    params = scale_parameters(scale)
    totals: dict[tuple[int, str], list[int]] = {}
    for posting_id in range(1, params["postings"] + 1):
        position = (posting_id - 1) % params["employees"]
        pass_index = (posting_id - 1) // params["employees"]
        period_code = format_period(pass_index)
        center_id = center_for_position(position)
        region_id = region_for_center(center_id)
        cents = gross_cents_for_posting(posting_id)
        entry = totals.setdefault((region_id, period_code), [0, 0])
        entry[0] += 1
        entry[1] += cents
    return {key: (value[0], value[1]) for key, value in totals.items()}


def budget_cents_for(region_id: int, period_code: str, actual_cents: int) -> int:
    """Deterministic budget for one (region, period) cell, in cents.

    Missing and zero targets are deliberate:
      * period 0, region 3 has no RegionalBudgets row (missing target);
      * period 0, region 5 has a row with BudgetCents = 0 (zero target);
      * period 1, region 2 has no RegionalBudgets row (large scale only).
    """
    period_index = int(period_code[:4]) * 12 + (int(period_code[5:7]) - 1)
    origin_index = PERIOD_ORIGIN_YEAR * 12 + (PERIOD_ORIGIN_MONTH - 1)
    pass_index = period_index - origin_index
    if (pass_index, region_id) in ((0, 3), (1, 2)):
        return None  # missing target
    if (pass_index, region_id) == (0, 5):
        return 0  # zero target
    rounded = (actual_cents // 1_000_000 + 1 + region_id + pass_index) * 1_000_000
    return max(1, rounded + region_id * 25_000 + pass_index * 50_000)


def budget_rows(scale: str, employees: list[Employee]):
    """Yields RegionalBudgets tuples in BudgetId order.

    Tuple: (BudgetId, RegionId, PeriodCode, BudgetCents, BudgetAmount)
    """
    periods = [code for code, _ in period_rows(scale)]
    actuals = actual_by_region_period(scale, employees)
    budget_id = 0
    for period_code in periods:
        for region_id in range(1, REGION_COUNT + 1):
            actual_cents = actuals.get((region_id, period_code), (0, 0))[1]
            cents = budget_cents_for(region_id, period_code, actual_cents)
            if cents is None:
                continue
            budget_id += 1
            yield (budget_id, region_id, period_code, cents, cents_to_amount_text(cents))


def recipe_manifest(scale: str, employees: list[Employee]) -> dict:
    params = scale_parameters(scale)
    periods = [code for code, _ in period_rows(scale)]
    return {
        "recipe": RECIPE_ID,
        "recipeVersion": RECIPE_VERSION,
        "scale": scale,
        "postings": params["postings"],
        "employees": params["employees"],
        "centers": CENTER_COUNT,
        "regions": REGION_COUNT,
        "periodOrigin": f"{PERIOD_ORIGIN_YEAR:04d}-{PERIOD_ORIGIN_MONTH:02d}",
        "periods": periods,
        "datasetCommit": DATASET_COMMIT,
        "employeeKeyDigest": employee_key_digest(employees),
        "constants": {
            "grossBaseCents": GROSS_BASE_CENTS,
            "grossModulus": GROSS_MODULUS,
            "grossMultiplier": GROSS_MULTIPLIER,
            "centerCount": CENTER_COUNT,
            "regionCount": REGION_COUNT,
            "negativePostingId": NEGATIVE_POSTING_ID,
            "negativeGrossCents": NEGATIVE_GROSS_CENTS,
            "collisionBPostingDeltaCents": COLLISION_B_POSTING_DELTA_CENTS,
            "collisionBCenterShift": COLLISION_B_CENTER_SHIFT,
            "collisionBCenter1Region": collision_b_region_for_center(1),
        },
    }


def canonical_json(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=False)


def rows_digest(columns: list[str], rows, domain: str) -> str:
    """SHA-256 over canonical JSON lines of rows in the given order."""
    digest = hashlib.sha256()
    digest.update(domain.encode("utf-8"))
    digest.update(b"\n")
    digest.update(canonical_json(columns).encode("utf-8"))
    digest.update(b"\n")
    for row in rows:
        digest.update(canonical_json(list(row)).encode("utf-8"))
        digest.update(b"\n")
    return digest.hexdigest()


def sort_key_nulls_last(primary, secondary=None, tertiary=None):
    def key(row):
        parts = []
        for value in (primary(row), secondary(row) if secondary else None,
                      tertiary(row) if tertiary else None):
            if value is None:
                parts.append((1, 0))
            elif isinstance(value, str):
                parts.append((0, value))
            else:
                parts.append((0, int(value)))
        return tuple(parts)
    return key
