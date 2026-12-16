#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-madql-select-tests.sh -- Stage 3A MADQL candidate-2 checks.
#
#  Runs the built `mad` process against two independent synthetic SQLite
#  sources: parser/spans, scoped nested SELECTs, source-local child joins,
#  local LEFT OUTER JOIN composition, ordered typed results, exact decimal
#  values, NULL propagation, fan-out, canonical text, plans, refusals and the
#  offline authoring boundary.  No server or personal credential is used.
#
#  Usage:
#    CLI/Tests/run-madql-select-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-madql-select-tests.sh

set -u

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly MAD="${1:-${MAD_BIN:-${REPO_ROOT}/Mac/build/mad-cli/mad}}"
export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"

if [[ ! -x "${MAD}" ]]; then
	echo "ERROR: ${MAD} is not executable. Build it with ./Mac/build.sh --cli." >&2
	exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-madql-select.XXXXXX")"
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

run_cmd() { # name expected-status args...
	local name="$1" expected="$2"
	shift 2
	"${MAD}" "$@" >"${WORK}/${name}.out" 2>"${WORK}/${name}.err"
	local status=$?
	if [[ ${status} -eq ${expected} ]]; then
		pass "${name}"
		return 0
	fi
	fail "${name}" "exit ${status}, expected ${expected}: $(head -4 "${WORK}/${name}.err" | tr '\n' ' ')"
	return 1
}

# ----------------------------------------------------------- synthetic data ---
python3 -I - "${WORK}" <<'PY'
import json, os, sqlite3, sys
work = sys.argv[1]

def make(name, sql):
    path = os.path.join(work, name)
    db = sqlite3.connect(path)
    db.executescript(sql)
    db.commit()
    assert db.execute("pragma integrity_check").fetchone() == ("ok",)
    db.close()

make("alpha.sqlite3", """
CREATE TABLE Orders(OrderId INTEGER PRIMARY KEY, OrderCode TEXT, OrderDay TEXT, AccountId INTEGER);
CREATE TABLE Lines(OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(12,2));
CREATE TABLE "Order.Table"("total.amount" NUMERIC(10,2), "select" TEXT);
CREATE TABLE EmptyLines(OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(12,2));
CREATE TABLE Collated(Id INTEGER, Code TEXT COLLATE NOCASE, N INTEGER);
CREATE TABLE MalformedDecimal(Id INTEGER, Amount TEXT MAD_DECIMAL(18,4));
INSERT INTO Orders VALUES
 (1,'K-1','2026-02-01',100),
 (2,'K-2','2026-02-02',100),
 (3,'K-3','2026-02-03',200),
 (4,'K-4','2026-02-04',300),
 (5,'K-5','2026-02-05',400);
INSERT INTO Lines VALUES
 (1,'Bolt',1,50.00),
 (1,'Nut',2,120.00),
 (1,'Washer',1,30.00),
 (2,'Gasket',1,25.00),
 (3,'Tape',1,15.00),
 (4,'Clip',1,5.00),
 (5,'Pin',1,7.00);
INSERT INTO "Order.Table" VALUES (12.34,'quoted');
INSERT INTO Collated VALUES (1,'ABC',5),(2,'abc',0),(3,'Abc',2);
INSERT INTO MalformedDecimal VALUES (1,'not-a-number');
""")

make("beta.sqlite3", """
CREATE TABLE Accounts(AccountId INTEGER PRIMARY KEY, Email TEXT);
CREATE TABLE Notes(AccountId INTEGER, Body TEXT);
CREATE TABLE EmptyNotes(AccountId INTEGER, Body TEXT);
INSERT INTO Accounts VALUES
 (100,'north@example.invalid'),
 (200,'south@example.invalid'),
 (300,'west@example.invalid'),
 (500,'orphan@example.invalid');
INSERT INTO Notes VALUES
 (100,'note-a'),
 (100,'note-b'),
 (100,'note-c'),
 (300,NULL);
""")

make("typed.sqlite3", """
CREATE TABLE ValuesT(Id INTEGER PRIMARY KEY, I64 INTEGER, Txt TEXT, Flag INTEGER, Day TEXT);
INSERT INTO ValuesT VALUES
 (1,-9223372036854775808,'Bolt',0,'2026-02-28'),
 (2,9223372036854775807,'O''Brien \\ Ünïcode 日本語',1,'2026-02-27'),
 (3,9007199254740993,'K-1'' OR 1=1 --',1,'2026-02-26');
""")

json.dump({"alpha": {"driver": "sqlite3", "file": "alpha.sqlite3"},
           "beta": {"driver": "sqlite3", "file": "beta.sqlite3"},
           "typed": {"driver": "sqlite3", "file": "typed.sqlite3"}},
          open(os.path.join(work, "sources.json"), "w"))
PY

cat >"${WORK}/nested.madql" <<'EOF'
SELECT
    x.OrderCode,
    x.OrderDay,
    x.Item,
    x.Qty,
    x.LineTotal,
    y.Email,
    y.Body
FROM
(
    SELECT
        o.OrderCode,
        o.OrderDay,
        o.AccountId,
        l.Item,
        l.Qty,
        l.LineTotal
    FROM alpha.Orders AS o
    INNER JOIN alpha.Lines AS l
        ON o.OrderId = l.OrderId
) AS x
LEFT OUTER JOIN
(
    SELECT
        a.AccountId,
        a.Email,
        n.Body
    FROM beta.Accounts AS a
    LEFT OUTER JOIN beta.Notes AS n
        ON a.AccountId = n.AccountId
) AS y
    ON x.AccountId = y.AccountId
ORDER BY
    x.OrderCode ASC;
EOF

# The same statement with implicit aliases, JOIN, LEFT JOIN and omitted ASC.
cat >"${WORK}/nested-short.madql" <<'EOF'
SELECT x.OrderCode, x.OrderDay, x.Item, x.Qty, x.LineTotal, y.Email, y.Body
FROM (
    SELECT o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal
    FROM alpha.Orders o JOIN alpha.Lines l ON o.OrderId = l.OrderId
) x
LEFT JOIN (
    SELECT a.AccountId, a.Email, n.Body
    FROM beta.Accounts a LEFT JOIN beta.Notes n ON a.AccountId = n.AccountId
) y ON x.AccountId = y.AccountId
ORDER BY x.OrderCode;
EOF

TRACE="${WORK}/trace.tsv"
export MAD_CLI_TEST_TRACE="${TRACE}"

# ---------------------------------------------------------- parser/planner ---
run_cmd check-nested 0 check "${WORK}/nested.madql" --bindings "${WORK}/sources.json" --json
run_cmd check-alias 0 madql check "${WORK}/nested-short.madql" --bindings "${WORK}/sources.json" --json
run_cmd plan-nested 0 plan "${WORK}/nested.madql" --bindings "${WORK}/sources.json" --json
run_cmd plan-alias 0 madql plan "${WORK}/nested-short.madql" --bindings "${WORK}/sources.json" --json

python3 -I - "${WORK}" <<'PYPLAN'
import json, os, sys
work = sys.argv[1]
check = json.load(open(os.path.join(work, "check-nested.out")))
assert check["ok"] is True, check
assert "diagnostics" in check and check["diagnostics"] == []
canonical = check["canonical"]
for needle in (" AS ", "INNER JOIN", "LEFT OUTER JOIN", "ORDER BY", " ASC;", "    x.OrderCode"):
    assert needle in canonical, (needle, canonical)
assert not canonical.rstrip().endswith(";;")
plan = json.load(open(os.path.join(work, "plan-nested.out")))
assert plan["ok"] is True, plan
kinds = {stage.get("nodeName"): stage for stage in plan["stages"]}
assert any(stage["kind"] == "source-read" for stage in plan["stages"]), plan
assert any(stage["kind"] in ("local-join", "local-evaluate") for stage in plan["stages"]), plan
assert any(stage["kind"] == "return" for stage in plan["stages"]), plan
sources = {stage.get("source") for stage in plan["stages"] if stage.get("source")}
assert sources == {"alpha", "beta"}, sources
assert any("physical-field" in p for p in plan["checksPending"]), plan["checksPending"]
assert plan["warnings"], plan["warnings"]
joined = " ".join(plan["warnings"]).lower()
assert "fanout" in joined or "multiply" in joined or "uniqueness" in joined, plan["warnings"]
# Both source-local children and the local parent appear with dependencies.
assert any(stage.get("dependencies") for stage in plan["stages"]), plan["stages"]
# Offline plan/check must not open a source.
assert not os.path.exists(os.path.join(work, "trace.tsv")) or os.path.getsize(os.path.join(work, "trace.tsv")) == 0, open(os.path.join(work, "trace.tsv")).read()
# Canonical round-trip: reprint is byte-stable.
open(os.path.join(work, "canonical.madql"), "w").write(canonical)
PYPLAN

run_cmd check-canonical 0 check "${WORK}/canonical.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYROUND'
import json, os, sys
work = sys.argv[1]
first = json.load(open(os.path.join(work, "check-nested.out")))["canonical"]
second = json.load(open(os.path.join(work, "check-canonical.out")))["canonical"]
assert first == second, (first, second)
PYROUND

# --------------------------------------------------------------- execution ---
run_cmd run-nested 0 run "${WORK}/nested.madql" --bindings "${WORK}/sources.json" --json
run_cmd run-alias 0 madql run "${WORK}/nested-short.madql" --bindings "${WORK}/sources.json" --json

