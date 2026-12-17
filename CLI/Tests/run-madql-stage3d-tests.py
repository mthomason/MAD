#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Stage 3D standalone/document acceptance over portable SQLite fixtures.

Covers acceptance A (direct/nested/WITH join parity, fan-out, ON/WHERE NULL
semantics, hidden keys, review change and pinned export), B (UNION ALL, UNION,
INTERSECT, EXCEPT, precedence, type rules, decimal reconciliation, text/NULL
distinction, failure containment), C1 (profitability with typed parameter),
the core scalar/CAST/remainder matrix and diagnostics, and document
save/refresh/emit/apply/refusal/revoke-preservation lifecycles.

Run:
    python3 CLI/Tests/run-madql-stage3d-tests.py --mad Mac/build/mad-cli/mad
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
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


def run(mad: Path, args: list[str], cwd: Path, timeout: int = 120) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    env.pop("MAD_CLI_MESSAGES", None)
    env["MAD_CLI_MESSAGES"] = str(Path(__file__).resolve().parents[2] / "CLI" / "Resources" / "Messages.json")
    return subprocess.run([str(mad), *args], cwd=str(cwd), capture_output=True, text=True, env=env, timeout=timeout)


def run_json(name: str, mad: Path, args: list[str], cwd: Path, expect_exit: int | None = 0) -> tuple[subprocess.CompletedProcess, dict]:
    proc = run(mad, args, cwd)
    try:
        payload = json.loads(proc.stdout)
    except Exception:
        payload = {"__raw__": proc.stdout[:1000], "__stderr__": proc.stderr[:1000]}
    if expect_exit is not None:
        check(name, proc.returncode == expect_exit, f"exit {proc.returncode}: {proc.stdout[:300]} {proc.stderr[:300]}")
    return proc, payload


def rows_of(payload: dict) -> list[tuple]:
    return [tuple(r) for r in payload.get("rows") or []]


def keys_of(payload: dict) -> list[str]:
    return [c.get("key") for c in payload.get("columns") or []]


def valid_generation_token(value: object) -> bool:
    """True only for a non-empty, non-placeholder generation identifier."""
    if not isinstance(value, str):
        return False
    token = value.strip()
    if len(token) < 8 or token.lower() in ("none", "null", "undefined", "pending"):
        return False
    return any(ch.isalnum() for ch in token) and any(ch.isdigit() for ch in token)


def pinned_retention_verdict(returncode: int, error_code: object, destination_bytes: bytes | None,
                             original_bytes: bytes, sentinel_bytes: bytes) -> bool:
    """Evaluate a retained pinned export against deterministic bytes or refusal.

    A success must reproduce the original pinned bytes exactly (never the
    preexisting sentinel or refreshed content).  A refusal must be an explicit
    E_GENERATION with the preexisting sentinel left byte-identical.
    """
    if returncode == 0:
        return (isinstance(destination_bytes, bytes) and destination_bytes == original_bytes
                and destination_bytes != sentinel_bytes)
    return (error_code == "E_GENERATION" and destination_bytes == sentinel_bytes
            and sentinel_bytes != original_bytes)


def retry_publication_verdict(first_published: object, first_generation: object,
                              retry_ok: object, retry_published: object,
                              retry_generation: object) -> bool:
    """Retry must publish a valid, distinct generation (missing tokens never pass)."""
    return (first_published is True and retry_ok is True and retry_published is True
            and valid_generation_token(first_generation)
            and valid_generation_token(retry_generation)
            and first_generation != retry_generation)


def sqlite_exec(path: Path, script: str) -> None:
    connection = sqlite3.connect(str(path))
    try:
        connection.executescript(script)
        connection.commit()
    finally:
        connection.close()


def sqlite_exec_params(path: Path, script: str, params: list[tuple]) -> None:
    connection = sqlite3.connect(str(path))
    try:
        connection.executescript(script)
        connection.executemany("INSERT INTO TextData VALUES (?, ?)", params)
        connection.commit()
    finally:
        connection.close()


def bindings_file(directory: Path, name: str, mapping: dict[str, str]) -> Path:
    path = directory / name
    path.write_text(json.dumps({source: {"driver": "sqlite3", "file": file}
                                for source, file in mapping.items()}, indent="\t") + "\n", encoding="utf-8")
    return path


def write_program(directory: Path, name: str, text: str) -> Path:
    path = directory / name
    path.write_text(text, encoding="utf-8")
    return path


def make_fixtures(work: Path) -> dict[str, Path]:
    sales = work / "sales.sqlite"
    sqlite_exec(sales, """
CREATE TABLE InvoiceHeader(InvoiceId INTEGER PRIMARY KEY, CustomerId INTEGER);
CREATE TABLE InvoiceRows(InvoiceId INTEGER, LineNo INTEGER, Product TEXT, AmountCents INTEGER, PRIMARY KEY(InvoiceId, LineNo));
INSERT INTO InvoiceHeader VALUES (101,1),(102,2),(103,3),(104,4);
INSERT INTO InvoiceRows VALUES (101,1,'Pen',1000),(101,2,'Pad',500),(102,1,'Ink',2500),(103,1,'Clip',700),(104,1,'Box',300);
CREATE TABLE FanHeader(InvoiceId INTEGER PRIMARY KEY, CustomerId INTEGER);
CREATE TABLE FanRows(InvoiceId INTEGER, LineNo INTEGER, Product TEXT, AmountCents INTEGER, PRIMARY KEY(InvoiceId, LineNo));
INSERT INTO FanHeader VALUES (1,1);
INSERT INTO FanRows VALUES (1,1,'Pen',1000),(1,2,'Ink',1000);
CREATE TABLE Lines(CustomerId INTEGER, ProductId INTEGER, Qty INTEGER, UnitCents INTEGER);
INSERT INTO Lines VALUES (1,10,2,1200),(1,11,1,600),(2,10,1,1200),(3,11,1,300);
""")
    web = work / "web.sqlite"
    sqlite_exec(web, """
CREATE TABLE Customer(CustomerId INTEGER PRIMARY KEY, Email TEXT);
CREATE TABLE Reviews(ReviewId INTEGER PRIMARY KEY, CustomerId INTEGER, Review TEXT);
INSERT INTO Customer VALUES (1,'one@example.test'),(2,'two@example.test'),(4,'four@example.test');
INSERT INTO Reviews VALUES (11,1,'Good'),(12,1,'Again'),(41,4,'Good');
CREATE TABLE FanReviews(ReviewId INTEGER PRIMARY KEY, CustomerId INTEGER, Review TEXT);
INSERT INTO FanReviews VALUES (11,1,'Good'),(12,1,'Again');
""")
    north = work / "north.sqlite"
    sqlite_exec(north, """
CREATE TABLE Invoices(InvoiceId INTEGER, AmountCents INTEGER);
INSERT INTO Invoices VALUES (1,1000),(2,2000),(3,NULL);
CREATE TABLE DecimalAmounts(RegionTag TEXT, Amount NUMERIC(24,8));
INSERT INTO DecimalAmounts VALUES ('N',1.50000000),('N',2.25000000),('N',NULL);
CREATE TABLE TextValues(V TEXT);
INSERT INTO TextValues VALUES (''),(NULL),('a');
""")
    south = work / "south.sqlite"
    sqlite_exec(south, """
CREATE TABLE Invoices(InvoiceId INTEGER, AmountCents INTEGER);
INSERT INTO Invoices VALUES (1,1000),(4,500),(3,NULL);
""")
    west = work / "west.sqlite"
    sqlite_exec(west, """
CREATE TABLE Invoices(InvoiceId INTEGER, AmountCents INTEGER);
INSERT INTO Invoices VALUES (5,0),(6,-250),(2,2000);
CREATE TABLE DecimalAmounts(RegionTag TEXT, Amount NUMERIC(24,4));
INSERT INTO DecimalAmounts VALUES ('W',1.5000),('W',0.0000),('W',NULL);
CREATE TABLE TextValues(V TEXT);
INSERT INTO TextValues VALUES (''),(NULL),('A');
""")
    catalog = work / "catalog.sqlite"
    sqlite_exec(catalog, """
CREATE TABLE Products(ProductId INTEGER PRIMARY KEY, CostCents INTEGER);
INSERT INTO Products VALUES (10,700),(11,400);
""")
    finance = work / "finance.sqlite"
    sqlite_exec(finance, """
CREATE TABLE Expenses(CustomerId INTEGER, ExpenseCents INTEGER);
INSERT INTO Expenses VALUES (1,200),(1,100),(2,500);
CREATE TABLE TextData(Id INTEGER PRIMARY KEY, Body TEXT);
""")
    connection = sqlite3.connect(str(finance))
    try:
        connection.executemany("INSERT INTO TextData VALUES (?, ?)",
                               [(1, "a\x00b"), (2, " tab\t"), (3, "é")])
        connection.commit()
    finally:
        connection.close()
    return {"sales": sales, "web": web, "north": north, "south": south, "west": west,
            "catalog": catalog, "finance": finance}


