#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-madql-document-tests.sh -- revision-5 MADQL document lifecycle.
#
#  Exercises the complete user path offline with two local SQLite sources:
#  standalone `check`/`run`, `madql save`, container/version inspection,
#  `madql emit`, re-apply, refresh/result multiplicity and exact decimals,
#  alias and projection edits with layout preservation, predicate edits,
#  destructive/incompatible refusals, no-op/if-match/conflict handling,
#  changed-source refresh, typed parameters, report groups and relational
#  grouping.  No server or personal credential is used.
#
#  Usage:
#    CLI/Tests/run-madql-document-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-madql-document-tests.sh

set -u

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MAD="${1:-${MAD_BIN:-${REPO_ROOT}/Mac/build/mad-cli/mad}}"
if [[ "${MAD}" != /* ]] && [[ "${MAD}" != ?:* ]]; then
	MAD="$(cd "$(dirname "${MAD}")" && pwd)/$(basename "${MAD}")"
fi
readonly MAD
export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"

if [[ ! -x "${MAD}" ]]; then
	echo "ERROR: ${MAD} is not executable. Build it first." >&2
	exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
	echo "ERROR: python3 is required for the fixture." >&2
	exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-documents.XXXXXX")"
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
cleanup() {
	if [[ ${FAIL} -ne 0 ]] && [[ -n "${MAD_DOC_KEEP:-}" ]]; then
		printf 'kept %s\n' "${WORK}" >&2
		return
	fi
	rm -rf "${WORK}"
}
trap cleanup EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

expect_exit() {
	local name="$1" expected="$2"; shift 2
	local output="${WORK}/${name}.out"
	"$@" >"${output}" 2>"${WORK}/${name}.err"
	local status=$?
	if [[ ${status} -eq ${expected} ]]; then pass "${name}"; else
		fail "${name}" "exit ${status}, expected ${expected}: $(head -3 "${WORK}/${name}.err" | tr '\n' ' ')"
	fi
}
expect_contains() {
	if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1" "missing '$2' in $3"; fi
}
digest() { python3 -I - "$1" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY
}
assert_python() { # name script...
	local name="$1"; shift
	if python3 -I - "$@" >"${WORK}/${name}.assert" 2>&1; then pass "$name"; else
		fail "$name" "$(head -4 "${WORK}/${name}.assert" | tr '\n' ' ')"
	fi
}

# ---------------------------------------------------------------- fixture ---
python3 -I - "${WORK}" <<'PY'
import json, os, sqlite3, sys
work = sys.argv[1]
sales = sqlite3.connect(os.path.join(work, "sales.sqlite3"))
sales.executescript("""
CREATE TABLE InvoiceHeader(InvoiceId INTEGER PRIMARY KEY, InvoiceNumber TEXT, InvoiceDate TEXT, CustomerId INTEGER);
CREATE TABLE InvoiceRows(InvoiceRowId INTEGER PRIMARY KEY, InvoiceId INTEGER, Product TEXT, Quantity INTEGER, Amount NUMERIC(10,2));
INSERT INTO InvoiceHeader VALUES (1,'INV-1001','2026-01-02',1),(2,'INV-1002','2026-01-05',2),(3,'INV-1003','2026-01-06',99);
INSERT INTO InvoiceRows VALUES (1,1,'Widget',2,100.00),(2,1,'Gadget',1,250.50),(3,2,'Widget',5,250.00),(4,2,'Service',1,75.25),(5,3,'Widget',1,50.00);
""")
sales.commit(); sales.close()
web = sqlite3.connect(os.path.join(work, "web.sqlite3"))
web.executescript("""
CREATE TABLE Customer(CustomerId INTEGER PRIMARY KEY, Email TEXT);
CREATE TABLE Reviews(ReviewId INTEGER PRIMARY KEY, CustomerId INTEGER, Review TEXT);
INSERT INTO Customer VALUES (1,'a@example.com'),(2,'b@example.com'),(3,'c@example.com');
INSERT INTO Reviews VALUES (1,1,'Great'),(2,1,'Second review'),(3,2,'Okay');
""")
web.commit(); web.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"},
           "web": {"driver": "sqlite3", "file": "web.sqlite3"}},
          open(os.path.join(work, "bindings.json"), "w"))
open(os.path.join(work, "example.madql"), "w").write("""SELECT
    s.InvoiceNumber,
    s.InvoiceDate,
    s.Product,
    s.Quantity,
    s.Amount,
    w.Email,
    w.Review
FROM
(
    SELECT
        h.InvoiceNumber,
        h.InvoiceDate,
        h.CustomerId,
        r.Product,
        r.Quantity,
        r.Amount
    FROM sales.InvoiceHeader AS h
    INNER JOIN sales.InvoiceRows AS r
        ON h.InvoiceId = r.InvoiceId
) AS s
LEFT JOIN
(
    SELECT
        c.CustomerId,
        c.Email,
        r.Review
    FROM web.Customer AS c
    LEFT JOIN web.Reviews AS r
        ON c.CustomerId = r.CustomerId
) AS w
    ON s.CustomerId = w.CustomerId
ORDER BY s.InvoiceNumber;
""")
PY
cd "${WORK}"

# ------------------------------------------------------- standalone + save ---
expect_exit run-standalone 0 "${MAD}" run example.madql --bindings bindings.json --format json
expect_exit check-for-save 0 "${MAD}" check example.madql --bindings bindings.json --live --for-save --json
expect_contains check-saveable '"saveable":true' check-for-save.out
expect_exit save 0 "${MAD}" madql save example.madql --bindings bindings.json --live --out example.mad --json
expect_contains save-madql '"madql":true' save.out
expect_exit validate-offline 0 "${MAD}" validate example.mad --json
expect_exit validate-live 0 "${MAD}" validate example.mad --live --json
expect_exit describe 0 "${MAD}" describe example.mad --json
expect_contains describe-driver '"driver":"madql"' describe.out
expect_exit query 0 "${MAD}" query example.mad --json
expect_contains query-driver '"driver":"madql"' query.out
expect_exit inspect 0 "${MAD}" inspect example.mad --json
assert_python container-and-store example.mad <<'PY'
import bz2, io, json, os, plistlib, sqlite3, sys, tarfile, tempfile
path = sys.argv[1]
raw = open(path, 'rb').read()
assert raw[:8] == b'MADFILE\x00', raw[:16]
assert raw[8] == 1 and raw[9] == 0 and raw[10] == 1 and raw[11] == 0, raw[:16]
archive = bz2.decompress(raw[16:])
tar = tarfile.open(fileobj=io.BytesIO(archive))
names = tar.getnames()
assert 'StoreContent/store.sqlite' in names, names
extracted = tempfile.mkdtemp()
tar.extractall(extracted)
req = plistlib.load(open(os.path.join(extracted, 'requirements.plist'), 'rb'))
assert req['format'] == 1, req
caps = set(req['requiredCapabilities'])
assert 'madql-definition' in caps and 'query-composition' in caps, req
db = sqlite3.connect(os.path.join(extracted, 'StoreContent', 'store.sqlite'))
version = db.execute('PRAGMA user_version').fetchone()[0]
assert version == 5, version
row = db.execute('SELECT formatVersion, languageVersion, definitionDigest FROM RptqMADQLProgram').fetchone()
assert row[0] == 1 and row[1] == 1 and row[2].startswith('sha256:') and len(row[2]) == 71, row
for table in ('RptqMADQLSource','RptqMADQLQueryNode','RptqMADQLSelectItem','RptqMADQLRelation','RptqMADQLExpression','RptqMADQLOutput'):
    count = db.execute(f'SELECT count(*) FROM "{table}"').fetchone()[0]
    assert count > 0, (table, count)
db.close()
PY

# ------------------------------------------------ refresh + result oracle ---
expect_exit refresh 0 "${MAD}" refresh example.mad --json
expect_exit result 0 "${MAD}" result example.mad --json
assert_python result-multiplicity-exact result.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert [c['name'] for c in d['columns']] == ['InvoiceNumber','InvoiceDate','Product','Quantity','Amount','Email','Review'], d['columns']
rows = d['rows']
assert d['rowCount'] == 7 and len(rows) == 7, rows
expected = [
    ('INV-1001','2026-01-02','Gadget',1,'250.50','a@example.com','Great'),
    ('INV-1001','2026-01-02','Gadget',1,'250.50','a@example.com','Second review'),
    ('INV-1001','2026-01-02','Widget',2,'100.00','a@example.com','Great'),
    ('INV-1001','2026-01-02','Widget',2,'100.00','a@example.com','Second review'),
    ('INV-1002','2026-01-05','Service',1,'75.25','b@example.com','Okay'),
    ('INV-1002','2026-01-05','Widget',5,'250.00','b@example.com','Okay'),
    ('INV-1003','2026-01-06','Widget',1,'50.00',None,None),
]
assert sorted(map(tuple, rows), key=repr) == sorted(expected, key=repr), rows
numbers = [r[0] for r in rows]
assert numbers == sorted(numbers), numbers
inv1 = [r for r in rows if r[0] == 'INV-1001']
assert len(inv1) == 4 and len({tuple(r) for r in inv1}) == 4, inv1
PY
expect_exit export-html 0 "${MAD}" export example.mad --format html --out report.html --cached --json
expect_contains html-decimals '250.50' report.html
expect_exit export-csv 0 "${MAD}" export example.mad --format csv --out report.csv --cached --json
assert_python csv-rows <<'PY'
import csv
rows = list(csv.reader(open('report.csv')))
assert len(rows) == 8, rows
total = sum(int(round(float(r[4]) * 100)) for r in rows[1:] if r[4])
assert total == 107625, total
PY

# ------------------------------------- canonical emit / parse / apply loop --
expect_exit emit 0 "${MAD}" madql emit example.mad --out example.emitted.madql --json
expect_contains emitted-as 'h.InvoiceNumber' example.emitted.madql
expect_contains emitted-aliases 'LEFT OUTER JOIN' example.emitted.madql
expect_contains emitted-order 's.InvoiceNumber ASC' example.emitted.madql
expect_exit apply-noop 0 "${MAD}" madql apply example.emitted.madql --against example.mad --out noop.mad --json
expect_exit emit-noop 0 "${MAD}" madql emit noop.mad --out noop.emitted.madql --json
assert_python second-emission-stable example.emitted.madql noop.emitted.madql <<'PY'
import sys
a = open(sys.argv[1], encoding='utf-8').read()
b = open(sys.argv[2], encoding='utf-8').read()
assert a == b and a.strip().endswith(';'), (a, b)
PY
expect_exit refresh-noop 0 "${MAD}" refresh noop.mad --json
expect_exit result-noop 0 "${MAD}" result noop.mad --json
assert_python noop-rows-identical result.out result-noop.out <<'PY'
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
assert a['columns'] == b['columns'] and a['rows'] == b['rows'], (a, b)
PY
expect_exit apply-stale 7 "${MAD}" madql apply example.emitted.madql --against example.mad --out stale.mad \
	--if-match 0000000000000000000000000000000000000000000000000000000000000000 --json
if [[ -e stale.mad ]]; then fail stale-no-output "stale.mad exists"; else pass stale-no-output; fi
cp example.mad occupied.mad
OCCUPIED_DIGEST="$(digest occupied.mad)"
expect_exit apply-conflict 7 "${MAD}" madql apply example.emitted.madql --against example.mad --out occupied.mad --json
if [[ "$(digest occupied.mad)" == "${OCCUPIED_DIGEST}" ]]; then pass conflict-unchanged; else fail conflict-unchanged "existing destination changed"; fi
expect_exit apply-wrong-document 2 "${MAD}" madql apply example.emitted.madql --against /nonexistent.mad --out x.mad --json

# ------------------------------------------- alias, reorder, predicate edits --
cp example.mad original.mad
ORIGINAL_DIGEST="$(digest original.mad)"
expect_exit layout-base 0 "${MAD}" layout emit example.mad --out base.layout.json --json
python3 -I - <<'PY'
text = open('example.emitted.madql', encoding='utf-8').read()
# Alias rename on the root output, leaving the child field name unchanged.
needle = 's.Amount,'
assert needle in text, text
open('alias.madql', 'w', encoding='utf-8').write(text.replace('    s.InvoiceNumber,\n', '    s.InvoiceNumber AS invoice_number,\n', 1))
# Projection reorder: swap Email and Review in the root SELECT.
assert '    w.Email,\n    w.Review\n' in text, text
open('reorder.madql', 'w', encoding='utf-8').write(
    text.replace('    w.Email,\n    w.Review\n', '    w.Review,\n    w.Email\n', 1))
# Safe predicate on the root query.
marker = '\nORDER BY\n'
assert marker in text, text
open('predicate.madql', 'w', encoding='utf-8').write(
    text.replace(marker, '\nWHERE s.Quantity > 1\n' + marker, 1))
PY
expect_exit apply-alias 0 "${MAD}" madql apply alias.madql --against example.mad --out alias.mad --json
expect_exit refresh-alias 0 "${MAD}" refresh alias.mad --json
expect_exit result-alias 0 "${MAD}" result alias.mad --json
expect_exit layout-alias 0 "${MAD}" layout emit alias.mad --out alias.layout.json --json
assert_python alias-layout-preserved base.layout.json alias.layout.json result.out result-alias.out <<'PY'
import json, sys
a = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))
assert a['sections'] == b['sections'] and a['groups'] == b['groups'], (a['sections'], b['sections'])
ids_a = [(e['id'], e['kind'], e['section'], e['frame']) for e in a['elements']]
ids_b = [(e['id'], e['kind'], e['section'], e['frame']) for e in b['elements']]
assert ids_a == ids_b, (ids_a, ids_b)
fields_a = {f['queryField']: f for f in a['fields']}
fields_b = {f['queryField']: f for f in b['fields']}
assert sorted(fields_a) == sorted(fields_b), (fields_a, fields_b)
renamed = [f for f in b['fields'] if f['key'] == 'invoice_number']
assert renamed and renamed[0]['queryField'] == fields_a[1]['queryField'], fields_b
before = json.load(open(sys.argv[3])); after = json.load(open(sys.argv[4]))
assert [c['name'] for c in after['columns']][0] == 'invoice_number', after['columns']
assert before['rows'] == after['rows'], (before['rows'], after['rows'])
PY
expect_exit apply-reorder 0 "${MAD}" madql apply reorder.madql --against example.mad --out reorder.mad --json
expect_exit refresh-reorder 0 "${MAD}" refresh reorder.mad --json
expect_exit result-reorder 0 "${MAD}" result reorder.mad --json
assert_python reorder-headers result-reorder.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert [c['name'] for c in d['columns']] == ['InvoiceNumber','InvoiceDate','Product','Quantity','Amount','Review','Email'], d['columns']
rows = {tuple(r) for r in d['rows']}
assert len(rows) == 7 and ('INV-1003','2026-01-06','Widget',1,'50.00',None,None) in rows, rows
PY
expect_exit apply-predicate 0 "${MAD}" madql apply predicate.madql --against example.mad --out predicate.mad --json
expect_exit refresh-predicate 0 "${MAD}" refresh predicate.mad --json
expect_exit result-predicate 0 "${MAD}" result predicate.mad --json
assert_python predicate-rows result-predicate.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
rows = [tuple(r) for r in d['rows']]
assert len(rows) == 3, rows
assert all(r[3] > 1 for r in rows), rows
assert {r[0] for r in rows} == {'INV-1001','INV-1002'}, rows
PY

# ---------------------------------------------------- refusals are atomic ---
python3 -I - <<'PY'
text = open('example.emitted.madql', encoding='utf-8').read()
open('removal.madql', 'w', encoding='utf-8').write(text.replace('    w.Email,\n', '', 1))
typechange = text.replace('    s.Quantity,\n', '    s.Quantity AS Quantity,\n', 1)
typechange = typechange.replace('    s.Amount,\n', '    s.Quantity AS Amount,\n', 1)
open('typechange.madql', 'w', encoding='utf-8').write(typechange)
open('sourcechange.madql', 'w', encoding='utf-8').write(
    text.replace('FROM sales.InvoiceHeader AS h', 'FROM web.Customer AS h', 1))
PY
BEFORE_MAD_DIGEST="$(digest example.mad)"
expect_exit apply-removal 6 "${MAD}" madql apply removal.madql --against example.mad --out removal.mad --json
expect_contains removal-code '"code":"E_UNREPRESENTABLE"' apply-removal.out
expect_contains removal-reason '"removed_field_referenced' apply-removal.out
if [[ -e removal.mad ]]; then fail removal-no-output "removal.mad exists"; else pass removal-no-output; fi
expect_exit apply-typechange 6 "${MAD}" madql apply typechange.madql --against example.mad --out typechange.mad --json
expect_contains typechange-code '"code":"E_UNREPRESENTABLE"' apply-typechange.out
expect_contains typechange-reason '"incompatible_type_change' apply-typechange.out
if [[ -e typechange.mad ]]; then fail typechange-no-output "typechange.mad exists"; else pass typechange-no-output; fi
expect_exit apply-sourcechange 6 "${MAD}" madql apply sourcechange.madql --against example.mad --out sourcechange.mad --json
if [[ -e sourcechange.mad ]]; then fail sourcechange-no-output "sourcechange.mad exists"; else pass sourcechange-no-output; fi
if [[ "$(digest example.mad)" == "${BEFORE_MAD_DIGEST}" ]]; then pass failures-preserve-input; else fail failures-preserve-input "input changed"; fi

# -------------------------------------------------------- changed source ---
python3 -I - <<'PY'
import sqlite3
db = sqlite3.connect('sales.sqlite3')
db.execute("UPDATE InvoiceRows SET Amount = 60.55 WHERE InvoiceRowId = 5")
db.commit(); db.close()
PY
expect_exit refresh-changed 0 "${MAD}" refresh example.mad --json
expect_exit result-changed 0 "${MAD}" result example.mad --json
expect_contains changed-source-value '"60.55"' result-changed.out
if grep -qF '"50.00"' result-changed.out; then fail changed-source-stale "stale value remains"; else pass changed-source-stale; fi
python3 -I - <<'PY'
import sqlite3
db = sqlite3.connect('sales.sqlite3')
db.execute("UPDATE InvoiceRows SET Amount = 50.00 WHERE InvoiceRowId = 5")
db.commit(); db.close()
PY

# ---------------------------------------------------------- report groups ---
expect_exit layout-grouped-source 0 "${MAD}" layout emit example.mad --out grouped.layout.json --json
python3 -I - <<'PY'
import json
layout = json.load(open('grouped.layout.json'))
footer = next(s['id'] for s in layout['sections'] if s['type'] == 'report-footer')
next_el = max(e['id'] for e in layout['elements']) + 1
header_id = max(s['id'] for s in layout['sections']) + 1
footer_id = header_id + 1
layout['groups'] = [{'index': 1, 'field': 'InvoiceNumber', 'sections': [header_id, footer_id], 'sort': 0, 'weight': 1}]
layout['sections'] += [
    {'group': 1, 'groupField': 'InvoiceNumber', 'height': 30, 'id': header_id,
     'pageBreak': False, 'type': 'group-header', 'visible': True},
    {'group': 1, 'groupField': 'InvoiceNumber', 'height': 30, 'id': footer_id,
     'pageBreak': False, 'type': 'group-footer', 'visible': True},
]
layout['elements'] += [
    {'id': next_el, 'kind': 'group-key', 'group': 1, 'section': header_id,
     'frame': {'x': 8, 'y': 2, 'width': 200, 'height': 20}, 'style': {'bold': True, 'size': 12}},
    {'id': next_el + 1, 'kind': 'aggregate', 'section': footer_id,
     'frame': {'x': 8, 'y': 2, 'width': 200, 'height': 20},
     'aggregate': {'function': 'sum', 'field': 'Amount', 'scope': 'group', 'group': 1},
     'style': {'size': 10}},
    {'id': next_el + 2, 'kind': 'aggregate', 'section': footer,
     'frame': {'x': 8, 'y': 2, 'width': 200, 'height': 20},
     'aggregate': {'function': 'sum', 'field': 'Amount', 'scope': 'report'},
     'style': {'size': 10}},
]
json.dump(layout, open('grouped.layout.json', 'w'), sort_keys=True)
PY
expect_exit layout-check-grouped 0 "${MAD}" layout check grouped.layout.json --against example.mad --json
expect_exit layout-apply-grouped 0 "${MAD}" layout apply grouped.layout.json --against example.mad --out grouped.mad --json
expect_exit refresh-grouped 0 "${MAD}" refresh grouped.mad --json
expect_exit export-grouped 0 "${MAD}" export grouped.mad --format json-report --out grouped.json --cached --json
assert_python grouped-keeps-details grouped.json <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
bodies = 0; aggs = []
def walk(x):
    global bodies
    if isinstance(x, dict):
        if x.get('type') == 'Body': bodies += len(x.get('rows', []))
        if x.get('kind') == 'Aggregate': aggs.append(x.get('text'))
        for v in x.values(): walk(v)
    elif isinstance(x, list):
        for v in x: walk(v)
walk(d['report'])
assert bodies == 7, bodies
# INV-1001 sum: 250.50*2 + 100.00*2 = 701.00; INV-1002: 75.25 + 250.00 = 325.25; INV-1003: 50.00; total 1076.25.
assert '701.00' in aggs and '325.25' in aggs and '50.00' in aggs, aggs
assert '1076.25' in aggs, aggs
PY
# A layout-only save keeps the structured definition, capability and digest.
expect_exit validate-grouped 0 "${MAD}" validate grouped.mad --json
expect_exit emit-grouped 0 "${MAD}" madql emit grouped.mad --out grouped.emitted.madql --json
assert_python layout-preserves-definition example.emitted.madql grouped.emitted.madql grouped.mad <<'PY'
import bz2, io, json, plistlib, sqlite3, sys, tarfile, tempfile, os
a = open(sys.argv[1], encoding='utf-8').read(); b = open(sys.argv[2], encoding='utf-8').read()
assert a == b, (a, b)
raw = open(sys.argv[3], 'rb').read()
assert raw[:8] == b'MADFILE\x00' and raw[8] == 1 and raw[9] == 0 and raw[10] == 1 and raw[11] == 0, raw[:16]
tar = tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:])))
extracted = tempfile.mkdtemp(); tar.extractall(extracted)
req = plistlib.load(open(os.path.join(extracted, 'requirements.plist'), 'rb'))
assert 'madql-definition' in req['requiredCapabilities'], req
db = sqlite3.connect(os.path.join(extracted, 'StoreContent', 'store.sqlite'))
assert db.execute('PRAGMA user_version').fetchone()[0] == 5
PY

# -------------------------------------------------- shared WITH + grouping ---
cat >"${WORK}/summary.madql" <<'EOF'
WITH
Lines AS (
    SELECT l.InvoiceId AS InvoiceId, l.Product AS Product, l.Amount AS Amount
    FROM sales.InvoiceRows AS l
)
SELECT
    l.Product AS Product,
    SUM(l.Amount) AS TotalAmount,
    COUNT(*) AS LineCount
FROM Lines AS l
GROUP BY l.Product
ORDER BY l.Product ASC;
EOF
expect_exit save-summary 0 "${MAD}" madql save summary.madql --bindings bindings.json --live --out summary.mad --json
expect_exit refresh-summary 0 "${MAD}" refresh summary.mad --json
expect_exit result-summary 0 "${MAD}" result summary.mad --json
assert_python relational-grouping-reduces result-summary.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['rowCount'] == 3, d
names = [c['name'] for c in d['columns']]
assert names == ['Product','TotalAmount','LineCount'], names
rows = {r[0]: (r[1], r[2]) for r in d['rows']}
# Gadget 250.50 x1; Service 75.25 x1; Widget 100.00*2 + 250.00 + 50.00 = 450.00 x4.
assert rows['Gadget'] == ('250.50', 1), rows
assert rows['Service'] == ('75.25', 1), rows
assert rows['Widget'] == ('400.00', 3), rows
PY
expect_exit emit-summary 0 "${MAD}" madql emit summary.mad --out summary.emitted.madql --json
expect_contains summary-emit-with 'WITH' summary.emitted.madql
expect_contains summary-emit-group 'GROUP BY' summary.emitted.madql
expect_exit apply-summary-noop 0 "${MAD}" madql apply summary.emitted.madql --against summary.mad --out summary-noop.mad --json

# --------------------------------- report group keys + row ordering -------
cat >"${WORK}/reportgroup.madql" <<'EOF'
SELECT
    r.Product AS Product,
    r.Quantity AS Quantity,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
REPORT GROUP BY Product ASC
ORDER BY r.Amount DESC;
EOF
expect_exit save-reportgroup 0 "${MAD}" madql save reportgroup.madql --bindings bindings.json --live --out reportgroup.mad --json
expect_exit refresh-reportgroup 0 "${MAD}" refresh reportgroup.mad --json
expect_exit result-reportgroup 0 "${MAD}" result reportgroup.mad --json
assert_python reportgroup-order result-reportgroup.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['rowCount'] == 5, d
assert [[r[0], r[2]] for r in d['rows']] == [
    ['Gadget','250.50'], ['Widget','250.00'], ['Widget','100.00'], ['Service','75.25'], ['Widget','50.00']], d['rows']
PY
expect_exit emit-reportgroup 0 "${MAD}" madql emit reportgroup.mad --out reportgroup.emitted.madql --json
expect_contains reportgroup-emit-group 'REPORT GROUP BY Product ASC' reportgroup.emitted.madql
expect_contains reportgroup-emit-order 'r.Amount DESC' reportgroup.emitted.madql
expect_exit apply-reportgroup-noop 0 "${MAD}" madql apply reportgroup.emitted.madql --against reportgroup.mad --out reportgroup-noop.mad --json

# ----------------------------------------------- typed parameters + scans ---
cat >"${WORK}/parameter.madql" <<'EOF'
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY r.InvoiceRowId ASC;
EOF
expect_exit save-parameter 0 "${MAD}" madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json
PARAM_DIGEST="$(digest parameter.mad)"
expect_exit refresh-param-missing 6 "${MAD}" refresh parameter.mad --json
if [[ "$(digest parameter.mad)" == "${PARAM_DIGEST}" ]]; then pass refresh-missing-preserves-document; else fail refresh-missing-preserves-document "document changed"; fi
expect_exit refresh-param-bad 6 "${MAD}" refresh parameter.mad --param 'minimum="two"' --json
expect_exit refresh-param-unknown 6 "${MAD}" refresh parameter.mad --param minimum=1 --param other=2 --json
expect_exit refresh-param-one 0 "${MAD}" refresh parameter.mad --param minimum=1 --json
expect_exit result-param-one 0 "${MAD}" result parameter.mad --param minimum=1 --json
expect_exit layout-verify-param-ok 0 "${MAD}" layout verify parameter.mad --param minimum=1 --json
expect_exit layout-verify-param-missing 6 "${MAD}" layout verify parameter.mad --json
expect_contains layout-verify-param-missing-code '"code":"E_BINDING"' layout-verify-param-missing.out
expect_exit layout-verify-param-wrong 4 "${MAD}" layout verify parameter.mad --param minimum=2 --json
expect_contains layout-verify-param-wrong-code '"code":"E_GENERATION"' layout-verify-param-wrong.out
expect_exit layout-verify-generation-empty 1 "${MAD}" layout verify parameter.mad --generation "" --param minimum=1 --json
expect_contains layout-verify-generation-empty-code '"code":"E_USAGE"' layout-verify-generation-empty.out
expect_exit refresh-max-rows-invalid 1 "${MAD}" refresh parameter.mad --param minimum=1 --max-rows 0 --json
expect_contains refresh-max-rows-invalid-code '"code":"E_USAGE"' refresh-max-rows-invalid.out
expect_exit export-live-max-age 1 "${MAD}" export parameter.mad --format csv --out live-age.csv --max-age-seconds 10 --param minimum=1 --json
expect_contains export-live-max-age-code '"code":"E_USAGE"' export-live-max-age.out
if [[ -e live-age.csv ]]; then fail export-live-max-age-no-output "live-age.csv exists"; else pass export-live-max-age-no-output; fi
assert_python param-one-rows result-param-one.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['rowCount'] == 5, d
rows = {tuple(r) for r in d['rows']}
assert (1, 'Widget', '100.00') in rows and (2, 'Widget', '250.00') in rows, rows
assert (1, 'Gadget', '250.50') in rows and (2, 'Service', '75.25') in rows and (3, 'Widget', '50.00') in rows, rows
PY
expect_exit result-param-mismatch 4 "${MAD}" result parameter.mad --param minimum=2 --json
expect_exit export-param-one 0 "${MAD}" export parameter.mad --cached --format csv --out param.csv --param minimum=1 --json
expect_exit export-param-mismatch 4 "${MAD}" export parameter.mad --cached --format csv --out param-mismatch.csv --param minimum=2 --json
if [[ -e param-mismatch.csv ]]; then fail export-param-mismatch-no-output "param-mismatch.csv exists"; else pass export-param-mismatch-no-output; fi
expect_exit refresh-param-three 0 "${MAD}" refresh parameter.mad --param minimum=3 --json
expect_exit result-param-three 0 "${MAD}" result parameter.mad --param minimum=3 --json
assert_python param-three-rows result-param-three.out <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['rowCount'] == 1 and d['rows'] == [[2, 'Widget', '250.00']], d
PY
expect_exit emit-parameter 0 "${MAD}" madql emit parameter.mad --out parameter.emitted.madql --json
expect_contains parameter-emit-decl 'PARAMETER minimum INTEGER' parameter.emitted.madql
expect_contains parameter-emit-bind ':minimum' parameter.emitted.madql
expect_exit apply-parameter-noop 0 "${MAD}" madql apply parameter.emitted.madql --against parameter.mad --out parameter-noop.mad --json
# Runtime values never enter the portable document or its shared cache.
assert_python parameter-no-plaintext parameter.mad parameter.emitted.madql bindings.json <<'PY'
import sys
needles = [b'918273645', b'minimum=918273645']
blob = open(sys.argv[1], 'rb').read() + open(sys.argv[2], 'rb').read() + open(sys.argv[3], 'rb').read()
for needle in needles: assert needle not in blob, needle
PY
expect_exit refresh-param-sentinel 0 "${MAD}" refresh parameter.mad --param minimum=918273645 --json
expect_exit result-param-sentinel 0 "${MAD}" result parameter.mad --param minimum=918273645 --json
expect_contains param-sentinel-empty '"rowCount":0' result-param-sentinel.out
assert_python parameter-sentinel-not-persisted parameter.mad <<'PY'
import sys
assert b'918273645' not in open(sys.argv[1], 'rb').read()
PY
expect_exit apply-parameter-noop2 0 "${MAD}" madql apply parameter.emitted.madql --against parameter.mad --out parameter-noop2.mad --json
if [[ "$(digest parameter.mad)" == "${PARAM_DIGEST}" ]]; then pass parameter-input-unchanged; else fail parameter-input-unchanged "parameter apply changed input"; fi

# Strict version-2 receipt validation and keyed parameter identity.
expect_exit inspect-parameter 0 "${MAD}" inspect parameter.mad --json
PARAM_CACHE="$(python3 -I - "${WORK}/inspect-parameter.out" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
assert d["cache"].get("available") is False, d["cache"]
assert d["cache"].get("detail"), d["cache"]
p = d["cache"]["path"]
print(os.path.dirname(p))
PY
)"
assert_python parameter-receipt-shape "${PARAM_CACHE}" <<'PY'
import json, os, re, sys
cache = sys.argv[1]
receipt = json.load(open(os.path.join(cache, "generation.json")))
assert receipt["version"] == 2, receipt.get("version")
assert re.fullmatch(r"[0-9a-f]{64}", receipt["parameterDeclarationDigest"]), receipt
fp = receipt["parameterValueFingerprint"]
assert fp["scheme"] == "MAD-PARAM-VALUES-V1" and fp["algorithm"] == "hmac-sha256", fp
assert re.fullmatch(r"[0-9a-f]{64}", fp["keyId"]) and re.fullmatch(r"[0-9a-f]{64}", fp["digest"]), fp
key = os.path.join(cache, ".publication-param.key")
assert os.path.isfile(key), key
assert os.stat(key).st_mode & 0o077 == 0, oct(os.stat(key).st_mode)
# The key itself and the receipt never contain the runtime sentinel value.
for name in os.listdir(cache):
    path = os.path.join(cache, name)
    if os.path.isfile(path):
        assert b"918273645" not in open(path, "rb").read(), name
PY
python3 -I - "${PARAM_CACHE}/generation.json" "${WORK}/receipt.original" <<'PY'
import shutil, sys
shutil.copyfile(sys.argv[1], sys.argv[2])
PY
mutate_receipt() {
	local name="$1" expected="$2" script="$3"
	python3 -I - "${PARAM_CACHE}/generation.json" "${WORK}/receipt.original" "${script}" <<'PY'
import json, sys
current, original, mode = sys.argv[1], sys.argv[2], sys.argv[3]
receipt = json.load(open(original))
if mode == "float-version":
    text = json.dumps(receipt).replace('"version": 2', '"version": 2.0', 1)
    open(current, "w").write(text)
else:
    if mode == "missing-declaration": receipt.pop("parameterDeclarationDigest", None)
    elif mode == "wrong-scheme": receipt["parameterValueFingerprint"]["scheme"] = "BAD"
    elif mode == "extra-field": receipt["unexpected"] = True
    elif mode == "wrong-declaration": receipt["parameterDeclarationDigest"] = "0" * 64
    elif mode == "old-version":
        receipt["version"] = 1
        receipt.pop("parameterDeclarationDigest", None)
        receipt.pop("parameterValueFingerprint", None)
    elif mode == "future-version": receipt["version"] = 3
    json.dump(receipt, open(current, "w"))
PY
	expect_exit "receipt-${name}" "${expected}" "${MAD}" result parameter.mad --param minimum=918273645 --json
	expect_contains "receipt-${name}-code" '"code":"E_GENERATION"' "${WORK}/receipt-${name}.out"
	python3 -I - "${PARAM_CACHE}/generation.json" "${WORK}/receipt.original" <<'PY'
import shutil, sys
shutil.copyfile(sys.argv[2], sys.argv[1])
PY
}
mutate_receipt float-version 4 float-version
mutate_receipt missing-declaration 4 missing-declaration
mutate_receipt wrong-scheme 4 wrong-scheme
mutate_receipt extra-field 4 extra-field
mutate_receipt wrong-declaration 4 wrong-declaration
mutate_receipt old-version 4 old-version
mutate_receipt future-version 4 future-version
# A missing per-cache key fails closed and leaves the reviewed generation unreadable.
mv "${PARAM_CACHE}/.publication-param.key" "${PARAM_CACHE}/key.moved"
expect_exit result-missing-key 4 "${MAD}" result parameter.mad --param minimum=918273645 --json
expect_contains result-missing-key-code '"code":"E_GENERATION"' result-missing-key.out
mv "${PARAM_CACHE}/key.moved" "${PARAM_CACHE}/.publication-param.key"
expect_exit result-restored-key 0 "${MAD}" result parameter.mad --param minimum=918273645 --json

# Formula preservation, exact-value refusals and generation rollback on the compiled CLI.
FORMULA_APPLY_LOG="${WORK}/madql-apply-formula.log"
if python3 -I "${SCRIPT_DIR}/run-madql-apply-formula-tests.py" --mad "${MAD}" >"${FORMULA_APPLY_LOG}" 2>&1; then
	while IFS= read -r line; do
		case "${line}" in
			"ok   "*) pass "${line#ok   }";;
		esac
	done <"${FORMULA_APPLY_LOG}"
else
	cat "${FORMULA_APPLY_LOG}"
	fail madql-apply-formula-suite "$(tail -5 "${FORMULA_APPLY_LOG}" | tr '\n' ' ')"
fi

if python3 -I "${SCRIPT_DIR}/serve-parameter-identity.py" "${MAD}" >"${WORK}/serve-parameter.out" 2>&1; then
	pass serve-parameter-identity
else
	fail serve-parameter-identity "$(tail -5 "${WORK}/serve-parameter.out")"
fi

echo
echo "MADDOC ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