python3 -I - "${WORK}" <<'PYROWS'
import collections, decimal, json, os, sys
work = sys.argv[1]
result = json.load(open(os.path.join(work, "run-nested.out")))
short = json.load(open(os.path.join(work, "run-alias.out")))
assert result["ok"] is True, result
assert short["ok"] is True, short
keys = [c["key"] for c in result["columns"]]
assert keys == ["OrderCode", "OrderDay", "Item", "Qty", "LineTotal", "Email", "Body"], keys
assert keys == [c["key"] for c in short["columns"]]
assert result["rowCount"] == 15, result["rowCount"]
assert short["rowCount"] == 15
assert result["columns"] == short["columns"], (result["columns"], short["columns"])
assert result["rows"] == short["rows"], "short and explicit forms differ"
rows = result["rows"]
codes = [row[0] for row in rows]
assert codes == sorted(codes), codes
counts = collections.Counter(codes)
assert counts == collections.Counter({"K-1": 9, "K-2": 3, "K-3": 1, "K-4": 1, "K-5": 1}), counts
by_code = collections.defaultdict(list)
for row in rows: by_code[row[0]].append(row)
for row in by_code["K-1"]:
    assert row[1] == "2026-02-01" and row[5] == "north@example.invalid"
    assert isinstance(row[3], int) and row[4] in ("50.00", "120.00", "30.00"), row
    assert row[6] in ("note-a", "note-b", "note-c"), row
assert sum(decimal.Decimal(r[4]) for r in by_code["K-1"]) == decimal.Decimal("600.00")
assert sorted({(r[2], r[4]) for r in by_code["K-1"]}) == [("Bolt", "50.00"), ("Nut", "120.00"), ("Washer", "30.00")]
assert by_code["K-2"][0][5] == "north@example.invalid" and by_code["K-2"][0][6] in ("note-a", "note-b", "note-c")
assert by_code["K-3"][0][5] == "south@example.invalid" and by_code["K-3"][0][6] is None
assert by_code["K-4"][0][5] == "west@example.invalid" and by_code["K-4"][0][6] is None
assert by_code["K-5"][0][5] is None and by_code["K-5"][0][6] is None
# LineTotal is an exact decimal string at declared scale (Number column).
amount = [c for c in result["columns"] if c["key"] == "LineTotal"][0]
assert amount["type"] == "Number" and amount["encoding"] == "decimal-string", amount
# No hidden AccountId in the public projection.
assert "AccountId" not in keys
PYROWS

# Child queries materialize independently and honor their own order.
cat >"${WORK}/child-alpha.madql" <<'EOF'
SELECT
    o.OrderCode,
    o.OrderDay,
    o.AccountId,
    l.Item,
    l.Qty,
    l.LineTotal
FROM alpha.Orders AS o
INNER JOIN alpha.Lines AS l
    ON o.OrderId = l.OrderId
ORDER BY o.OrderCode ASC;
EOF
cat >"${WORK}/child-beta.madql" <<'EOF'
SELECT
    a.AccountId,
    a.Email,
    n.Body
FROM beta.Accounts AS a
LEFT OUTER JOIN beta.Notes AS n
    ON a.AccountId = n.AccountId
ORDER BY a.AccountId ASC;
EOF
cat >"${WORK}/child-empty.madql" <<'EOF'
SELECT
    a.AccountId,
    a.Email,
    e.Body
FROM beta.Accounts AS a
LEFT OUTER JOIN beta.EmptyNotes AS e
    ON a.AccountId = e.AccountId
ORDER BY a.AccountId ASC;
EOF
run_cmd run-child-alpha 0 run "${WORK}/child-alpha.madql" --bindings "${WORK}/sources.json" --json
run_cmd run-child-beta 0 run "${WORK}/child-beta.madql" --bindings "${WORK}/sources.json" --json
run_cmd run-child-empty 0 run "${WORK}/child-empty.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYCHILD'
import decimal, json, os, sys
work = sys.argv[1]
alpha = json.load(open(os.path.join(work, "run-child-alpha.out")))
beta = json.load(open(os.path.join(work, "run-child-beta.out")))
empty = json.load(open(os.path.join(work, "run-child-empty.out")))
assert alpha["rowCount"] == 7, alpha["rowCount"]
assert [c["key"] for c in alpha["columns"]] == ["OrderCode", "OrderDay", "AccountId", "Item", "Qty", "LineTotal"]
assert sum(decimal.Decimal(r[5]) for r in alpha["rows"] if r[0] == "K-1") == decimal.Decimal("200.00")
assert beta["rowCount"] == 6, beta["rowCount"]
assert [c["key"] for c in beta["columns"]] == ["AccountId", "Email", "Body"]
by_id = {}
for row in beta["rows"]: by_id.setdefault(row[0], []).append(row)
assert sorted(by_id) == [100, 200, 300, 500]
assert len(by_id[100]) == 3 and len(by_id[200]) == 1 and len(by_id[300]) == 1 and len(by_id[500]) == 1
assert by_id[200][0][1] == "south@example.invalid" and by_id[200][0][2] is None
assert by_id[300][0][1] == "west@example.invalid" and by_id[300][0][2] is None
assert by_id[500][0][1] == "orphan@example.invalid" and by_id[500][0][2] is None
assert empty["rowCount"] == 4, empty["rowCount"]
assert all(row[2] is None for row in empty["rows"]), empty["rows"]
PYCHILD

# A third nested level and a renamed alias pair.
cat >"${WORK}/level3.madql" <<'EOF'
SELECT
    z.OrderCode,
    z.Email,
    z.Body
FROM
(
    SELECT v.OrderCode, v.Email, v.Body
    FROM
    (
        SELECT s.OrderCode, w.Email, w.Body
        FROM
        (
            SELECT o.OrderCode, o.AccountId
            FROM alpha.Orders AS o
        ) AS s
        LEFT OUTER JOIN
        (
            SELECT a.AccountId, a.Email, n.Body
            FROM beta.Accounts AS a
            LEFT OUTER JOIN beta.Notes AS n
                ON a.AccountId = n.AccountId
        ) AS w
            ON s.AccountId = w.AccountId
    ) AS v
    WHERE v.Email IS NOT NULL
) AS z
ORDER BY z.OrderCode ASC;
EOF
run_cmd run-level3 0 run "${WORK}/level3.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYL3'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "run-level3.out")))
assert data["rowCount"] == 8, data["rowCount"]
assert [c["key"] for c in data["columns"]] == ["OrderCode", "Email", "Body"]
assert [r[0] for r in data["rows"]] == ["K-1"] * 3 + ["K-2"] * 3 + ["K-3"] * 1 + ["K-4"] * 1, [r[0] for r in data["rows"]]
assert data["rows"][0][2] == "note-a", data["rows"][0]
assert data["rows"][6][2] is None, data["rows"][6]
PYL3

# A plain single-source SELECT with typed WHERE, DESC and NULL placement.
cat >"${WORK}/plain.madql" <<'EOF'
SELECT o.OrderCode, o.AccountId
FROM alpha.Orders AS o
WHERE o.AccountId >= 200
ORDER BY o.AccountId DESC, o.OrderCode ASC;
EOF
run_cmd run-plain 0 run "${WORK}/plain.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYPLAIN'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "run-plain.out")))
assert data["rowCount"] == 3, data
assert data["rows"] == [["K-5", 400], ["K-4", 300], ["K-3", 200]], data["rows"]
PYPLAIN

# Quoted dotted table/field names and a quoted keyword name.
cat >"${WORK}/quoted.madql" <<'EOF'
SELECT q."total.amount" AS amount, q."select" AS label
FROM alpha."Order.Table" AS q;
EOF
run_cmd run-quoted 0 run "${WORK}/quoted.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYQUOTED'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "run-quoted.out")))
assert data["rowCount"] == 1, data
assert data["rows"][0][0] == "12.34" and data["rows"][0][1] == "quoted", data["rows"]
PYQUOTED

# Fully qualified source.table.column for an unaliased input.
cat >"${WORK}/qualified.madql" <<'EOF'
SELECT alpha.Orders.OrderCode, alpha.Orders.OrderDay
FROM alpha.Orders
ORDER BY alpha.Orders.OrderCode ASC;
EOF
run_cmd run-qualified 0 run "${WORK}/qualified.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYQUAL'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "run-qualified.out")))
assert data["rowCount"] == 5, data["rowCount"]
assert data["rows"][0] == ["K-1", "2026-02-01"], data["rows"][0]
PYQUAL

# ------------------------------------------------------- source-read evidence ---
rm -f "${TRACE}"
run_cmd run-nested-trace 0 run "${WORK}/nested.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${TRACE}" <<'PYTRACE'
import collections, sys
events = [line.rstrip("\n").split("\t") for line in open(sys.argv[1]) if line.strip()]
opens = collections.Counter(e[1] for e in events if e[0] == "source-open")
assert opens == collections.Counter({"alpha": 1, "beta": 1}), opens
PYTRACE

# ------------------------------------------------ stretch: flat join, WITH ---
cat >"${WORK}/flat.madql" <<'EOF'
SELECT o.OrderCode, l.Item, a.Email
FROM alpha.Orders AS o
INNER JOIN alpha.Lines AS l
    ON o.OrderId = l.OrderId
INNER JOIN beta.Accounts AS a
    ON o.AccountId = a.AccountId