PROGRAMS = {
    "a1": """SELECT
    h.InvoiceId,
    r.LineNo,
    r.Product,
    r.AmountCents,
    c.Email,
    v.ReviewId,
    v.Review
FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId
LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;
""",
    "a2": """SELECT s.InvoiceId, s.LineNo, s.Product, s.AmountCents, w.Email, w.ReviewId, w.Review
FROM (
    SELECT h.InvoiceId, h.CustomerId, r.LineNo, r.Product, r.AmountCents
    FROM sales.InvoiceHeader AS h
    INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
) AS s
LEFT JOIN (
    SELECT c.CustomerId, c.Email, v.ReviewId, v.Review
    FROM web.Customer AS c LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
) AS w ON s.CustomerId = w.CustomerId
ORDER BY s.InvoiceId, s.LineNo, w.ReviewId;
""",
    "a3": """WITH SalesLines AS (
    SELECT h.InvoiceId, h.CustomerId, r.LineNo, r.Product, r.AmountCents
    FROM sales.InvoiceHeader AS h
    INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
), Feedback AS (
    SELECT c.CustomerId, c.Email, v.ReviewId, v.Review
    FROM web.Customer AS c LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
)
SELECT s.InvoiceId, s.LineNo, s.Product, s.AmountCents, w.Email, w.ReviewId, w.Review
FROM SalesLines AS s LEFT JOIN Feedback AS w ON s.CustomerId = w.CustomerId
ORDER BY s.InvoiceId, s.LineNo, w.ReviewId;
""",
    "fanout": """SELECT SUM(r.AmountCents) AS JoinedTotal, SUM(DISTINCT r.AmountCents) AS DistinctTotal
FROM sales.FanHeader AS h
INNER JOIN sales.FanRows AS r ON h.InvoiceId = r.InvoiceId
INNER JOIN web.FanReviews AS v ON h.CustomerId = v.CustomerId;
""",
    "b-group": """WITH AllSales AS (
    SELECT 'North' AS Region, InvoiceId, AmountCents FROM north.Invoices
    UNION ALL SELECT 'South' AS Region, InvoiceId, AmountCents FROM south.Invoices
    UNION ALL SELECT 'West' AS Region, InvoiceId, AmountCents FROM west.Invoices
)
SELECT Region, COUNT(*) AS InvoiceCount, COUNT(AmountCents) AS PricedCount, SUM(AmountCents) AS TotalCents
FROM AllSales GROUP BY Region ORDER BY Region;
""",
    "b-union": """SELECT InvoiceId, AmountCents FROM north.Invoices
UNION SELECT InvoiceId, AmountCents FROM south.Invoices
UNION SELECT InvoiceId, AmountCents FROM west.Invoices
ORDER BY InvoiceId;
""",
    "b-union-all": """SELECT InvoiceId, AmountCents FROM north.Invoices
UNION ALL SELECT InvoiceId, AmountCents FROM south.Invoices
UNION ALL SELECT InvoiceId, AmountCents FROM west.Invoices
ORDER BY InvoiceId;
""",
    "b-intersect": """SELECT InvoiceId, AmountCents FROM north.Invoices
INTERSECT SELECT InvoiceId, AmountCents FROM south.Invoices ORDER BY InvoiceId;
""",
    "b-except": """SELECT InvoiceId, AmountCents FROM north.Invoices
EXCEPT SELECT InvoiceId, AmountCents FROM south.Invoices ORDER BY InvoiceId;
""",
    "b-prec-unparen": """SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1
UNION SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 2
INTERSECT SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 2 ORDER BY v;
""",
    "b-prec-paren": """(SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1
UNION SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 2)
INTERSECT SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 2 ORDER BY v;
""",
    "b-arity": """SELECT InvoiceId AS a FROM north.Invoices
UNION ALL SELECT InvoiceId AS a, AmountCents AS b FROM south.Invoices;
""",
    "b-kinds": """SELECT AmountCents AS x FROM north.Invoices
UNION SELECT CAST(InvoiceId AS TEXT) AS x FROM south.Invoices;
""",
    "b-decimal-union-all": """SELECT RegionTag AS RegionTag, Amount AS Amount FROM north.DecimalAmounts
UNION ALL SELECT RegionTag AS RegionTag, Amount AS Amount FROM west.DecimalAmounts
ORDER BY RegionTag ASC, Amount ASC;
""",
    "b-decimal-distinct": """SELECT Amount AS Amount FROM north.DecimalAmounts
UNION SELECT Amount AS Amount FROM west.DecimalAmounts ORDER BY Amount ASC;
""",
    "b-decimal-sum": """WITH Amounts AS (
    SELECT 'North' AS Region, Amount FROM north.DecimalAmounts
    UNION ALL SELECT 'West' AS Region, Amount FROM west.DecimalAmounts
)
SELECT Region, SUM(Amount) AS Total FROM Amounts GROUP BY Region ORDER BY Region;
""",
    "b-text-union-all": """SELECT V AS V FROM north.TextValues
UNION ALL SELECT V AS V FROM west.TextValues;
""",
    "b-text-distinct": """SELECT V AS V FROM north.TextValues
UNION SELECT V AS V FROM west.TextValues;
""",
    "b-first-alias": """SELECT InvoiceId AS first_name, AmountCents AS first_amount FROM north.Invoices
UNION ALL SELECT InvoiceId AS other_name, AmountCents AS other_amount FROM south.Invoices
ORDER BY first_name ASC, first_amount ASC;
""",
    "b-bad-final-alias": """SELECT InvoiceId AS first_name, AmountCents AS first_amount FROM north.Invoices
UNION ALL SELECT InvoiceId AS other_name, AmountCents AS other_amount FROM south.Invoices
ORDER BY other_name;
""",
    "b-duplicate-arm": """SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1
UNION ALL SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1;
""",
    "b-empty-arm": """SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1
UNION ALL SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 999
UNION ALL SELECT InvoiceId AS v FROM south.Invoices WHERE InvoiceId = 4 ORDER BY v;
""",
    "b-nested": """WITH RegionNumbers AS (
    SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 1
    UNION SELECT InvoiceId AS v FROM north.Invoices WHERE InvoiceId = 2
)
SELECT v FROM RegionNumbers
UNION ALL SELECT InvoiceId AS v FROM south.Invoices WHERE InvoiceId = 4
ORDER BY v;
""",
    "c1": """PARAMETER minimumProfit INTEGER;

WITH Margins AS (
    SELECT l.CustomerId, SUM(l.Qty * (l.UnitCents - p.CostCents)) AS MarginCents
    FROM sales.Lines AS l INNER JOIN catalog.Products AS p ON l.ProductId = p.ProductId
    GROUP BY l.CustomerId
),
Costs AS (
    SELECT e.CustomerId, SUM(e.ExpenseCents) AS ExpenseCents
    FROM finance.Expenses AS e GROUP BY e.CustomerId
),
Profits AS (
    SELECT m.CustomerId, m.MarginCents - COALESCE(c.ExpenseCents, 0) AS ProfitCents
    FROM Margins AS m LEFT JOIN Costs AS c ON m.CustomerId = c.CustomerId
)
SELECT CustomerId, ProfitCents,
       CASE WHEN ProfitCents > 0 THEN 'Profit'
            WHEN ProfitCents = 0 THEN 'Even'
            ELSE 'Loss' END AS Outcome
FROM Profits
WHERE ProfitCents >= :minimumProfit
ORDER BY CustomerId;
""",
    "expressions": """SELECT ABS(-5) AS A, CEILING(1.20) AS C, FLOOR(-1.20) AS F,
ROUND(2.345, 2) AS R, ROUND(-2.345, 2) AS RN, ROUND(2.5, 0) AS RT, ROUND(-2.5, 0) AS RTN,
ROUND(125, -1) AS RI, CAST(12.00 AS INTEGER) AS CI, CAST(CAST('12.5' AS DECIMAL(10,1)) AS TEXT) AS CT,
CAST('TRUE' AS BOOLEAN) AS CB, CAST('2026-01-02' AS DATE) AS CD,
CAST('2026-01-02 03:04:05' AS TIMESTAMP) AS CTS, UPPER('abcé') AS U, LOWER('ABCÉ') AS L,
TRIM('  x  ') AS T, LENGTH('a😀b') AS LEN, SUBSTRING('a😀bc', 2, 2) AS SUB,
SUBSTRING('a😀bc', 2) AS SUB2, SUBSTRING('a😀bc', 3, 0) AS SUB0,
NULLIF(5, 5) AS N1, NULLIF(5, 6) AS N2, NULLIF(CAST('1.0' AS DECIMAL(10,1)), CAST('1.00' AS DECIMAL(10,2))) AS N3,
7 % 3 AS M1, -7 % 3 AS M2, 7 % -3 AS M3, 5 + 2 * 3 AS P,
CASE WHEN FALSE THEN 1 / 0 ELSE 7 END AS SC, COALESCE(7, 1 / 0) AS CS,
CAST('99999999999999999999999999999999999999' AS DECIMAL(38,0)) AS BIG,
CAST('0.00000000000000000000000000000000000001' AS DECIMAL(38,38)) AS TINY
FROM north.Invoices WHERE InvoiceId = 1;
""",
    "min-remainder": "SELECT (-9223372036854775808) % -1 AS r, -7 % 3 AS n FROM north.Invoices WHERE InvoiceId = 1;\n",
    "aggregates-empty": """SELECT COUNT(*) AS c, COUNT(AmountCents) AS n, SUM(AmountCents) AS s,
AVG(AmountCents) AS a, MIN(AmountCents) AS mn, MAX(AmountCents) AS mx FROM north.Invoices WHERE InvoiceId = 999;
""",
    "aggregates-null": "SELECT COUNT(*) AS c, COUNT(AmountCents) AS n, SUM(AmountCents) AS s FROM south.Invoices WHERE InvoiceId = 3;\n",
    "aggregates-distinct": """SELECT SUM(DISTINCT x) AS s, COUNT(DISTINCT x) AS c FROM (
    SELECT 10 AS x FROM north.Invoices WHERE InvoiceId = 1
    UNION ALL SELECT CAST('10.00' AS DECIMAL(10,2)) AS x FROM north.Invoices WHERE InvoiceId = 1
    UNION ALL SELECT CAST(NULL AS DECIMAL(10,2)) AS x FROM north.Invoices WHERE InvoiceId = 1
) AS u;
""",
    "param-parity": """PARAMETER invoice INTEGER;
SELECT h.InvoiceId AS InvoiceId, r.Product AS Product FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId WHERE h.InvoiceId = :invoice;
""",
    "literal-parity": """SELECT h.InvoiceId AS InvoiceId, r.Product AS Product FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId WHERE h.InvoiceId = 102;
""",
    "text-data": """SELECT Id, LENGTH(Body) AS l, UPPER(Body) AS u, SUBSTRING(Body, 2, 1) AS s, TRIM(Body) AS t
FROM finance.TextData ORDER BY Id;
""",
    "a1-edited": """SELECT h.InvoiceId AS InvoiceNo, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId, v.Review AS Comment
FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId
LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
WHERE h.InvoiceId >= 102
ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;
""",
    "a1-remove": """SELECT h.InvoiceId, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId
FROM sales.InvoiceHeader AS h
INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId
LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId
LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId
ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;
""",
    "b-derived": """SELECT u.id AS id, u.code AS code FROM (
    SELECT InvoiceId AS id, CAST(AmountCents AS TEXT) AS code FROM north.Invoices
    UNION SELECT InvoiceId AS id, CAST(AmountCents AS TEXT) AS code FROM north.Invoices WHERE InvoiceId <= 2
) AS u ORDER BY u.id;
""",
    "logic": """SELECT CASE WHEN (FALSE AND NULL) THEN 'T' ELSE 'F' END AS a,
CASE WHEN (TRUE OR NULL) THEN 'T' ELSE 'F' END AS b,
CASE WHEN (NOT NULL) THEN 'T' ELSE 'F' END AS c,
CASE WHEN (NULL OR FALSE) THEN 'T' ELSE 'F' END AS d,
CASE WHEN FALSE THEN 'T' WHEN NULL THEN 'X' ELSE 'F' END AS e
FROM north.Invoices WHERE InvoiceId = 1;
""",
    "unicode-marks": "SELECT LENGTH('e\u0301') AS combining, LENGTH('\u00e9') AS precomposed, SUBSTRING('e\u0301x', 2, 1) AS second, UPPER('a\u00dfz') AS up, LOWER('A\u00c9Z') AS lo, 'it''s' AS escaped FROM north.Invoices WHERE InvoiceId = 1;\n",
    "b-with": """WITH Combined AS (
    SELECT InvoiceId AS id FROM north.Invoices WHERE InvoiceId <= 2
    UNION SELECT InvoiceId AS id FROM north.Invoices WHERE InvoiceId >= 2
)
SELECT id FROM Combined ORDER BY id;
""",
}