ORDER BY o.OrderCode ASC, l.Item ASC;
EOF
run_cmd run-flat 0 run "${WORK}/flat.madql" --bindings "${WORK}/sources.json" --json
cat >"${WORK}/with-totals.madql" <<'EOF'
WITH LineTotals AS
(
    SELECT
        l.OrderId,
        SUM(l.LineTotal) AS Total
    FROM alpha.Lines AS l
    GROUP BY l.OrderId
)
SELECT
    o.OrderCode,
    t.Total
FROM alpha.Orders AS o
INNER JOIN LineTotals AS t
    ON o.OrderId = t.OrderId
ORDER BY o.OrderCode ASC;
EOF
run_cmd run-with-totals 0 run "${WORK}/with-totals.madql" --bindings "${WORK}/sources.json" --json
cat >"${WORK}/report-group.madql" <<'EOF'
SELECT o.AccountId, o.OrderCode
FROM alpha.Orders AS o
REPORT GROUP BY AccountId ASC
ORDER BY o.OrderCode ASC;
EOF
run_cmd run-report-group 0 run "${WORK}/report-group.madql" --bindings "${WORK}/sources.json" --json
run_cmd check-report-group 0 check "${WORK}/report-group.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYSTRETCH'
import json, os, sys
work = sys.argv[1]
flat = json.load(open(os.path.join(work, "run-flat.out")))
assert flat["rowCount"] == 6, flat
assert flat["rows"] == [
    ["K-1", "Bolt", "north@example.invalid"],
    ["K-1", "Nut", "north@example.invalid"],
    ["K-1", "Washer", "north@example.invalid"],
    ["K-2", "Gasket", "north@example.invalid"],
    ["K-3", "Tape", "south@example.invalid"],
    ["K-4", "Clip", "west@example.invalid"],
], flat["rows"]
with_totals = json.load(open(os.path.join(work, "run-with-totals.out")))
assert [c["key"] for c in with_totals["columns"]] == ["OrderCode", "Total"], with_totals["columns"]
assert with_totals["rows"] == [
    ["K-1", "200.00"], ["K-2", "25.00"], ["K-3", "15.00"],
    ["K-4", "5.00"], ["K-5", "7.00"],
], with_totals["rows"]
report = json.load(open(os.path.join(work, "run-report-group.out")))
assert report["rowCount"] == 5, report
assert [r[1] for r in report["rows"]] == ["K-1", "K-2", "K-3", "K-4", "K-5"], report["rows"]
check_report = json.load(open(os.path.join(work, "check-report-group.out")))
assert "REPORT GROUP BY AccountId ASC" in check_report["canonical"], check_report["canonical"]
PYSTRETCH

# ---------------------------------------------------------- negative cases ---
negative() { # name expected-code program-text [options...]
	local name="$1" code="$2" text="$3"
	shift 3
	printf '%s\n' "${text}" >"${WORK}/${name}.madql"
	if run_cmd "${name}" 6 run "${WORK}/${name}.madql" --bindings "${WORK}/sources.json" --json "$@"; then
		if grep -qF "\"code\":\"${code}\"" "${WORK}/${name}.out" 2>/dev/null || \
		   grep -qF "${code}" "${WORK}/${name}.err" 2>/dev/null; then
			pass "${name}-code"
		else
			fail "${name}-code" "expected ${code}: $(cat "${WORK}/${name}.err" "${WORK}/${name}.out" | head -4)"
		fi
	fi
}

negative old-header E_VERSION 'MADQL 1; SELECT o.OrderCode FROM alpha.Orders AS o;'
negative old-header-2 E_VERSION 'MADQL 2; SELECT o.OrderCode FROM alpha.Orders AS o;'
negative multiple-statements E_SYNTAX 'SELECT o.OrderCode FROM alpha.Orders AS o; SELECT o.OrderDay FROM alpha.Orders AS o;'
negative malformed-select E_SYNTAX 'SELECT FROM alpha.Orders AS o;'
negative unclosed-comment E_SYNTAX 'SELECT o.OrderCode FROM alpha.Orders AS o /* open'
negative derived-without-alias E_SYNTAX 'SELECT x.OrderCode FROM (SELECT o.OrderCode FROM alpha.Orders AS o);'
negative comma-join E_SYNTAX 'SELECT o.OrderCode FROM alpha.Orders AS o, alpha.Lines AS l;'
negative chained-comparison E_SYNTAX 'SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.AccountId = 1 = 2;'
negative unknown-alias E_REFERENCE 'SELECT missing.OrderCode FROM alpha.Orders AS o;'
negative duplicate-alias E_DUPLICATE 'SELECT a.OrderCode FROM alpha.Orders AS a INNER JOIN alpha.Lines AS a ON a.OrderId = a.OrderId;'
negative duplicate-output E_DUPLICATE 'SELECT o.OrderCode AS X, o.OrderDay AS x FROM alpha.Orders AS o;'
negative ambiguous-bare-field E_FIELD 'SELECT OrderId FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId;'
negative hidden-join-key E_FIELD 'SELECT s.OrderCode, w.Email FROM (SELECT o.OrderCode FROM alpha.Orders AS o) AS s LEFT OUTER JOIN (SELECT a.Email FROM beta.Accounts AS a) AS w ON s.AccountId = w.AccountId;'
negative illegal-outer-reference E_REFERENCE 'SELECT x.OrderCode FROM (SELECT o.OrderCode FROM alpha.Orders AS o WHERE x.AccountId = o.AccountId) AS x;'
negative unknown-child-output E_FIELD 'SELECT s.Nope FROM (SELECT o.OrderCode FROM alpha.Orders AS o) AS s;'
negative report-before-order E_SYNTAX 'SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode REPORT GROUP BY o.OrderCode;'
negative unknown-parameter E_REFERENCE 'SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.AccountId = :missing;'

# SELECT * requires catalog metadata when checked offline, but runs live.
printf 'SELECT * FROM alpha.Collated AS c;\n' >"${WORK}/star.madql"
run_cmd star-without-catalog 6 check "${WORK}/star.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_UNSUPPORTED"' "${WORK}/star-without-catalog.out" \
	&& pass star-without-catalog-code || fail star-without-catalog-code "expected E_UNSUPPORTED"
run_cmd star-live-run 0 run "${WORK}/star.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}" <<'PYSTAR'
import json, os, sys
work = sys.argv[1]
report = json.load(open(os.path.join(work, "star-live-run.out")))
assert report["ok"] is True, report
assert [c["key"] for c in report["columns"]] == ["Id", "Code", "N"], report["columns"]
assert report["rowCount"] == 3, report["rowCount"]
PYSTAR

# Program on stdin is read once.
printf 'SELECT c.Id FROM alpha.Collated AS c;\n' | "${MAD}" check - --bindings "${WORK}/sources.json" --json >"${WORK}/check-stdin.out" 2>"${WORK}/check-stdin.err"
if [[ $? -eq 0 ]] && grep -qF '"ok":true' "${WORK}/check-stdin.out"; then
	pass check-stdin
else
	fail check-stdin "$(head -4 "${WORK}/check-stdin.err" | tr '\n' ' ')"
fi

# Catalog-independent failures and unsupported parameters occur before source access.
printf 'SELECT o.OrderCode AS X, o.OrderDay AS x FROM alpha.Orders AS o;\n' >"${WORK}/live-dup.madql"
rm -f "${TRACE}"
run_cmd check-live-duplicate-real 6 check "${WORK}/live-dup.madql" --bindings "${WORK}/sources.json" --live --json
grep -qF '"code":"E_DUPLICATE"' "${WORK}/check-live-duplicate-real.out" \
	&& pass check-live-duplicate-code || fail check-live-duplicate-code "expected E_DUPLICATE"
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then fail check-live-duplicate-offline "trace recorded"; else pass check-live-duplicate-offline; fi

printf 'PARAMETER p INTEGER;\nSELECT c.Id FROM alpha.Collated AS c WHERE c.Id = :p;\n' >"${WORK}/param.madql"
rm -f "${TRACE}"
run_cmd parameter-missing 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"reason":"missing_parameter"' "${WORK}/parameter-missing.out" \
	&& pass parameter-missing-reason || fail parameter-missing-reason "expected missing_parameter"
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then fail parameter-missing-offline "trace recorded"; else pass parameter-missing-offline; fi
rm -f "${TRACE}"
run_cmd parameter-bad-type 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param 'p="x"' --json
grep -qF '"code":"E_TYPE"' "${WORK}/parameter-bad-type.out" \
	&& pass parameter-bad-type-code || fail parameter-bad-type-code "expected E_TYPE"
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then fail parameter-bad-type-offline "trace recorded"; else pass parameter-bad-type-offline; fi
run_cmd parameter-unknown 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=1 --param extra=2 --json
grep -qF '"reason":"unknown_parameter"' "${WORK}/parameter-unknown.out" \
	&& pass parameter-unknown-reason || fail parameter-unknown-reason "expected unknown_parameter"
run_cmd parameter-duplicate 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=1 --param P=2 --json
grep -qF '"reason":"duplicate_parameter"' "${WORK}/parameter-duplicate.out" \
	&& pass parameter-duplicate-reason || fail parameter-duplicate-reason "expected duplicate_parameter"
run_cmd parameter-good 0 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=1 --json
if python3 -I - "${WORK}" <<'PYPARAM'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "parameter-good.out")))
assert data["ok"] is True, data
assert data["rows"] == [[1]], data["rows"]
PYPARAM
then pass parameter-good-rows; else fail parameter-good-rows "unexpected parameter rows"; fi
printf '{"p":1}\n' >"${WORK}/params.json"
run_cmd parameter-params-file 0 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --params "${WORK}/params.json" --json
if python3 -I - "${WORK}" <<'PYPARAMFILE'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "parameter-params-file.out")))
assert data["ok"] is True and data["rows"] == [[1]], data
PYPARAMFILE
then pass parameter-params-file-rows; else fail parameter-params-file-rows "unexpected --params rows"; fi
printf '{"p":1,"p":2}\n' >"${WORK}/dup-params.json"
run_cmd parameter-dup-json 2 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --params "${WORK}/dup-params.json" --json
rm -f "${TRACE}"
run_cmd parameter-plan 0 plan "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=1 --json
if python3 -I - "${WORK}" <<'PYPARAMPLAN'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "parameter-plan.out")))
assert data["ok"] is True, data
sql = " ".join(stage.get("sql", "") for stage in data["stages"])
assert "?" in sql, sql
assert "= 1" not in sql, sql
PYPARAMPLAN
then pass parameter-plan-placeholder; else fail parameter-plan-placeholder "plan leaked a value"; fi
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then fail parameter-plan-offline "trace recorded"; else pass parameter-plan-offline; fi
cat >"${WORK}/decimal-param.madql" <<'EOF'
PARAMETER minimum DECIMAL(12, 2);
SELECT l.Item AS Item, l.LineTotal AS LineTotal
FROM alpha.Lines AS l
WHERE l.LineTotal >= :minimum
ORDER BY l.Item ASC;
EOF
run_cmd parameter-decimal 0 run "${WORK}/decimal-param.madql" --bindings "${WORK}/sources.json" --param 'minimum="30.00"' --json
run_cmd parameter-decimal-scale 6 run "${WORK}/decimal-param.madql" --bindings "${WORK}/sources.json" --param 'minimum="30.001"' --json
run_cmd parameter-decimal-number 6 run "${WORK}/decimal-param.madql" --bindings "${WORK}/sources.json" --param 'minimum=30.00' --json
if python3 -I - "${WORK}" <<'PYDECPARAM'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "parameter-decimal.out")))
assert data["ok"] is True, data
assert data["rows"] == [["Bolt", "50.00"], ["Nut", "120.00"], ["Washer", "30.00"]], data["rows"]
PYDECPARAM
then pass parameter-decimal-rows; else fail parameter-decimal-rows "unexpected decimal parameter rows"; fi
cat >"${WORK}/typed-param.madql" <<'EOF'
PARAMETER flag BOOLEAN;
PARAMETER day DATE;
PARAMETER at TIME;
PARAMETER ts TIMESTAMP;
PARAMETER tz TIMESTAMPTZ;
PARAMETER note TEXT NULL;
SELECT
    :flag AS Flag,
    :day AS Day,
    :at AS At,
    :ts AS Ts,
    :tz AS Tz,
    :note AS Note
FROM alpha.Orders AS o
WHERE o.OrderId = 1;
EOF
run_cmd parameter-typed 0 run "${WORK}/typed-param.madql" --bindings "${WORK}/sources.json" \
	--param flag=true --param 'day="2026-02-28"' --param 'at="23:59:59.125"' \
	--param 'ts="2026-02-28T23:59:59"' --param 'tz="2026-02-28T23:59:59+05:30"' --param note=null --json
if python3 -I - "${WORK}" <<'PYTYPEDPARAM'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "parameter-typed.out")))
assert data["ok"] is True, data
assert [c["type"] for c in data["columns"]] == ["Boolean", "Date", "Time", "Timestamp", "Timestamp", "String"], data["columns"]
assert data["rows"] == [[True, "2026-02-28", "23:59:59.125", "2026-02-28T23:59:59", "2026-02-28T23:59:59+05:30", None]], data["rows"]
PYTYPEDPARAM
then pass parameter-typed-values; else fail parameter-typed-values "unexpected typed parameter values"; fi

# Exact JSON integer tokens stay exact on every platform's JSON implementation.
run_cmd parameter-integer-large 0 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=9007199254740993 --json
grep -qF '"ok":true' "${WORK}/parameter-integer-large.out" \
	&& pass parameter-integer-large-exact || fail parameter-integer-large-exact "$(head -3 "${WORK}/parameter-integer-large.out")"
run_cmd parameter-integer-overflow 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=9223372036854775808 --json
grep -qF '"reason":"integer_overflow"' "${WORK}/parameter-integer-overflow.out" \
	&& pass parameter-integer-overflow-reason || fail parameter-integer-overflow-reason "$(head -3 "${WORK}/parameter-integer-overflow.out")"
run_cmd parameter-integer-float 6 run "${WORK}/param.madql" --bindings "${WORK}/sources.json" --param p=1.0 --json
grep -qF '"reason":"type_mismatch"' "${WORK}/parameter-integer-float.out" \
	&& pass parameter-integer-float-reason || fail parameter-integer-float-reason "$(head -3 "${WORK}/parameter-integer-float.out")"
run_cmd parameter-boolean-number 6 run "${WORK}/typed-param.madql" --bindings "${WORK}/sources.json" --param flag=1 --param 'day="2026-02-28"' --param 'at="23:59:59"' --param 'ts="2026-02-28T23:59:59"' --param 'tz="2026-02-28T23:59:59Z"' --param note=null --json
grep -qF '"reason":"type_mismatch"' "${WORK}/parameter-boolean-number.out" \
	&& pass parameter-boolean-number-reason || fail parameter-boolean-number-reason "$(head -3 "${WORK}/parameter-boolean-number.out")"

# A text parameter is a value: quotes and SQL syntax inside it never become SQL.
printf 'PARAMETER code TEXT;\nSELECT o.OrderId AS OrderId FROM alpha.Orders AS o WHERE o.OrderCode = :code;\n' >"${WORK}/text-param.madql"
python3 -I - "${WORK}/text-params.json" <<'PYTEXTPARAM'
import json, sys
json.dump({"code": "K-1' OR 1=1 --"}, open(sys.argv[1], "w"))
PYTEXTPARAM
run_cmd parameter-text-source 0 run "${WORK}/text-param.madql" --bindings "${WORK}/sources.json" --params "${WORK}/text-params.json" --json
if python3 -I - "${WORK}" <<'PYTEXTRES'
import json, os, sys
data = json.load(open(os.path.join(sys.argv[1], "parameter-text-source.out")))
assert data["ok"] is True, data
assert data["rowCount"] == 0 and data["rows"] == [], data
PYTEXTRES
then pass parameter-text-quoted-value; else fail parameter-text-quoted-value "a text parameter altered the source query"; fi

# SQLite runs bind with the local catalog so an unknown field is rejected
# before execution instead of reaching the driver as a missing column.
printf 'SELECT o.Missing AS Missing FROM alpha.Orders AS o;\n' >"${WORK}/source-error.madql"
run_cmd source-error-detail 6 run "${WORK}/source-error.madql" --bindings "${WORK}/sources.json" --json
if grep -qF '"code":"E_FIELD"' "${WORK}/source-error-detail.out" 2>/dev/null \
	&& grep -qF '"reason":"unknown_field"' "${WORK}/source-error-detail.out" 2>/dev/null \
	&& grep -qF 'Missing' "${WORK}/source-error-detail.out" 2>/dev/null; then
	pass source-error-detail-message
else
	fail source-error-detail-message "$(head -3 "${WORK}/source-error-detail.out" "${WORK}/source-error-detail.err" | tr '\n' ' ')"
fi

# ------------------------------------------------- typed source binding ---
cat >"${WORK}/typed-source.madql" <<'EOF'
PARAMETER id INTEGER;
PARAMETER amount DECIMAL(38, 18);
PARAMETER label TEXT;
PARAMETER flag BOOLEAN;
PARAMETER day DATE;
PARAMETER at TIME;
PARAMETER ts TIMESTAMP;
PARAMETER tz TIMESTAMPTZ;
PARAMETER note TEXT NULL;
SELECT
    v.Id AS Id,
    v.I64 AS I64,
    :amount AS Amount,
    :label AS Label,
    :flag AS Flag,
    :day AS Day,
    :at AS At,
    :ts AS Ts,
    :tz AS Tz,
    :note AS Note,
    v.Txt AS Txt
FROM typed.ValuesT AS v
WHERE v.Id = :id AND :flag = :flag AND :id = :id
ORDER BY v.Id ASC;
EOF
cat >"${WORK}/typed-source-values.json" <<'EOF'
{
  "id": 2,
  "amount": "12345678901234.123456789012345678",
  "label": "O'Brien \\ Ünïcode 日本語",
  "flag": true,
  "day": "2026-02-28",
  "at": "23:59:59.125",
  "ts": "2026-02-28T23:59:59.125",
  "tz": "2026-02-28T23:59:59+05:30",
  "note": null
}
EOF
run_cmd typed-source 0 run "${WORK}/typed-source.madql" --bindings "${WORK}/sources.json" --params "${WORK}/typed-source-values.json" --json
if python3 -I - "${WORK}" <<'PYTYPEDSOURCE'
import json, os, sys
data = json.load(open(os.path.join(sys.argv[1], "typed-source.out")))
assert data["ok"] is True, data
row = data["rows"][0]
assert str(row[0]) == "2" and str(row[1]) == "9223372036854775807", row
assert row[2] == "12345678901234.123456789012345678", row
assert row[3] == "O'Brien \\ Ünïcode 日本語", row
assert row[4] is True and row[5] == "2026-02-28" and row[6] == "23:59:59.125", row
assert row[7] == "2026-02-28T23:59:59.125" and row[8] == "2026-02-28T23:59:59+05:30", row
assert row[9] is None and row[10] == "O'Brien \\ Ünïcode 日本語", row
PYTYPEDSOURCE
then pass typed-source-native-values; else fail typed-source-native-values "unexpected native typed source values"; fi