A_ROWS = [
    (101, 1, "Pen", 1000, "one@example.test", 11, "Good"),
    (101, 1, "Pen", 1000, "one@example.test", 12, "Again"),
    (101, 2, "Pad", 500, "one@example.test", 11, "Good"),
    (101, 2, "Pad", 500, "one@example.test", 12, "Again"),
    (102, 1, "Ink", 2500, "two@example.test", None, None),
    (103, 1, "Clip", 700, None, None, None),
    (104, 1, "Box", 300, "four@example.test", 41, "Good"),
]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mad", default="Mac/build/mad-cli/mad", help="path to built mad CLI")
    parser.add_argument("--keep", action="store_true", help="keep temporary work directory")
    args = parser.parse_args()
    mad = Path(args.mad).resolve()
    if not mad.is_file():
        print(f"mad binary not found: {mad}", file=sys.stderr)
        return 2
    work = Path(tempfile.mkdtemp(prefix="mad-stage3d-cli-"))
    try:
        fixtures = make_fixtures(work)
        for name, text in PROGRAMS.items():
            write_program(work, f"{name}.madql", text)
        bind_a = bindings_file(work, "bind-a.json", {"sales": "sales.sqlite", "web": "web.sqlite"})
        bind_b = bindings_file(work, "bind-b.json", {"north": "north.sqlite", "south": "south.sqlite", "west": "west.sqlite"})
        bind_c1 = bindings_file(work, "bind-c1.json", {"sales": "sales.sqlite", "catalog": "catalog.sqlite", "finance": "finance.sqlite"})
        bind_nw = bindings_file(work, "bind-nw.json", {"north": "north.sqlite", "west": "west.sqlite"})
        bind_fail = bindings_file(work, "bind-fail.json", {"north": "north.sqlite", "south": "south.sqlite", "west": "missing-west.sqlite"})

        # --- Acceptance A: direct, nested, WITH parity ---
        for label in ("a1", "a2", "a3"):
            _, payload = run_json(f"A {label} succeeds", mad, ["run", f"{label}.madql", "--bindings", str(bind_a), "--json"], work)
            check(f"A {label} seven columns", keys_of(payload) ==
                  ["InvoiceId", "LineNo", "Product", "AmountCents", "Email", "ReviewId", "Review"], keys_of(payload))
            check(f"A {label} seven rows", rows_of(payload) == A_ROWS, rows_of(payload))
            check(f"A {label} joined total 6500 cents",
                  sum(r[3] for r in rows_of(payload)) == 6500, rows_of(payload))
            check(f"A {label} hidden keys absent", "CustomerId" not in keys_of(payload), keys_of(payload))
        lines_prog = write_program(work, "lines-total.madql", "SELECT SUM(AmountCents) AS LineTotal FROM sales.InvoiceRows;\n")
        _, lines = run_json("A physical invoice lines total", mad, ["run", str(lines_prog), "--bindings", str(bind_a), "--json"], work)
        check("A physical lines total 5000 cents", rows_of(lines) == [("5000",)], rows_of(lines))
        _, fan = run_json("A fan-out aggregate", mad, ["run", "fanout.madql", "--bindings", str(bind_a), "--json"], work)
        check("A duplicate-price variation defeats SUM(DISTINCT): joined 4000 vs DISTINCT 1000",
              rows_of(fan) == [("4000", "1000")], rows_of(fan))
        fan_lines = write_program(work, "fan-lines.madql", "SELECT SUM(AmountCents) AS LineTotal FROM sales.FanRows;\n")
        _, fan_lines_payload = run_json("A fan line grain", mad, ["run", str(fan_lines), "--bindings", str(bind_a), "--json"], work)
        check("A line-grain fan total 2000", rows_of(fan_lines_payload) == [("2000",)], rows_of(fan_lines_payload))

        # --- Acceptance A: ON vs WHERE and NULL ---
        on_prog = write_program(work, "a1-on-good.madql", PROGRAMS["a1"].replace(
            "ON c.CustomerId = v.CustomerId", "ON c.CustomerId = v.CustomerId AND v.Review = 'Good'"))
        _, on = run_json("A ON filter", mad, ["run", str(on_prog), "--bindings", str(bind_a), "--json"], work)
        check("A ON-side filter keeps unmatched left rows (five rows including 102/103)",
              rows_of(on) == [A_ROWS[0], A_ROWS[2], A_ROWS[4], A_ROWS[5], A_ROWS[6]], rows_of(on))
        where_prog = write_program(work, "a1-where-good.madql", PROGRAMS["a1"].replace(
            "LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId\nORDER BY",
            "LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId\nWHERE v.Review = 'Good'\nORDER BY"))
        _, where = run_json("A WHERE filter", mad, ["run", str(where_prog), "--bindings", str(bind_a), "--json"], work)
        check("A WHERE filter removes unmatched rows (three rows 101/104)",
              rows_of(where) == [A_ROWS[0], A_ROWS[2], A_ROWS[6]], rows_of(where))
        null_prog = write_program(work, "a1-where-null.madql", PROGRAMS["a1"].replace(
            "LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId\nORDER BY",
            "LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId\nWHERE v.ReviewId IS NULL\nORDER BY"))
        _, nulls = run_json("A WHERE NULL", mad, ["run", str(null_prog), "--bindings", str(bind_a), "--json"], work)
        check("A WHERE v.ReviewId IS NULL selects 102 and 103",
              rows_of(nulls) == [A_ROWS[4], A_ROWS[5]], rows_of(nulls))

        # --- Acceptance A: name resolution and scopes ---
        unaliased = write_program(work, "a-unaliased.madql",
            "SELECT sales.InvoiceHeader.InvoiceId AS InvoiceId, sales.InvoiceRows.LineNo AS LineNo, sales.InvoiceRows.Product AS Product "
            "FROM sales.InvoiceHeader INNER JOIN sales.InvoiceRows ON sales.InvoiceHeader.InvoiceId = sales.InvoiceRows.InvoiceId "
            "ORDER BY sales.InvoiceHeader.InvoiceId, sales.InvoiceRows.LineNo;\n")
        _, un = run_json("A unaliased source.table.column", mad, ["run", str(unaliased), "--bindings", str(bind_a), "--json"], work)
        check("A unaliased source.table.column paths resolve",
              rows_of(un) == [(101, 1, "Pen"), (101, 2, "Pad"), (102, 1, "Ink"), (103, 1, "Clip"), (104, 1, "Box")], rows_of(un))
        no_as = write_program(work, "a-no-as.madql",
            "SELECT h.InvoiceId AS InvoiceId, r.Product AS Product FROM sales.InvoiceHeader h "
            "INNER JOIN sales.InvoiceRows r ON h.InvoiceId = r.InvoiceId WHERE h.InvoiceId = 102;\n")
        _, alias_rows = run_json("A aliases without AS", mad, ["run", str(no_as), "--bindings", str(bind_a), "--json"], work)
        check("A aliases without AS resolve", rows_of(alias_rows) == [(102, "Ink")], rows_of(alias_rows))
        quoted = write_program(work, "a-quoted.madql",
            "SELECT h.\"InvoiceId\" AS \"Invoice Id\", r.\"Product\" AS \"Product Name\" FROM sales.\"InvoiceHeader\" AS \"h\" "
            "INNER JOIN sales.\"InvoiceRows\" AS \"r\" ON \"h\".\"InvoiceId\" = \"r\".\"InvoiceId\" WHERE \"h\".\"InvoiceId\" = 104;\n")
        _, quoted_rows = run_json("A quoted identifiers", mad, ["run", str(quoted), "--bindings", str(bind_a), "--json"], work)
        check("A quoted identifiers and output names resolve",
              keys_of(quoted_rows) == ["Invoice Id", "Product Name"] and rows_of(quoted_rows) == [(104, "Box")],
              (keys_of(quoted_rows), rows_of(quoted_rows)))
        ambiguous = write_program(work, "a-ambiguous.madql",
            "SELECT CustomerId AS id FROM sales.InvoiceHeader AS h LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId;\n")
        _, amb = run_json("A ambiguous bare column refused", mad, ["run", str(ambiguous), "--bindings", str(bind_a), "--json"], work, expect_exit=None)
        check("A ambiguous bare CustomerId is E_FIELD ambiguous_field",
              amb.get("error", {}).get("code") == "E_FIELD" and amb.get("error", {}).get("reason") == "ambiguous_field"
              and "CustomerId" in amb.get("error", {}).get("message", ""), amb)
        bad_scope = write_program(work, "a-bad-scope.madql", "SELECT x.InvoiceId AS InvoiceId FROM sales.InvoiceHeader AS h;\n")
        _, scope_err = run_json("A wrong scope refused", mad, ["run", str(bad_scope), "--bindings", str(bind_a), "--json"], work, expect_exit=None)
        check("A deliberately incorrect scope is refused",
              scope_err.get("ok") is False and scope_err.get("error", {}).get("code") in ("E_FIELD", "E_REFERENCE"), scope_err)
        self_join = write_program(work, "a-self-join.madql",
            "SELECT a.InvoiceId AS left_id, b.InvoiceId AS right_id FROM sales.InvoiceHeader AS a "
            "INNER JOIN sales.InvoiceHeader AS b ON a.InvoiceId = b.InvoiceId + 1 WHERE a.InvoiceId <= 103 ORDER BY a.InvoiceId;\n")
        _, selfjoin = run_json("A self-join aliases", mad, ["run", str(self_join), "--bindings", str(bind_a), "--json"], work)
        check("A self-join aliases resolve per scope", rows_of(selfjoin) == [(102, 101), (103, 102)], rows_of(selfjoin))

        # --- Plan hidden keys ---
        _, plan = run_json("A direct plan", mad, ["plan", "a1.madql", "--bindings", str(bind_a), "--json"], work)
        return_outputs = []
        internal_keys = set()
        leaked = []
        for stage in plan.get("stages", []):
            if stage.get("kind") == "return":
                return_outputs = stage.get("outputs")
            for col in stage.get("internalColumns") or []:
                internal_keys.add(col.get("key"))
            if stage.get("kind") not in ("synthetic-scan", "source-read"):
                for key in stage.get("outputs") or []:
                    if key not in ["InvoiceId", "LineNo", "Product", "AmountCents", "Email", "ReviewId", "Review"]:
                        leaked.append((stage.get("nodeID"), key))
        check("A direct plan exposes only public outputs and keeps hidden keys internal",
              plan.get("ok") is True and return_outputs ==
              ["InvoiceId", "LineNo", "Product", "AmountCents", "Email", "ReviewId", "Review"]
              and not leaked and "CustomerId" in internal_keys,
              {"outputs": return_outputs, "internal": sorted(str(k) for k in internal_keys), "leaked": leaked})

        # --- Negative controls for deterministic generation/retention oracles ---
        check("Negative control: missing, empty or placeholder generation tokens are rejected",
              not any(valid_generation_token(v) for v in (None, "", "   ", 0, "None", "null", "short"))
              and valid_generation_token("12345678-ABCD-4ABC-8ABC-1234567890AB"))
        sentinel_probe = b"sentinel\n"
        original_probe = b"original\n"
        check("Negative control: pinned export verdict rejects substitution or sentinel loss",
              pinned_retention_verdict(0, None, original_probe, original_probe, sentinel_probe)
              and pinned_retention_verdict(1, "E_GENERATION", sentinel_probe, original_probe, sentinel_probe)
              and not pinned_retention_verdict(0, None, b"Updated\n", original_probe, sentinel_probe)
              and not pinned_retention_verdict(0, None, sentinel_probe, original_probe, sentinel_probe)
              and not pinned_retention_verdict(1, "E_GENERATION", original_probe, original_probe, sentinel_probe)
              and not pinned_retention_verdict(1, "E_SOURCE", sentinel_probe, original_probe, sentinel_probe))
        check("Negative control: retry publication verdict rejects missing tokens and missing publication",
              retry_publication_verdict(True, "12345678-AAAA", True, True, "12345678-BBBB")
              and not retry_publication_verdict(True, None, True, True, "12345678-BBBB")
              and not retry_publication_verdict(True, "12345678-AAAA", True, True, None)
              and not retry_publication_verdict(True, "12345678-AAAA", True, False, "12345678-BBBB")
              and not retry_publication_verdict(True, "12345678-AAAA", True, True, "12345678-AAAA"))

        # --- Acceptance A document lifecycle and pinned export ---
        run_json("A document save", mad, ["madql", "save", "a1.madql", "--bindings", str(bind_a), "--live",
                                          "--out", "a1.mad", "--json"], work)
        run_json("A document validate", mad, ["validate", "a1.mad", "--json"], work)
        _, refresh1 = run_json("A document refresh 1", mad, ["refresh", "a1.mad", "--json"], work)
        gen1 = (refresh1.get("available") or {}).get("generation")
        check("A document refreshed generation token",
              refresh1.get("ok") is True and refresh1.get("published") is True
              and valid_generation_token(gen1), refresh1)
        _, res1 = run_json("A document result 1", mad, ["result", "a1.mad", "--json"], work)
        check("A document result matches standalone rows and columns",
              rows_of(res1) == A_ROWS and keys_of(res1) ==
              ["InvoiceId", "LineNo", "Product", "AmountCents", "Email", "ReviewId", "Review"],
              (keys_of(res1), rows_of(res1)))
        run_json("A document emit", mad, ["madql", "emit", "a1.mad", "--out", "a1.emitted.madql", "--json"], work)
        emitted = (work / "a1.emitted.madql").read_text(encoding="utf-8")
        run_json("A document apply no-op", mad, ["madql", "apply", "a1.emitted.madql", "--against", "a1.mad",
                                                 "--out", "a1-applied.mad", "--json"], work)
        run_json("A document emit applied", mad, ["madql", "emit", "a1-applied.mad", "--out", "a1.applied.madql", "--json"], work)
        emitted2 = (work / "a1.applied.madql").read_text(encoding="utf-8")
        check("A canonical emit is stable through apply/re-emit", emitted == emitted2, emitted[:300] + " != " + emitted2[:300])

        pinned = work / "a1-pinned.csv"
        run_json("A pinned export", mad, ["export", "a1.mad", "--format", "csv", "--generation", gen1,
                                          "--out", str(pinned), "--json"], work)
        pinned_text = pinned.read_text(encoding="utf-8") if pinned.exists() else ""
        pinned_bytes_before = pinned.read_bytes() if pinned.exists() else None
        pinned_hash_before = hashlib.sha256(pinned_bytes_before).hexdigest() if pinned_bytes_before is not None else None
        check("A pinned CSV has Again before source change",
              pinned_bytes_before is not None and "Again" in pinned_text
              and "one@example.test" in pinned_text and "two@example.test" in pinned_text, pinned_text[:400])
        original_doc_hash = hashlib.sha256((work / "a1.mad").read_bytes()).hexdigest()
        connection = sqlite3.connect(str(fixtures["web"]))
        try:
            connection.execute("UPDATE Reviews SET Review = 'Updated' WHERE ReviewId = 12")
            connection.commit()
        finally:
            connection.close()
        try:
            _, refresh2 = run_json("A document refresh 2", mad, ["refresh", "a1.mad", "--json"], work)
            gen2 = (refresh2.get("available") or {}).get("generation")
            check("A refresh after review change publishes a new generation",
                  refresh2.get("ok") is True and refresh2.get("published") is True
                  and valid_generation_token(gen1) and valid_generation_token(gen2) and gen2 != gen1, refresh2)
            _, res2 = run_json("A document result 2", mad, ["result", "a1.mad", "--json", "--generation", gen2], work)
            flat2 = [str(cell) for row in res2.get("rows", []) for cell in row]
            check("A refreshed rows reflect Updated and not Again",
                  any("Updated" in v for v in flat2) and not any(v == "Again" for v in flat2), res2.get("rows"))
            pinned2 = work / "a1-pinned-old.csv"
            sentinel_bytes = b"preexisting pinned destination sentinel - must survive refusal\n"
            pinned2.write_bytes(sentinel_bytes)
            retained_proc, retained = run_json("A retained pinned export", mad, ["export", "a1.mad", "--format", "csv",
                                                                                  "--generation", gen1, "--out", str(pinned2), "--json"],
                                               work, expect_exit=None)
            pinned2_bytes = pinned2.read_bytes() if pinned2.exists() else None
            retained_verdict = pinned_retention_verdict(
                retained_proc.returncode, retained.get("error", {}).get("code"),
                pinned2_bytes, pinned_bytes_before, sentinel_bytes)
            check("A retained pinned export reproduces original bytes or refuses E_GENERATION preserving sentinel",
                  retained_verdict,
                  {"rc": retained_proc.returncode, "stdout": retained_proc.stdout[:300],
                   "destination": (pinned2_bytes or b"")[:200], "error": retained.get("error")})
            pinned_after_bytes = pinned.read_bytes() if pinned.exists() else None
            pinned_after_hash = hashlib.sha256(pinned_after_bytes).hexdigest() if pinned_after_bytes is not None else None
            check("The earlier exported pinned file is byte- and SHA-256-unchanged by the refresh",
                  pinned_after_bytes is not None and pinned_after_bytes == pinned_bytes_before
                  and pinned_after_hash == pinned_hash_before,
                  {"before": pinned_hash_before, "after": pinned_after_hash})
        finally:
            connection = sqlite3.connect(str(fixtures["web"]))
            try:
                connection.execute("UPDATE Reviews SET Review = 'Again' WHERE ReviewId = 12")
                connection.commit()
            finally:
                connection.close()

        _, apply_edit = run_json("A document apply compatible rename/predicate",
                                 mad, ["madql", "apply", "a1-edited.madql", "--against", "a1.mad", "--out", "a1-edited.mad", "--json"], work)
        run_json("A edited document validate", mad, ["validate", "a1-edited.mad", "--json"], work)
        run_json("A edited document refresh", mad, ["refresh", "a1-edited.mad", "--json"], work)
        _, edited_res = run_json("A edited document result", mad, ["result", "a1-edited.mad", "--json"], work)
        check("A compatible edit applies new alias names and predicate while layout remains valid",
              keys_of(edited_res) == ["InvoiceNo", "LineNo", "Product", "AmountCents", "Email", "ReviewId", "Comment"]
              and len(rows_of(edited_res)) == 3, (keys_of(edited_res), rows_of(edited_res)))
        run_json("A edited document layout emit", mad, ["layout", "emit", "a1-edited.mad", "--out", "a1-edited.layout.json", "--json"], work)
        run_json("A edited document layout check", mad, ["layout", "check", "a1-edited.layout.json", "--against", "a1-edited.mad", "--json"], work)
        before_bytes = (work / "a1.mad").read_bytes()
        dest = work / "a1-removed.mad"
        if dest.exists():
            dest.unlink()
        _, removal = run_json("A refused layout-referenced removal", mad,
                              ["madql", "apply", "a1-remove.madql", "--against", "a1.mad", "--out", str(dest), "--json"],
                              work, expect_exit=None)
        check("A removing a layout-referenced output is refused with element reason",
              removal.get("ok") is False and removal.get("error", {}).get("code") == "E_UNREPRESENTABLE"
              and removal.get("error", {}).get("reason") == "removed_field_referenced"
              and not dest.exists() and (work / "a1.mad").read_bytes() == before_bytes,
              {"removal": removal, "destExists": dest.exists()})

        # --- Acceptance B ---
        _, bgroup = run_json("B grouped UNION ALL", mad, ["run", "b-group.madql", "--bindings", str(bind_b), "--json"], work)
        check("B grouped North/South/West counts and exact cents",
              rows_of(bgroup) == [("North", 3, 2, "3000"), ("South", 3, 2, "1500"), ("West", 3, 3, "1750")],
              rows_of(bgroup))
        check("B grouped output types",
              [(c["key"], c["type"]) for c in bgroup.get("columns", [])] ==
              [("Region", "String"), ("InvoiceCount", "Integer"), ("PricedCount", "Integer"), ("TotalCents", "Number")],
              bgroup.get("columns"))
        _, bunion = run_json("B UNION distinct", mad, ["run", "b-union.madql", "--bindings", str(bind_b), "--json"], work)
        check("B UNION distinct six rows and 3250 cents",
              rows_of(bunion) == [(1, 1000), (2, 2000), (3, None), (4, 500), (5, 0), (6, -250)]
              and sum(r[1] for r in rows_of(bunion) if r[1] is not None) == 3250, rows_of(bunion))
        _, ball = run_json("B UNION ALL", mad, ["run", "b-union-all.madql", "--bindings", str(bind_b), "--json"], work)
        check("B UNION ALL nine rows and 6250 cents",
              len(rows_of(ball)) == 9 and sum(r[1] for r in rows_of(ball) if r[1] is not None) == 6250,
              rows_of(ball))
        for label, expected in (("b-intersect", [(1, 1000), (3, None)]), ("b-except", [(2, 2000)]),
                                ("b-prec-unparen", [(1,), (2,)]), ("b-prec-paren", [(2,),])):
            _, payload = run_json(f"B {label}", mad, ["run", f"{label}.madql", "--bindings", str(bind_b), "--json"], work)
            check(f"B {label} expected rows", rows_of(payload) == expected, rows_of(payload))
        _, arity = run_json("B unequal arity", mad, ["run", "b-arity.madql", "--bindings", str(bind_b), "--json"],
                            work, expect_exit=None)
        check("B unequal arity refused E_TYPE incompatible_column_count",
              arity.get("error", {}).get("code") == "E_TYPE" and arity.get("error", {}).get("reason") == "incompatible_column_count",
              arity)
        _, kinds = run_json("B incompatible kinds", mad, ["run", "b-kinds.madql", "--bindings", str(bind_b), "--json"],
                            work, expect_exit=None)
        check("B incompatible kinds refused E_TYPE incompatible_types",
              kinds.get("error", {}).get("code") == "E_TYPE" and kinds.get("error", {}).get("reason") == "incompatible_types",
              kinds)
        _, dec = run_json("B mixed decimal scales", mad, ["run", "b-decimal-union-all.madql", "--bindings", str(bind_nw), "--json"], work)
        check("B mixed decimal scales reconcile to scale 8",
              rows_of(dec) == [("N", "1.50000000"), ("N", "2.25000000"), ("N", None),
                               ("W", "0.00000000"), ("W", "1.50000000"), ("W", None)], rows_of(dec))
        _, decd = run_json("B decimal UNION distinct", mad, ["run", "b-decimal-distinct.madql", "--bindings", str(bind_nw), "--json"], work)
        check("B decimal UNION deduplicates by value and NULL equality",
              rows_of(decd) == [("0.00000000",), ("1.50000000",), ("2.25000000",), (None,)], rows_of(decd))
        _, decs = run_json("B decimal SUM", mad, ["run", "b-decimal-sum.madql", "--bindings", str(bind_nw), "--json"], work)
        check("B decimal SUM exact across providers",
              rows_of(decs) == [("North", "3.75000000"), ("West", "1.50000000")], rows_of(decs))
        _, tall = run_json("B text UNION ALL", mad, ["run", "b-text-union-all.madql", "--bindings", str(bind_nw), "--json"], work)
        got_all = sorted((v is None, v or "") for (v,) in rows_of(tall))
        check("B text UNION ALL keeps NULL, empty, case-distinct text",
              got_all == sorted([(True, ""), (True, ""), (False, ""), (False, ""), (False, "A"), (False, "a")]),
              rows_of(tall))
        _, tdist = run_json("B text UNION distinct", mad, ["run", "b-text-distinct.madql", "--bindings", str(bind_nw), "--json"], work)
        got_dist = sorted((v is None, v or "") for (v,) in rows_of(tdist))
        check("B text UNION deduplicates NULL/empty separately and keeps binary case",
              got_dist == sorted([(True, ""), (False, ""), (False, "A"), (False, "a")]), rows_of(tdist))
        _, first = run_json("B first-arm alias", mad, ["run", "b-first-alias.madql", "--bindings", str(bind_b), "--json"], work)
        check("B first-arm alias names columns and retains six rows",
              keys_of(first) == ["first_name", "first_amount"] and len(rows_of(first)) == 6,
              (keys_of(first), rows_of(first)))
        _, badalias = run_json("B bad final alias", mad, ["run", "b-bad-final-alias.madql", "--bindings", str(bind_b), "--json"],
                               work, expect_exit=None)
        check("B final ORDER BY refuses arm-only alias E_FIELD",
              badalias.get("error", {}).get("code") == "E_FIELD", badalias)
        _, dup = run_json("B duplicate arm", mad, ["run", "b-duplicate-arm.madql", "--bindings", str(bind_b), "--json"], work)
        check("B duplicate rows inside one arm preserved", rows_of(dup) == [(1,), (1,)], rows_of(dup))
        _, empty = run_json("B empty arm", mad, ["run", "b-empty-arm.madql", "--bindings", str(bind_b), "--json"], work)
        check("B empty arm contributes nothing", rows_of(empty) == [(1,), (4,)], rows_of(empty))
        _, nested = run_json("B nested compound", mad, ["run", "b-nested.madql", "--bindings", str(bind_b), "--json"], work)
        check("B nested/WITH compound returns 1,2,4", rows_of(nested) == [(1,), (2,), (4,)], rows_of(nested))

        # B compound documents (root and nested forms).
        run_json("B root compound save", mad, ["madql", "save", "b-union-all.madql", "--bindings", str(bind_b), "--live",
                                               "--out", "b-union-all.mad", "--json"], work)
        run_json("B root compound refresh", mad, ["refresh", "b-union-all.mad", "--json"], work)
        _, bdoc = run_json("B root compound result", mad, ["result", "b-union-all.mad", "--json"], work)
        expected_union_all = [(1, 1000), (1, 1000), (2, 2000), (2, 2000),
                              (3, None), (3, None), (4, 500), (5, 0), (6, -250)]
        check("B compound document rows equal standalone",
              rows_of(bdoc) == expected_union_all and rows_of(bdoc) == rows_of(ball), rows_of(bdoc))
        run_json("B root compound emit", mad, ["madql", "emit", "b-union-all.mad", "--out", "b-union-all.emitted.madql", "--json"], work)
        emitted = (work / "b-union-all.emitted.madql").read_text(encoding="utf-8")
        check("B compound canonical text keeps UNION ALL", "UNION ALL" in emitted and emitted.strip().endswith(";"), emitted)
        run_json("B compound apply no-op", mad, ["madql", "apply", "b-union-all.emitted.madql", "--against",
                                                 "b-union-all.mad", "--out", "b-union-all-applied.mad", "--json"], work)
        run_json("B compound applied emit", mad, ["madql", "emit", "b-union-all-applied.mad", "--out", "b-union-all.applied.madql", "--json"], work)
        applied_text = (work / "b-union-all.applied.madql").read_text(encoding="utf-8")
        check("B compound emit stable through apply",
              bool(emitted.strip()) and emitted == applied_text)
        run_json("B derived compound save", mad, ["madql", "save", "b-derived.madql", "--bindings", str(bind_b), "--live",
                                                  "--out", "b-derived.mad", "--json"], work)
        run_json("B derived compound refresh", mad, ["refresh", "b-derived.mad", "--json"], work)
        _, bderived = run_json("B derived compound result", mad, ["result", "b-derived.mad", "--json"], work)
        check("B derived compound document rows",
              rows_of(bderived) == [(1, "1000"), (2, "2000"), (3, None)], rows_of(bderived))
        run_json("B WITH compound save", mad, ["madql", "save", "b-with.madql", "--bindings", str(bind_b), "--live",
                                               "--out", "b-with.mad", "--json"], work)
        run_json("B WITH compound refresh", mad, ["refresh", "b-with.mad", "--json"], work)
        _, bwith = run_json("B WITH compound result", mad, ["result", "b-with.mad", "--json"], work)
        check("B WITH compound document rows", rows_of(bwith) == [(1,), (2,), (3,)], rows_of(bwith))

        # --- Failure containment on run and document refresh ---
        _, fail_run = run_json("B final-arm failure", mad, ["run", "b-group.madql", "--bindings", str(bind_fail), "--json"],
                               work, expect_exit=None)
        check("B final-arm failure fails whole query with no partial rows",
              fail_run.get("ok") is False and fail_run.get("error", {}).get("code") == "E_SOURCE"
              and not fail_run.get("rows"), fail_run)
        # A saved compound document whose source disappears keeps its prior generation and retries.
        doc_b = work / "b-durable.mad"
        run_json("B durable save", mad, ["madql", "save", "b-group.madql", "--bindings", str(bind_b), "--live",
                                         "--out", str(doc_b.name), "--json"], work)
        _, b_ref1 = run_json("B durable refresh 1", mad, ["refresh", doc_b.name, "--json"], work)
        b_gen1 = (b_ref1.get("available") or {}).get("generation")
        check("B durable refresh 1 publishes a valid generation token",
              b_ref1.get("ok") is True and b_ref1.get("published") is True
              and valid_generation_token(b_gen1), b_ref1)
        b_before_proc, b_before_payload = run_json("B durable result before failure", mad,
                                                   ["result", doc_b.name, "--json", "--generation", b_gen1], work)
        expected_grouped = [("North", 3, 2, "3000"), ("South", 3, 2, "1500"), ("West", 3, 3, "1750")]
        check("B durable prior result has exact grouped rows and generation",
              rows_of(b_before_payload) == expected_grouped
              and b_before_payload.get("generation") == b_gen1, b_before_payload)
        doc_b_bytes_before = doc_b.read_bytes()
        hash_before_fail = hashlib.sha256(doc_b_bytes_before).hexdigest()
        west = work / "west.sqlite"
        hidden = work / "west.hidden"
        west.rename(hidden)
        try:
            _, b_ref_fail = run_json("B durable refresh failure", mad, ["refresh", doc_b.name, "--json"], work, expect_exit=None)
            available_fail_gen = (b_ref_fail.get("available") or {}).get("generation")
            check("B failed refresh reports failure, publishes nothing and never substitutes a new token",
                  b_ref_fail.get("ok") is False and b_ref_fail.get("published") is False
                  and (available_fail_gen is None or available_fail_gen == b_gen1), b_ref_fail)
            still_proc, still = run_json("B vanished source result", mad, ["result", doc_b.name, "--json", "--generation", b_gen1], work, expect_exit=None)
            check("B prior published result remains readable with exact rows, generation and bytes after failed refresh",
                  still.get("ok") is True and rows_of(still) == expected_grouped
                  and still.get("generation") == b_gen1
                  and still_proc.stdout == b_before_proc.stdout, still)
            check("B failed refresh leaves document bytes byte-identical and SHA-256 unchanged",
                  doc_b.read_bytes() == doc_b_bytes_before
                  and hashlib.sha256(doc_b.read_bytes()).hexdigest() == hash_before_fail)
        finally:
            empty = work / "west.sqlite"
            if empty.exists():
                empty.unlink()
            hidden.rename(west)
        _, b_retry = run_json("B durable retry", mad, ["refresh", doc_b.name, "--json"], work)
        b_gen2 = (b_retry.get("available") or {}).get("generation")
        check("B successful retry publishes a new valid generation token",
              retry_publication_verdict(b_ref1.get("published"), b_gen1,
                                        b_retry.get("ok"), b_retry.get("published"), b_gen2), b_retry)
        _, b_retry_res = run_json("B durable retry result", mad,
                                  ["result", doc_b.name, "--json", "--generation", b_gen2], work)
        check("B retry result restores exact grouped rows and new generation",
              rows_of(b_retry_res) == expected_grouped and b_retry_res.get("generation") == b_gen2,
              b_retry_res)

        # --- Acceptance C1 and typed parameter ---
        _, c0 = run_json("C1 minimumProfit=0", mad, ["run", "c1.madql", "--bindings", str(bind_c1), "--json",
                                                     "--param", "minimumProfit=0"], work)
        check("C1 with minimumProfit=0 returns customers 1 and 2",
              rows_of(c0) == [(1, "900", "Profit"), (2, "0", "Even")], rows_of(c0))
        _, call = run_json("C1 all customers", mad, ["run", "c1.madql", "--bindings", str(bind_c1), "--json",
                                                     "--param", "minimumProfit=-1000"], work)
        check("C1 all customers return 900/0/-100 totaling 800 cents",
              rows_of(call) == [(1, "900", "Profit"), (2, "0", "Even"), (3, "-100", "Loss")]
              and sum(int(r[1]) for r in rows_of(call)) == 800, rows_of(call))
        _, c1p = run_json("C1 minimumProfit=1", mad, ["run", "c1.madql", "--bindings", str(bind_c1), "--json",
                                                      "--param", "minimumProfit=1"], work)
        check("C1 with minimumProfit=1 returns customer 1 only", rows_of(c1p) == [(1, "900", "Profit")], rows_of(c1p))
        _, c1missing = run_json("C1 missing parameter", mad, ["run", "c1.madql", "--bindings", str(bind_c1), "--json"],
                                work, expect_exit=None)
        check("C1 missing parameter refused E_BINDING missing_parameter",
              c1missing.get("error", {}).get("code") == "E_BINDING" and c1missing.get("error", {}).get("reason") == "missing_parameter",
              c1missing)
        _, c1dup = run_json("C1 duplicate parameter", mad, ["run", "c1.madql", "--bindings", str(bind_c1), "--json",
                                                            "--param", "minimumProfit=0", "--param", "minimumProfit=1"],
                            work, expect_exit=None)
        check("C1 duplicate parameter refused E_BINDING duplicate_parameter",
              c1dup.get("error", {}).get("code") == "E_BINDING" and c1dup.get("error", {}).get("reason") == "duplicate_parameter",
              c1dup)

        # --- Expression, CAST, scalar text, aggregates and diagnostics ---
        _, expr = run_json("Expressions succeed", mad, ["run", "expressions.madql", "--bindings", str(bind_nw), "--json"], work)
        expected_expr = [
            5, "2", "-2", "2.350", "-2.350", "3.0", "-3.0", 130, 12, "12.5",
            True, "2026-01-02", "2026-01-02T03:04:05", "ABCé", "abcÉ", "x", 3, "😀b",
            "😀bc", "", None, 5, None, 1, -1, 1, 11, "7.000000", "7.000000",
            "99999999999999999999999999999999999999",
            "0.00000000000000000000000000000000000001",
        ]
        check("Expression matrix values match the contract", rows_of(expr) == [tuple(expected_expr)], rows_of(expr))
        for label, query, expected_code in [
            ("ABS min integer", "SELECT ABS(-9223372036854775808) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("integer overflow", "SELECT 9223372036854775807 + 1 AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("division by zero", "SELECT 7 / 0 AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("remainder by zero", "SELECT 7 % 0 AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("lossy decimal cast", "SELECT CAST(12.5 AS INTEGER) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("partial numeric parse", "SELECT CAST('12x' AS INTEGER) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("invalid date", "SELECT CAST('2026-02-30' AS DATE) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("non-boolean int cast", "SELECT CAST(2 AS BOOLEAN) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("precision overflow cast", "SELECT CAST('12.34' AS DECIMAL(3,2)) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("lossy decimal scale cast", "SELECT CAST('1.25' AS DECIMAL(10,1)) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_UNREPRESENTABLE"),
            ("SUBSTRING zero start", "SELECT SUBSTRING('abc', 0, 1) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_TYPE"),
            ("SUBSTRING negative length", "SELECT SUBSTRING('abc', 1, -1) AS x FROM north.Invoices WHERE InvoiceId = 1;", "E_TYPE"),
        ]:
            prog = write_program(work, "expr-fail.madql", query + "\n")
            _, failed = run_json(label, mad, ["run", str(prog), "--bindings", str(bind_nw), "--json"], work, expect_exit=None)
            check(f"Diagnostic: {label} -> {expected_code}", failed.get("error", {}).get("code") == expected_code, failed)
        _, minrem = run_json("Minimum integer remainder", mad, ["run", "min-remainder.madql", "--bindings", str(bind_nw), "--json"], work)
        check("Minimum integer remainder is 0 and sign follows truncation", rows_of(minrem) == [(0, -1)], rows_of(minrem))
        _, emptyagg = run_json("Empty aggregates", mad, ["run", "aggregates-empty.madql", "--bindings", str(bind_nw), "--json"], work)
        check("Empty aggregates: COUNT 0 and others NULL",
              rows_of(emptyagg) == [(0, 0, None, None, None, None)], rows_of(emptyagg))
        _, nullagg = run_json("All-NULL aggregates", mad, ["run", "aggregates-null.madql", "--bindings", str(bind_b), "--json"], work)
        check("All-NULL group: COUNT(*) 1, COUNT(col) 0, SUM NULL",
              rows_of(nullagg) == [(1, 0, None)], rows_of(nullagg))
        _, distagg = run_json("DISTINCT aggregates", mad, ["run", "aggregates-distinct.madql", "--bindings", str(bind_nw), "--json"], work)
        check("DISTINCT aggregates compare numeric values and skip NULL",
              rows_of(distagg) == [("10.00", 1)], rows_of(distagg))
        _, textdata = run_json("Text scalar data", mad, ["run", "text-data.madql", "--bindings", str(bind_c1), "--json"], work)
        td_rows = rows_of(textdata)
        check("LENGTH counts scalar values including embedded NUL, TRIM keeps tab, precomposed scalar length one",
              len(td_rows) == 3 and td_rows[0][1] == 3 and td_rows[1][1] == 5 and td_rows[1][4] == "tab\t"
              and td_rows[2][1] == 1, td_rows)
        _, parity = run_json("Parameter parity", mad, ["run", "param-parity.madql", "--bindings", str(bind_a), "--json",
                                                       "--param", "invoice=102"], work)
        _, literal = run_json("Literal parity", mad, ["run", "literal-parity.madql", "--bindings", str(bind_a), "--json"], work)
        check("Parameter and literal parity",
              rows_of(parity) == [(102, "Ink")] and rows_of(parity) == rows_of(literal), (rows_of(parity), rows_of(literal)))

        _, logic = run_json("Three-valued logic", mad, ["run", "logic.madql", "--bindings", str(bind_nw), "--json"], work)
        check("FALSE AND UNKNOWN, TRUE OR UNKNOWN, NOT UNKNOWN preserve three-valued logic",
              rows_of(logic) == [("F", "T", "F", "F", "F")], rows_of(logic))
        _, marks = run_json("Combining marks and ASCII folding", mad, ["run", "unicode-marks.madql", "--bindings", str(bind_nw), "--json"], work)
        check("Unicode combining marks count as scalars, case folding is ASCII-only, and quotes escape",
              rows_of(marks) == [(2, 1, "\u0301", "A\u00dfZ", "a\u00c9z", "it's")], rows_of(marks))

        # --- Budgets at and one over ---
        _, at_budget = run_json("Row budget at exact count", mad, ["run", "b-union-all.madql", "--bindings", str(bind_b),
                                                                    "--json", "--max-rows", "9"], work)
        check("Row budget at nine allows the compound result", len(rows_of(at_budget)) == 9, rows_of(at_budget))
        _, over_budget = run_json("Row budget one over", mad, ["run", "b-union-all.madql", "--bindings", str(bind_b),
                                                               "--json", "--max-rows", "8"], work, expect_exit=None)
        check("Row budget one under refuses E_LIMIT",
              over_budget.get("error", {}).get("code") == "E_LIMIT", over_budget)
        _, temp_budget = run_json("Temporary workspace budget", mad, ["run", "b-union-all.madql", "--bindings", str(bind_b),
                                                                       "--json", "--max-temp-bytes", "1"], work, expect_exit=None)
        check("Workspace budget refusal is E_LIMIT", temp_budget.get("error", {}).get("code") == "E_LIMIT", temp_budget)

        # --- Old reader refusal is checked out-of-band by the evidence runner ---
        old_reader = os.environ.get("MAD_STAGE3D_OLD_READER")
        extended_doc = work / "b-union-all.mad"
        baseline_doc = work / "a1-edited.mad"
        if old_reader:
            extended_hash = hashlib.sha256(extended_doc.read_bytes()).hexdigest()
            proc = subprocess.run([old_reader, "validate", str(extended_doc), "--json"],
                                  capture_output=True, text=True, timeout=120, check=False)
            check("Old reader refuses the extended compound document safely",
                  proc.returncode != 0 and "E_INPUT" in proc.stdout
                  and hashlib.sha256(extended_doc.read_bytes()).hexdigest() == extended_hash,
                  proc.stdout[:400] + proc.stderr[:300])
            baseline = subprocess.run([old_reader, "validate", str(baseline_doc), "--json"],
                                      capture_output=True, text=True, timeout=120, check=False)
            check("Old reader still opens the language-version-1 document",
                  baseline.returncode == 0 and '"valid":true' in baseline.stdout,
                  baseline.stdout[:300] + baseline.stderr[:300])
        else:
            print("skip old-reader refusal (set MAD_STAGE3D_OLD_READER to an older validated mad binary)")

        print(f"\nSTAGE3D {PASS} passed, {FAIL} failed")
        return 0 if FAIL == 0 else 1
    finally:
        if args.keep and FAIL:
            print(f"kept {work}", file=sys.stderr)
        else:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