cat >"${WORK}/typed-filter.madql" <<'EOF'
PARAMETER id INTEGER;
PARAMETER flag BOOLEAN;
PARAMETER code TEXT;
SELECT v.Id AS Id
FROM typed.ValuesT AS v
WHERE v.Id >= :id AND v.Id <= :id + 1 AND :flag = :flag AND v.Txt <> :code
ORDER BY v.Id ASC;
EOF
run_cmd typed-filter 0 run "${WORK}/typed-filter.madql" --bindings "${WORK}/sources.json" \
	--param id=1 --param flag=false --param 'code="O'"'"'Brien \\ Ünïcode 日本語"' --json
if python3 -I - "${WORK}" <<'PYTYPEDFILTER'
import json, os, sys
data = json.load(open(os.path.join(sys.argv[1], "typed-filter.out")))
assert data["ok"] is True, data
assert data["rows"] == [[1]], data["rows"]
PYTYPEDFILTER
then pass typed-source-filter-ordering; else fail typed-source-filter-ordering "unexpected filtered rows"; fi

cat >"${WORK}/typed-nested.madql" <<'EOF'
PARAMETER minTotal DECIMAL(12, 2);
PARAMETER excluded TEXT;
SELECT o.OrderCode AS OrderCode, t.Total AS Total
FROM alpha.Orders AS o
INNER JOIN (
    SELECT l.OrderId AS OrderId, SUM(l.LineTotal) AS Total
    FROM alpha.Lines AS l
    WHERE l.LineTotal >= :minTotal AND l.Item <> :excluded
    GROUP BY l.OrderId
) AS t ON o.OrderId = t.OrderId
WHERE t.Total >= :minTotal
ORDER BY o.OrderCode ASC;
EOF
cat >"${WORK}/typed-with.madql" <<'EOF'
PARAMETER minTotal DECIMAL(12, 2);
PARAMETER excluded TEXT;
WITH Totals AS
(
    SELECT l.OrderId AS OrderId, SUM(l.LineTotal) AS Total
    FROM alpha.Lines AS l
    WHERE l.LineTotal >= :minTotal AND l.Item <> :excluded
    GROUP BY l.OrderId
)
SELECT o.OrderCode AS OrderCode, t.Total AS Total
FROM alpha.Orders AS o
INNER JOIN Totals AS t ON o.OrderId = t.OrderId
WHERE t.Total >= :minTotal
ORDER BY o.OrderCode ASC;
EOF
run_cmd typed-nested 0 run "${WORK}/typed-nested.madql" --bindings "${WORK}/sources.json" \
	--param 'minTotal="30.00"' --param 'excluded="Tape"' --json
run_cmd typed-with 0 run "${WORK}/typed-with.madql" --bindings "${WORK}/sources.json" \
	--param 'minTotal="30.00"' --param 'excluded="Tape"' --json
if python3 -I - "${WORK}" <<'PYTYPEDNESTED'
import json, os, sys
work = sys.argv[1]
nested = json.load(open(os.path.join(work, "typed-nested.out")))
with_data = json.load(open(os.path.join(work, "typed-with.out")))
assert nested["ok"] is True and with_data["ok"] is True, (nested, with_data)
assert nested["rows"] == [["K-1", "200.00"]], nested["rows"]
assert with_data["rows"] == nested["rows"], with_data["rows"]
PYTYPEDNESTED
then pass typed-source-nested-with; else fail typed-source-nested-with "nested/WITH parameter rows differ"; fi

cat >"${WORK}/typed-order.madql" <<'EOF'
PARAMETER low DECIMAL(12, 2);
PARAMETER high DECIMAL(12, 2);
SELECT l.Item AS Item
FROM alpha.Lines AS l
WHERE l.LineTotal BETWEEN :low AND :high
ORDER BY l.Item ASC;
EOF
run_cmd typed-order-a 0 run "${WORK}/typed-order.madql" --bindings "${WORK}/sources.json" \
	--param 'low="30.00"' --param 'high="50.00"' --json
run_cmd typed-order-b 0 run "${WORK}/typed-order.madql" --bindings "${WORK}/sources.json" \
	--param 'low="50.00"' --param 'high="30.00"' --json
if python3 -I - "${WORK}" <<'PYTYPEDORDER'
import json, os, sys
work = sys.argv[1]
a = json.load(open(os.path.join(work, "typed-order-a.out")))
b = json.load(open(os.path.join(work, "typed-order-b.out")))
assert a["rows"] == [["Bolt"], ["Washer"]], a["rows"]
assert b["rows"] == [], b["rows"]
PYTYPEDORDER
then pass typed-source-parameter-order; else fail typed-source-parameter-order "parameter order changed the result"; fi

cat >"${WORK}/typed-integers.madql" <<'EOF'
PARAMETER a INTEGER;
PARAMETER b INTEGER;
SELECT :a AS A, :b AS B FROM typed.ValuesT AS v WHERE v.Id = 1;
EOF
run_cmd typed-integers 0 run "${WORK}/typed-integers.madql" --bindings "${WORK}/sources.json" \
	--param a=-9223372036854775808 --param b=9007199254740993 --json
if python3 -I - "${WORK}" <<'PYINTBOUND'
import json, os, sys
row = json.load(open(os.path.join(sys.argv[1], "typed-integers.out")))["rows"][0]
assert str(row[0]) == "-9223372036854775808" and str(row[1]) == "9007199254740993", row
PYINTBOUND
then pass typed-source-64bit-boundaries; else fail typed-source-64bit-boundaries "64-bit integer binding changed values"; fi

cat >"${WORK}/typed-decimal.madql" <<'EOF'
PARAMETER amount DECIMAL(38, 18);
SELECT :amount AS Amount FROM typed.ValuesT AS v WHERE v.Id = 1;
EOF
run_cmd typed-decimal 0 run "${WORK}/typed-decimal.madql" --bindings "${WORK}/sources.json" \
	--param 'amount="99999999999999999999.999999999999999999"' --json
run_cmd typed-decimal-precision 6 run "${WORK}/typed-decimal.madql" --bindings "${WORK}/sources.json" \
	--param 'amount="100000000000000000000.0000000000000000"' --json
grep -qF '"reason":"numeric_loss"' "${WORK}/typed-decimal-precision.out" \
	&& pass typed-decimal-precision-reason || fail typed-decimal-precision-reason "expected numeric_loss"
if python3 -I - "${WORK}" <<'PYDECPT'
import json, os, sys
row = json.load(open(os.path.join(sys.argv[1], "typed-decimal.out")))["rows"][0]
assert row[0] == "99999999999999999999.999999999999999999", row
PYDECPT
then pass typed-source-decimal-38-18; else fail typed-source-decimal-38-18 "high precision decimal changed"; fi

cat >"${WORK}/typed-text.madql" <<'EOF'
PARAMETER code TEXT;
SELECT v.Id AS Id FROM typed.ValuesT AS v WHERE v.Txt = :code;
EOF
run_cmd typed-text-unicode 0 run "${WORK}/typed-text.madql" --bindings "${WORK}/sources.json" \
	--param 'code="O'"'"'Brien \\ Ünïcode 日本語"' --json
if python3 -I - "${WORK}" <<'PYTEXTUNI'
import json, os, sys
data = json.load(open(os.path.join(sys.argv[1], "typed-text-unicode.out")))
assert data["rows"] == [[2]], data["rows"]
PYTEXTUNI
then pass typed-source-text-unicode; else fail typed-source-text-unicode "unicode text parameter did not match"; fi
python3 -I - "${WORK}/nul-params.json" <<'PYNULPARAM'
import json, sys
json.dump({"code": "abc\u0000def"}, open(sys.argv[1], "w"))
PYNULPARAM
run_cmd typed-text-nul 6 run "${WORK}/typed-text.madql" --bindings "${WORK}/sources.json" \
	--params "${WORK}/nul-params.json" --json
grep -qF '"reason":"type_mismatch"' "${WORK}/typed-text-nul.out" \
	&& pass typed-source-text-nul-rejected || fail typed-source-text-nul-rejected "NUL text parameter should be rejected"

cat >"${WORK}/typed-null-required.madql" <<'EOF'
PARAMETER code TEXT;
SELECT :code AS Code FROM typed.ValuesT AS v WHERE v.Id = 1;
EOF
run_cmd typed-null-required 6 run "${WORK}/typed-null-required.madql" --bindings "${WORK}/sources.json" \
	--param code=null --json
grep -qF '"reason":"null_not_allowed"' "${WORK}/typed-null-required.out" \
	&& pass typed-source-null-not-allowed || fail typed-source-null-not-allowed "expected null_not_allowed"

# Plan and failure diagnostics never include parameter values.
rm -f "${TRACE}"
run_cmd typed-plan-redaction 0 plan "${WORK}/typed-text.madql" --bindings "${WORK}/sources.json" \
	--param 'code="sup3r-secret-value"' --json
if grep -qF 'sup3r-secret-value' "${WORK}/typed-plan-redaction.out" "${WORK}/typed-plan-redaction.err"; then
	fail typed-plan-redaction "plan leaked a parameter value"
elif grep -qF '?' "${WORK}/typed-plan-redaction.out"; then
	pass typed-plan-redaction
else
	fail typed-plan-redaction "plan has no placeholder"
fi
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then fail typed-plan-offline "trace recorded"; else pass typed-plan-offline; fi
cat >"${WORK}/typed-source-error.madql" <<'EOF'
PARAMETER code TEXT;
SELECT v.Missing AS Missing FROM typed.ValuesT AS v WHERE v.Txt = :code;
EOF
run_cmd typed-source-error-redaction 6 run "${WORK}/typed-source-error.madql" --bindings "${WORK}/sources.json" \
	--param 'code="sup3r-secret-value"' --json
if grep -qF 'sup3r-secret-value' "${WORK}/typed-source-error-redaction.out" "${WORK}/typed-source-error-redaction.err"; then
	fail typed-source-error-redaction "failure output leaked a parameter value"
elif grep -qF '"code":"E_FIELD"' "${WORK}/typed-source-error-redaction.out" \
	&& grep -qF '"reason":"unknown_field"' "${WORK}/typed-source-error-redaction.out" \
	&& grep -qF 'Missing' "${WORK}/typed-source-error-redaction.out"; then
	pass typed-source-error-redaction
else
	fail typed-source-error-redaction "missing E_FIELD unknown_field detail"
fi

# A valid query whose execution reads a malformed exact-decimal row fails in
# the execute phase with an actionable, value-free error that never includes
# a bound parameter's value.
printf 'PARAMETER code TEXT;\nSELECT d.Id AS Id, d.Amount AS Amount FROM alpha.MalformedDecimal AS d WHERE d.Id = 1 AND :code = :code;\n' >"${WORK}/execute-error.madql"
run_cmd execute-error-redaction 6 run "${WORK}/execute-error.madql" --bindings "${WORK}/sources.json" \
	--param 'code="sup3r-secret-value"' --json
if grep -qF 'sup3r-secret-value' "${WORK}/execute-error-redaction.out" "${WORK}/execute-error-redaction.err" 2>/dev/null; then
	fail execute-error-redaction "failure output leaked a parameter value"
elif grep -qF 'not-a-number' "${WORK}/execute-error-redaction.out" "${WORK}/execute-error-redaction.err" 2>/dev/null; then
	fail execute-error-redaction "failure output leaked the rejected decimal value"
elif grep -qF '"phase":"execute"' "${WORK}/execute-error-redaction.out" 2>/dev/null \
	&& grep -qF '"code":"E_UNREPRESENTABLE"' "${WORK}/execute-error-redaction.out" 2>/dev/null \
	&& grep -qF '"reason":"numeric_loss"' "${WORK}/execute-error-redaction.out" 2>/dev/null; then
	pass execute-error-redaction
else
	fail execute-error-redaction "missing value-free execute-phase decimal error: $(head -3 "${WORK}/execute-error-redaction.out" "${WORK}/execute-error-redaction.err" | tr '\n' ' ')"
fi

# Review regression checks: temporal validation and exact decimal precision.
printf "SELECT DATE '2026-02-30' AS d FROM alpha.Collated AS c;\n" >"${WORK}/bad-date.madql"
run_cmd bad-date 6 run "${WORK}/bad-date.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_TYPE"' "${WORK}/bad-date.out" && pass bad-date-code || fail bad-date-code "expected E_TYPE"
printf "SELECT c.Id FROM alpha.Collated AS c WHERE TIMESTAMPTZ '2026-01-01T00:00:00Z' = TIMESTAMPTZ '2026-01-01T01:00:00+01:00';\n" >"${WORK}/timestamptz-compare.madql"
run_cmd timestamptz-compare 6 run "${WORK}/timestamptz-compare.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_UNSUPPORTED"' "${WORK}/timestamptz-compare.out" \
	&& grep -qF '"reason":"temporal_offset_comparison"' "${WORK}/timestamptz-compare.out" \
	&& pass timestamptz-compare-code || fail timestamptz-compare-code "expected E_UNSUPPORTED temporal_offset_comparison"
printf "PARAMETER tz TIMESTAMPTZ;\nSELECT x.ts AS ts FROM (SELECT o.OrderDay AS ts FROM alpha.Orders AS o) AS x WHERE x.ts = :tz;\n" >"${WORK}/timestamptz-param-compare.madql"
run_cmd timestamptz-param-compare 6 run "${WORK}/timestamptz-param-compare.madql" --bindings "${WORK}/sources.json" --param 'tz="2026-01-01T01:00:00+01:00"' --json
grep -qF '"code":"E_UNSUPPORTED"' "${WORK}/timestamptz-param-compare.out" \
	&& grep -qF '"reason":"temporal_offset_comparison"' "${WORK}/timestamptz-param-compare.out" \
	&& pass timestamptz-param-compare-code || fail timestamptz-param-compare-code "expected E_UNSUPPORTED temporal_offset_comparison for TIMESTAMPTZ parameter"
printf 'SELECT 99999999999999999999999999999999999999 + 1 AS x FROM alpha.Collated AS c;\n' >"${WORK}/decimal-overflow.madql"
run_cmd decimal-overflow 6 run "${WORK}/decimal-overflow.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_UNREPRESENTABLE"' "${WORK}/decimal-overflow.out" \
	&& pass decimal-overflow-code || fail decimal-overflow-code "expected E_UNREPRESENTABLE"

# Runtime type contexts, decimal DISTINCT, and bytewise collation.
printf 'SELECT CASE WHEN c.Id = 1 THEN c.Code ELSE c.Id END AS v FROM alpha.Collated AS c;\n' >"${WORK}/case-mixed.madql"
run_cmd case-mixed 6 run "${WORK}/case-mixed.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_TYPE"' "${WORK}/case-mixed.out" && pass case-mixed-code || fail case-mixed-code "expected E_TYPE"
printf 'SELECT COALESCE(c.Code, c.N) AS v FROM alpha.Collated AS c;\n' >"${WORK}/coalesce-mixed.madql"
run_cmd coalesce-mixed 6 run "${WORK}/coalesce-mixed.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_TYPE"' "${WORK}/coalesce-mixed.out" && pass coalesce-mixed-code || fail coalesce-mixed-code "expected E_TYPE"
printf 'SELECT c.Id FROM alpha.Collated AS c WHERE c.N;\n' >"${WORK}/nonbool-where.madql"
run_cmd nonbool-where 6 run "${WORK}/nonbool-where.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_TYPE"' "${WORK}/nonbool-where.out" && pass nonbool-where-code || fail nonbool-where-code "expected E_TYPE"
printf 'SELECT COUNT(DISTINCT CASE WHEN c.Id = 1 THEN 1.0 ELSE 1.00 END) AS n FROM alpha.Collated AS c;\n' >"${WORK}/count-distinct-decimal.madql"
run_cmd count-distinct-decimal 0 run "${WORK}/count-distinct-decimal.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"rows":[[1]]' "${WORK}/count-distinct-decimal.out" \
	&& pass count-distinct-decimal-value || fail count-distinct-decimal-value "expected 1"
printf "SELECT c.Id FROM alpha.Collated AS c WHERE c.Code = 'abc' ORDER BY c.Id;\n" >"${WORK}/bytewise-equality.madql"
run_cmd bytewise-equality 0 run "${WORK}/bytewise-equality.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"rows":[[2]]' "${WORK}/bytewise-equality.out" \
	&& pass bytewise-equality-value || fail bytewise-equality-value "expected only Id 2"
printf 'SELECT c.Code FROM alpha.Collated AS c ORDER BY c.Code ASC;\n' >"${WORK}/bytewise-order.madql"
run_cmd bytewise-order 0 run "${WORK}/bytewise-order.madql" --bindings "${WORK}/sources.json" --json
python3 -I - "${WORK}/bytewise-order.out" <<'PYORDER'
import json, sys
rows = json.load(open(sys.argv[1]))["rows"]
assert rows == [["ABC"], ["Abc"], ["abc"]], rows
PYORDER

# A local join condition type failure keeps its diagnostic instead of E_INTERNAL.
printf "SELECT x.OrderCode FROM (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) AS x INNER JOIN (SELECT a.Email FROM beta.Accounts AS a) AS y ON x.AccountId = 'bad';\n" >"${WORK}/local-join-type.madql"
run_cmd local-join-type 6 run "${WORK}/local-join-type.madql" --bindings "${WORK}/sources.json" --json
grep -qF '"code":"E_TYPE"' "${WORK}/local-join-type.out" && pass local-join-type-code || fail local-join-type-code "expected E_TYPE"
if grep -qF 'E_INTERNAL' "${WORK}/local-join-type.out" "${WORK}/local-join-type.err"; then fail local-join-type-not-internal "E_INTERNAL reported"; else pass local-join-type-not-internal; fi

# A failed legacy save check never reports saveable:true.
cat >"${WORK}/legacy-bad.madql" <<'EOF'
MADQL 1;
SOURCE alpha;
QUERY main ON alpha AS
  SELECT o.MissingField FROM Orders AS o;
ROOT main;
EOF

run_cmd legacy-saveable-false 6 check "${WORK}/legacy-bad.madql" --bindings "${WORK}/sources.json" --live --for-save --json
grep -qF '"saveable":false' "${WORK}/legacy-saveable-false.out" \
	&& pass legacy-saveable-false-value || fail legacy-saveable-false-value "expected saveable:false"

# Physical schema validation is performed offline by --live metadata only.
printf 'SELECT o.NoSuchField FROM alpha.Orders AS o;\n' >"${WORK}/live-bad.madql"
run_cmd check-live-bad-field 6 check "${WORK}/live-bad.madql" --bindings "${WORK}/sources.json" --live --json
if grep -qF '"code":"E_FIELD"' "${WORK}/check-live-bad-field.out" 2>/dev/null; then
	pass check-live-bad-field-code
else
	fail check-live-bad-field-code "$(head -4 "${WORK}/check-live-bad-field.out" "${WORK}/check-live-bad-field.err" | tr '\n' ' ')"
fi

# ---------------------------------------------- modern document authoring ---
# Modern MADQL persists as a revision-5 document: live --for-save certifies
# saveability, save records the definition, and emit/apply/refresh round-trip.
rm -f "${TRACE}"
run_cmd save-for-save-check 0 check "${WORK}/nested.madql" --bindings "${WORK}/sources.json" \
	--live --for-save --json
grep -qF '"saveable":true' "${WORK}/save-for-save-check.out" \
	&& pass save-for-save-saveable || fail save-for-save-saveable "$(cat "${WORK}/save-for-save-check.out")"
if [[ -e "${TRACE}" ]] && [[ -s "${TRACE}" ]]; then
	pass save-for-save-live-trace
else
	fail save-for-save-live-trace "live check did not open sources"
fi
run_cmd save-document 0 madql save "${WORK}/nested.madql" --bindings "${WORK}/sources.json" \
	--live --out "${WORK}/Attempt.mad" --json
if [[ -s "${WORK}/Attempt.mad" ]]; then
	pass save-refusal-no-output
else
	fail save-refusal-no-output "Attempt.mad missing"
fi
run_cmd save-emit 0 madql emit "${WORK}/Attempt.mad" --out "${WORK}/attempt.emitted.madql" --json
run_cmd save-refresh 0 refresh "${WORK}/Attempt.mad" --json
run_cmd save-result 0 result "${WORK}/Attempt.mad" --json
run_cmd save-apply-noop 0 madql apply "${WORK}/attempt.emitted.madql" \
	--against "${WORK}/Attempt.mad" --out "${WORK}/Attempt-applied.mad" --json

# ------------------------------------------------- composition regressions ---
cat >"${WORK}/comp-shared-with.madql" <<'EOF'
WITH LineTotals AS
(
    SELECT
        l.OrderId AS OrderId,
        SUM(l.LineTotal) AS Total
    FROM alpha.Lines AS l
    GROUP BY l.OrderId
)
SELECT
    o.OrderCode AS OrderCode,
    t.Total AS Total,
    u.Total AS TotalAgain
FROM alpha.Orders AS o
INNER JOIN LineTotals AS t
    ON o.OrderId = t.OrderId
INNER JOIN LineTotals AS u
    ON o.OrderId = u.OrderId
ORDER BY o.OrderCode ASC;
EOF
run_cmd comp-shared-with 0 run "${WORK}/comp-shared-with.madql" --bindings "${WORK}/sources.json" --json
run_cmd comp-shared-with-check 0 check "${WORK}/comp-shared-with.madql" --bindings "${WORK}/sources.json" --json
if python3 -I - "${WORK}" <<'PYCOMP1'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "comp-shared-with.out")))
assert data["ok"] is True, data
assert [c["key"] for c in data["columns"]] == ["OrderCode", "Total", "TotalAgain"]
assert data["rows"] == [
    ["K-1", "200.00", "200.00"], ["K-2", "25.00", "25.00"],
    ["K-3", "15.00", "15.00"], ["K-4", "5.00", "5.00"], ["K-5", "7.00", "7.00"],
], data["rows"]
check = json.load(open(os.path.join(work, "comp-shared-with-check.out")))
canonical = check["canonical"]
for needle in ("WITH LineTotals AS", "GROUP BY", "INNER JOIN", "ORDER BY", " ASC;"):
    assert needle in canonical, (needle, canonical)
open(os.path.join(work, "comp-canonical.madql"), "w").write(canonical)
PYCOMP1
then pass comp-shared-with-rows; else fail comp-shared-with-rows "unexpected shared WITH result"; fi

cat >"${WORK}/comp-level4.madql" <<'EOF'
SELECT
    l.OrderCode AS OrderCode,
    a.Email AS Email
FROM
(
    SELECT
        m.OrderCode AS OrderCode,
        m.AccountId AS AccountId
    FROM
    (
        SELECT
            n.OrderCode AS OrderCode,
            n.AccountId AS AccountId
        FROM
        (
            SELECT
                o.OrderCode AS OrderCode,
                o.AccountId AS AccountId
            FROM alpha.Orders AS o
        ) AS n
        WHERE n.OrderCode <> 'K-5'
    ) AS m
) AS l
LEFT OUTER JOIN beta.Accounts AS a
    ON l.AccountId = a.AccountId
ORDER BY l.OrderCode ASC;
EOF
run_cmd comp-level4 0 run "${WORK}/comp-level4.madql" --bindings "${WORK}/sources.json" --json
if python3 -I - "${WORK}" <<'PYCOMP2'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "comp-level4.out")))
assert data["ok"] is True, data
assert [c["key"] for c in data["columns"]] == ["OrderCode", "Email"]
assert data["rows"] == [
    ["K-1", "north@example.invalid"],
    ["K-2", "north@example.invalid"],
    ["K-3", "south@example.invalid"],
    ["K-4", "west@example.invalid"],
], data["rows"]
PYCOMP2
then pass comp-level4-rows; else fail comp-level4-rows "unexpected nested 4-level result"; fi

cat >"${WORK}/comp-period-detail.madql" <<'EOF'
WITH PeriodTotals AS
(
    SELECT
        o.OrderDay AS OrderDay,
        COUNT(*) AS PeriodOrderCount,
        SUM(l.LineTotal) AS PeriodTotal
    FROM alpha.Orders AS o
    INNER JOIN alpha.Lines AS l
        ON o.OrderId = l.OrderId
    GROUP BY o.OrderDay
)
SELECT
    o.OrderCode AS OrderCode,
    o.OrderDay AS OrderDay,
    l.Item AS Item,
    l.LineTotal AS LineTotal,
    t.PeriodOrderCount AS PeriodOrderCount,
    t.PeriodTotal AS PeriodTotal
FROM alpha.Orders AS o
INNER JOIN alpha.Lines AS l
    ON o.OrderId = l.OrderId
INNER JOIN PeriodTotals AS t
    ON o.OrderDay = t.OrderDay
ORDER BY o.OrderCode ASC, l.Item ASC;
EOF
run_cmd comp-period-detail 0 run "${WORK}/comp-period-detail.madql" --bindings "${WORK}/sources.json" --json
if python3 -I - "${WORK}" <<'PYCOMP3'
import json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "comp-period-detail.out")))
assert data["ok"] is True, data
assert [c["key"] for c in data["columns"]] == [
    "OrderCode", "OrderDay", "Item", "LineTotal", "PeriodOrderCount", "PeriodTotal"]
assert data["rows"] == [
    ["K-1", "2026-02-01", "Bolt", "50.00", 3, "200.00"],
    ["K-1", "2026-02-01", "Nut", "120.00", 3, "200.00"],
    ["K-1", "2026-02-01", "Washer", "30.00", 3, "200.00"],
    ["K-2", "2026-02-02", "Gasket", "25.00", 1, "25.00"],
    ["K-3", "2026-02-03", "Tape", "15.00", 1, "15.00"],
    ["K-4", "2026-02-04", "Clip", "5.00", 1, "5.00"],
    ["K-5", "2026-02-05", "Pin", "7.00", 1, "7.00"],
], data["rows"]
PYCOMP3
then pass comp-period-detail-rows; else fail comp-period-detail-rows "unexpected period totals join"; fi

cat >"${WORK}/comp-on-filter.madql" <<'EOF'
SELECT
    o.OrderCode AS OrderCode,
    o.AccountId AS AccountId,
    a.Email AS Email
FROM alpha.Orders AS o
LEFT OUTER JOIN beta.Accounts AS a
    ON o.AccountId = a.AccountId AND a.Email = 'north@example.invalid'
ORDER BY o.OrderCode ASC;
EOF
cat >"${WORK}/comp-where-filter.madql" <<'EOF'
SELECT
    o.OrderCode AS OrderCode,
    o.AccountId AS AccountId,
    a.Email AS Email
FROM alpha.Orders AS o
LEFT OUTER JOIN beta.Accounts AS a
    ON o.AccountId = a.AccountId
WHERE a.Email = 'north@example.invalid'
ORDER BY o.OrderCode ASC;
EOF
run_cmd comp-on-filter 0 run "${WORK}/comp-on-filter.madql" --bindings "${WORK}/sources.json" --json
run_cmd comp-where-filter 0 run "${WORK}/comp-where-filter.madql" --bindings "${WORK}/sources.json" --json
if python3 -I - "${WORK}" <<'PYCOMP4'
import json, os, sys
work = sys.argv[1]
on_data = json.load(open(os.path.join(work, "comp-on-filter.out")))
where_data = json.load(open(os.path.join(work, "comp-where-filter.out")))
assert on_data["ok"] is True and where_data["ok"] is True
assert on_data["rowCount"] == 5 and where_data["rowCount"] == 2
assert on_data["rows"] == [
    ["K-1", 100, "north@example.invalid"],
    ["K-2", 100, "north@example.invalid"],
    ["K-3", 200, None],
    ["K-4", 300, None],
    ["K-5", 400, None],
], on_data["rows"]
assert where_data["rows"] == [
    ["K-1", 100, "north@example.invalid"],
    ["K-2", 100, "north@example.invalid"],
], where_data["rows"]
assert len(on_data["rows"]) > len(where_data["rows"])
assert any(row[2] is None for row in on_data["rows"])
PYCOMP4
then pass comp-on-where-rows; else fail comp-on-where-rows "unexpected ON/WHERE filter result"; fi

run_cmd comp-canonical-reparse 0 check "${WORK}/comp-canonical.madql" --bindings "${WORK}/sources.json" --json
if python3 -I - "${WORK}" <<'PYCOMP5'
import json, os, sys
work = sys.argv[1]
first = json.load(open(os.path.join(work, "comp-shared-with-check.out")))["canonical"]
second = json.load(open(os.path.join(work, "comp-canonical-reparse.out")))["canonical"]
assert first == second, (first, second)
PYCOMP5
then pass comp-canonical-stable; else fail comp-canonical-stable "canonical reparse changed"; fi

cat >"${WORK}/orders.madql" <<'EOF'
SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;
EOF
run_cmd budget-rows-exact 0 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-rows 5 --json
run_cmd budget-rows-one-over 4 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-rows 4 --json
run_cmd budget-rows-composed 0 run "${WORK}/comp-on-filter.madql" --bindings "${WORK}/sources.json" --max-rows 5 --json
run_cmd budget-bytes-exact 0 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-bytes 15 --json
run_cmd budget-bytes-one-over 4 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-bytes 14 --json
run_cmd budget-temp-one-byte 4 run "${WORK}/nested.madql" --bindings "${WORK}/sources.json" --max-temp-bytes 1 --json
run_cmd budget-temp-root-one-byte 4 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-temp-bytes 1 --json
printf 'preserved\n' >"${WORK}/refused-budget.csv"
run_cmd budget-out-preserved 4 run "${WORK}/orders.madql" --bindings "${WORK}/sources.json" --max-rows 4 --format csv --out "${WORK}/refused-budget.csv"
if [[ "$(cat "${WORK}/refused-budget.csv")" == "preserved" ]]; then
	pass budget-refused-preserves-destination
else
	fail budget-refused-preserves-destination "the existing destination changed"
fi
if python3 -I - "${WORK}" <<'PYBUDGET'
import json, os, sys
work = sys.argv[1]
exact = json.load(open(os.path.join(work, "budget-rows-exact.out")))
one_over = json.load(open(os.path.join(work, "budget-rows-one-over.out")))
composed = json.load(open(os.path.join(work, "budget-rows-composed.out")))
byte_exact = json.load(open(os.path.join(work, "budget-bytes-exact.out")))
byte_over = json.load(open(os.path.join(work, "budget-bytes-one-over.out")))
temp_over = json.load(open(os.path.join(work, "budget-temp-one-byte.out")))
root_temp_over = json.load(open(os.path.join(work, "budget-temp-root-one-byte.out")))
assert exact["ok"] is True and exact["rowCount"] == 5, exact
assert composed["ok"] is True and composed["rowCount"] == 5, composed
assert byte_exact["ok"] is True and byte_exact["rowCount"] == 5, byte_exact
for data in (one_over, byte_over, temp_over, root_temp_over):
    assert data["ok"] is False, data
    error = data.get("error") or {}
    assert error.get("code") == "E_LIMIT", error
    assert error.get("reason") == "budget_exceeded", error
PYBUDGET
then pass budget-rows-exact budget-rows-one-over budget-rows-composed budget-bytes-exact budget-bytes-one-over budget-temp-one-byte budget-temp-root-one-byte; else fail budget-json "unexpected budget response"; fi

python3 -I - "${WORK}" <<'PYSERIES'
import json, os, sqlite3, sys
work = sys.argv[1]
path = os.path.join(work, "series.sqlite3")
db = sqlite3.connect(path)
db.executescript("""
CREATE TABLE Series(Id INTEGER PRIMARY KEY, Label TEXT, Amount NUMERIC(12,2), Note TEXT);
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
INSERT INTO Series
SELECT i, 'row-' || i, i,
       CASE WHEN i % 17 = 0 THEN NULL ELSE 'note-' || i END
FROM n;
""")
db.commit()
assert db.execute("SELECT COUNT(*) FROM Series").fetchone() == (2000,)
db.close()
json.dump({"series": {"driver": "sqlite3", "file": "series.sqlite3"}},
          open(os.path.join(work, "series-sources.json"), "w"))
PYSERIES
cat >"${WORK}/series.madql" <<'EOF'
SELECT s.Id AS Id, s.Label AS Label, s.Amount AS Amount, s.Note AS Note
FROM series.Series AS s
ORDER BY s.Id ASC;
EOF
run_cmd series-json 0 run "${WORK}/series.madql" --bindings "${WORK}/series-sources.json" --json
run_cmd series-csv 0 run "${WORK}/series.madql" --bindings "${WORK}/series-sources.json" --format csv --out "${WORK}/series.csv"
run_cmd series-ndjson 0 run "${WORK}/series.madql" --bindings "${WORK}/series-sources.json" --format ndjson --out "${WORK}/series.ndjson"
run_cmd series-page-middle 0 run "${WORK}/series.madql" --bindings "${WORK}/series-sources.json" --offset 1000 --limit 100 --columns Label,Amount --format csv --out "${WORK}/series-page-middle.csv"
run_cmd series-page-last 0 run "${WORK}/series.madql" --bindings "${WORK}/series-sources.json" --offset 1998 --limit 10 --columns Id,Label --format csv --out "${WORK}/series-page-last.csv"
if python3 -I - "${WORK}" <<'PYDISC'
import csv, json, os, sys
work = sys.argv[1]
data = json.load(open(os.path.join(work, "series-json.out")))
assert data["ok"] is True, data
assert [c["key"] for c in data["columns"]] == ["Id", "Label", "Amount", "Note"], data["columns"]
assert data["rowCount"] == 2000 and data["returned"] == 2000, data
rows = data["rows"]
assert len(rows) == 2000, len(rows)
assert rows[0] == [1, "row-1", "1.00", "note-1"], rows[0]
assert rows[999] == [1000, "row-1000", "1000.00", "note-1000"], rows[999]
assert rows[1000] == [1001, "row-1001", "1001.00", "note-1001"], rows[1000]
assert rows[1019] == [1020, "row-1020", "1020.00", None], rows[1019]
assert rows[1999] == [2000, "row-2000", "2000.00", "note-2000"], rows[1999]
with open(os.path.join(work, "series.csv"), "r", encoding="utf-8", newline="") as handle:
    csv_rows = list(csv.reader(handle))
assert csv_rows[0] == ["Id", "Label", "Amount", "Note"], csv_rows[0]
assert len(csv_rows) == 2001, len(csv_rows)
assert csv_rows[1] == ["1", "row-1", "1.00", "note-1"], csv_rows[1]
assert csv_rows[1020] == ["1020", "row-1020", "1020.00", ""], csv_rows[1020]
assert csv_rows[2000] == ["2000", "row-2000", "2000.00", "note-2000"], csv_rows[2000]
lines = open(os.path.join(work, "series.ndjson"), "r", encoding="utf-8").read().splitlines()
assert len(lines) == 2002, len(lines)
schema = json.loads(lines[0])
assert schema["type"] == "schema" and [c["key"] for c in schema["columns"]] == ["Id", "Label", "Amount", "Note"], schema
first = json.loads(lines[1])
assert first == {"type": "row", "values": [1, "row-1", "1.00", "note-1"]}, first
null_row = json.loads(lines[1020])
assert null_row == {"type": "row", "values": [1020, "row-1020", "1020.00", None]}, null_row
last = json.loads(lines[2000])
assert last == {"type": "row", "values": [2000, "row-2000", "2000.00", "note-2000"]}, last
end = json.loads(lines[2001])
assert end["type"] == "end" and end["ok"] is True and end["returned"] == 2000 and end["rowCount"] == 2000, end
with open(os.path.join(work, "series-page-middle.csv"), "r", encoding="utf-8", newline="") as handle:
    middle = list(csv.reader(handle))
assert middle[0] == ["Label", "Amount"], middle[0]
assert len(middle) == 101, len(middle)
assert middle[1] == ["row-1001", "1001.00"], middle[1]
assert middle[51] == ["row-1051", "1051.00"], middle[51]
assert middle[100] == ["row-1100", "1100.00"], middle[100]
with open(os.path.join(work, "series-page-last.csv"), "r", encoding="utf-8", newline="") as handle:
    last_page = list(csv.reader(handle))
assert last_page[0] == ["Id", "Label"], last_page[0]
assert len(last_page) == 3, last_page
assert last_page[1] == ["1999", "row-1999"], last_page[1]
assert last_page[2] == ["2000", "row-2000"], last_page[2]
PYDISC
then pass series-json series-csv series-ndjson series-page-middle series-page-last; else fail series-result "unexpected large result or paging output"; fi

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
if [[ ${FAIL} -ne 0 ]]; then exit 1; fi
