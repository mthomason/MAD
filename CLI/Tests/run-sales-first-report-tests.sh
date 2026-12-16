#!/bin/bash
#  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-sales-first-report-tests.sh -- the v6 first editable report, offline.
#
#  A deterministic SQLite source with an integer key, a nullable Unicode label
#  and a declared exact decimal is captured once.  The source is then made
#  inaccessible and every authoring operation runs against the captured schema:
#  check --for-save, madql save, inspect, validate, layout init/apply, and a
#  synthetic preview.  Source opens and secret acquisitions are observed through
#  MAD_CLI_TEST_TRACE and must both be zero.  The saved archives are inspected
#  for credentials, materialized rows and cache files.
#
#  Usage:
#    CLI/Tests/run-sales-first-report-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-sales-first-report-tests.sh
#    MAD_SALES_FIXTURE_DIR=/path CLI/Tests/run-sales-first-report-tests.sh
#
#  With MAD_SALES_FIXTURE_DIR the generated source, program, bindings, schema and
#  Sales.mad are copied there for another platform (the Windows handoff).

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-sales.XXXXXX")"
cleanup() {
	chmod 644 "${WORK}/sales.sqlite3" 2>/dev/null || true
	if [[ ${FAIL} -ne 0 ]] && [[ -n "${MAD_SALES_KEEP:-}" ]]; then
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
	"$@" >"${WORK}/${name}.out" 2>"${WORK}/${name}.err"
	local status=$?
	if [[ ${status} -eq ${expected} ]]; then pass "${name}"; else
		fail "${name}" "exit ${status}, expected ${expected}: $(head -3 "${WORK}/${name}.err" | tr '\n' ' ')"
	fi
}

expect_contains() {
	if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1" "missing '$2' in $3"; fi
}

# ---------------------------------------------------------------- fixture ---
python3 -I - "${WORK}" <<'PY'
import json, os, sqlite3, sys
work = sys.argv[1]
database = os.path.join(work, "sales.sqlite3")
connection = sqlite3.connect(database)
connection.executescript("""
CREATE TABLE sales(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC(12,2));
INSERT INTO sales VALUES (1, 'Café', 40.00);
INSERT INTO sales VALUES (2, NULL, 60.00);
INSERT INTO sales VALUES (3, '日本', 1234.50);
INSERT INTO sales VALUES (4, 'Zürich', 0.00);
""")
connection.commit()
connection.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}},
          open(os.path.join(work, "sales-bindings.json"), "w"))
open(os.path.join(work, "sales.madql"), "w").write(
    "MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
    "  SELECT s.id, s.label, s.amount FROM sales AS s ORDER BY s.id ASC;\n"
    "ROOT sales;\n")
PY
cd "${WORK}"

# ---------------------------------------------------------------- capture ---
export MAD_CLI_TEST_TRACE="${WORK}/trace.tsv"
rm -f "${MAD_CLI_TEST_TRACE}"
expect_exit capture 0 "${MAD}" sources capture --bindings sales-bindings.json \
	--source sales --out sales.schema.json --json
expect_contains capture-complete '"complete":true' capture.out

# The capture trace is the positive control for the observation hook: an empty
# offline trace means nothing only when the same hook just recorded this open.
if grep -q $'^source-open\tsales$' "${MAD_CLI_TEST_TRACE}" 2>/dev/null; then
	pass "trace: capture records the live source open"
else
	fail "trace-positive-control" "capture did not record source-open: $(head -3 "${MAD_CLI_TEST_TRACE}" 2>/dev/null | tr '\n' ' ')"
fi

ORIGINAL_DIGEST="$(python3 -I - "${WORK}/sales.sqlite3" <<'PY2'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY2
)"
# Portable disconnection: move the source out of the path its bindings name and
# prove it is absent.  chmod 000 is neither effective for an administrator nor
# meaningful on Windows.
if mv sales.sqlite3 sales.offline.sqlite3; then pass "disconnect: source moved aside"; else
	fail "disconnect" "the source could not be moved aside"
fi
if [[ ! -e sales.sqlite3 ]]; then pass "disconnect: source absent from its bound path"; else
	fail "disconnect-absent" "the source is still readable at sales.sqlite3"
fi
# Capture is the one operation that legitimately opens the source; the offline
# sequence starts with a clean trace.
rm -f "${MAD_CLI_TEST_TRACE}"

# ---------------------------------------------------- offline authoring ---
expect_exit check-for-save 0 "${MAD}" check sales.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --for-save --json
expect_contains check-saveable '"saveable":true' check-for-save.out
expect_exit save 0 "${MAD}" madql save sales.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --out Sales.mad --json
expect_exit inspect 0 "${MAD}" inspect Sales.mad --json
expect_exit validate 0 "${MAD}" validate Sales.mad --json
expect_exit schema 0 "${MAD}" schema Sales.mad --json
expect_exit describe 0 "${MAD}" describe Sales.mad --json
expect_exit layout-emit-canonical 0 "${MAD}" layout emit Sales.mad \
	--out Sales-canonical.layout.json --json
expect_exit layout-init 0 "${MAD}" layout init Sales.mad --style table --out Sales.layout.json --json

# Add a visible report heading to the generated table layout.
python3 -I - "${WORK}/Sales.layout.json" <<'PY'
import json, sys
path = sys.argv[1]
layout = json.load(open(path))
header = next(section["id"] for section in layout["sections"] if section["type"] == "report-header")
next_id = max(element["id"] for element in layout["elements"]) + 1
layout["elements"].append({
    "id": next_id, "kind": "static-label", "section": header,
    "frame": {"x": 8, "y": 2, "width": 220, "height": 18},
    "style": {"bold": True, "size": 12}, "text": "Sales by Region"})
json.dump(layout, open(path, "w"), sort_keys=True)
PY
expect_exit layout-check 0 "${MAD}" layout check Sales.layout.json --against Sales.mad --json
expect_contains layout-valid '"valid":true' layout-check.out
expect_exit layout-apply 0 "${MAD}" layout apply Sales.layout.json --against Sales.mad \
	--out Sales-Edited.mad --json

cat >"${WORK}/sales.rows.json" <<'EOF'
{"version":1,"columns":[{"key":"s.id","type":"Integer"},{"key":"s.label","type":"String"},{"key":"s.amount","type":"Number"}],
 "rows":[[1,"A deliberately long synthetic label",40.00],[2,null,-5.5],[3,"日本",1234.50]]}
EOF
expect_exit preview 0 "${MAD}" layout preview Sales-Edited.mad --fixture sales.rows.json \
	--out preview.html --json
expect_contains preview-banner 'SAMPLE DATA' preview.html
expect_exit diff-layout 10 "${MAD}" diff Sales.mad Sales-Edited.mad --scope layout --exit-code
expect_exit diff-changed-json 0 "${MAD}" diff Sales.mad Sales-Edited.mad --scope layout --json
expect_contains diff-path 'layouts.0.elements[0].text' diff-changed-json.out
expect_contains diff-before '"before":"Sales"' diff-changed-json.out
expect_contains diff-after '"after":"Sales by Region"' diff-changed-json.out
expect_exit diff-query-same 0 "${MAD}" diff Sales.mad Sales-Edited.mad --scope query --exit-code
expect_exit diff-noop 0 "${MAD}" diff Sales.mad Sales.mad --scope all --exit-code
expect_exit diff-no-exit-flag 0 "${MAD}" diff Sales.mad Sales-Edited.mad --scope layout

# ------------------------------------------------------ offline assertions ---
if [[ ! -s "${MAD_CLI_TEST_TRACE}" ]]; then
	pass "offline: zero source opens and zero secret acquisitions"
else
	fail "offline" "trace recorded: $(cat "${MAD_CLI_TEST_TRACE}" | head -3 | tr '\n' ' ')"
fi
# Restore the source before any export or handoff copy.  The offline sequence
# itself never needed it.
if mv sales.offline.sqlite3 sales.sqlite3; then
	pass "restore: source restored before export"
else
	fail "restore" "the source could not be restored"
fi
CURRENT_DIGEST="$(python3 -I - "${WORK}/sales.sqlite3" <<'PY2'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY2
)"
if [[ "${CURRENT_DIGEST}" == "${ORIGINAL_DIGEST}" ]]; then
	pass "offline: the source bytes are unchanged"
else
	fail "offline-source" "the source changed"
fi

# Report refresh records the source it opens: a positive control for the
# validation trace below.
: >"${MAD_CLI_TEST_TRACE}"
expect_exit export-valid-trace 0 "${MAD}" export Sales-Edited.mad --format csv \
	--out "${WORK}/valid-export.csv" --json
if grep -q $'^source-open\t' "${MAD_CLI_TEST_TRACE}" 2>/dev/null; then
	pass "export refresh trace: a live report export records source-open"
else
	fail "export-refresh-trace" "a live export recorded no source-open"
fi

# Presentation validation runs before a live source is opened: an unsupported
# time zone or an unreadable label catalog is refused without touching source.
: >"${MAD_CLI_TEST_TRACE}"
expect_exit export-invalid-timezone 1 "${MAD}" export Sales-Edited.mad --format csv \
	--out "${WORK}/uncreated-tz/tz.csv" --time-zone America/New_York --json
expect_contains export-invalid-timezone-code '"code":"E_USAGE"' export-invalid-timezone.out
expect_exit export-missing-labels 2 "${MAD}" export Sales-Edited.mad --format csv \
	--out "${WORK}/labels.csv" --labels "${WORK}/missing-labels.json" \
	--report-locale de-DE --json
expect_contains export-missing-labels-code '"code":"E_INPUT"' export-missing-labels.out
if [[ ! -s "${MAD_CLI_TEST_TRACE}" ]]; then
	pass "export validation: no live source open before presentation is validated"
else
	fail "export-validation-trace" "source was opened: $(head -3 "${MAD_CLI_TEST_TRACE}" | tr '\n' ' ')"
fi
if [[ ! -e "${WORK}/uncreated-tz" && ! -e "${WORK}/labels.csv" ]]; then
	pass "export validation: refused exports create no output or directory"
else
	fail "export-validation-output" "a refused export left output or a directory behind"
fi

# -------------------------------------------- semantic round trip (3B) ---
# A predicate-and-sort edit survives save, canonical emit, apply and refresh
# with exact columns, rows, layout identities and a semantic no-op diff.
cat >"${WORK}/sales-roundtrip.madql" <<'EOF'
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.label, s.amount FROM sales AS s
  WHERE s.id >= 1 AND s.amount >= '0.00'
  ORDER BY s.id DESC;
ROOT sales;
EOF
expect_exit roundtrip-check 0 "${MAD}" check sales-roundtrip.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --for-save --json
expect_contains roundtrip-saveable '"saveable":true' roundtrip-check.out
expect_exit roundtrip-save 0 "${MAD}" madql save sales-roundtrip.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --out Sales-Roundtrip.mad --json
expect_exit roundtrip-refresh 0 "${MAD}" refresh Sales-Roundtrip.mad --json
expect_exit roundtrip-result 0 "${MAD}" result Sales-Roundtrip.mad --json
expect_exit roundtrip-layout-before 0 "${MAD}" layout emit Sales-Roundtrip.mad \
	--out roundtrip-before.layout.json --json
expect_exit roundtrip-emit 0 "${MAD}" madql emit Sales-Roundtrip.mad \
	--out sales-roundtrip.emitted.madql --json
expect_contains roundtrip-emit-where "WHERE s.id >= 1 AND s.amount >= '0.00'" sales-roundtrip.emitted.madql
expect_contains roundtrip-emit-order 'ORDER BY s.id DESC' sales-roundtrip.emitted.madql
expect_exit roundtrip-apply 0 "${MAD}" madql apply sales-roundtrip.emitted.madql \
	--against Sales-Roundtrip.mad --out Sales-Roundtrip-applied.mad --json
expect_exit roundtrip-layout-after 0 "${MAD}" layout emit Sales-Roundtrip-applied.mad \
	--out roundtrip-after.layout.json --json
expect_exit roundtrip-diff 0 "${MAD}" diff Sales-Roundtrip.mad Sales-Roundtrip-applied.mad --scope all --exit-code
expect_exit roundtrip-refresh-applied 0 "${MAD}" refresh Sales-Roundtrip-applied.mad --json
expect_exit roundtrip-result-applied 0 "${MAD}" result Sales-Roundtrip-applied.mad --json
if python3 -I - "${WORK}" <<'PYROUNDTRIP'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "roundtrip-result.out")))
after = json.load(open(os.path.join(work, "roundtrip-result-applied.out")))
assert [c["name"] for c in before["columns"]] == ["amount", "id", "label"], before["columns"]
assert before["columns"] == after["columns"], (before["columns"], after["columns"])
before_rows = [tuple(row) for row in before["rows"]]
after_rows = [tuple(row) for row in after["rows"]]
assert before_rows == after_rows, (before_rows, after_rows)
expected = {("0.00", 4, "Zürich"), ("1234.50", 3, "日本"), ("60.00", 2, None), ("40.00", 1, "Café")}
assert len(before_rows) == 4 and set(before_rows) == expected, before_rows
def ids(doc):
    return ([s["id"] for s in doc["sections"]], [e["id"] for e in doc["elements"]])
assert ids(json.load(open(os.path.join(work, "roundtrip-before.layout.json")))) == \
       ids(json.load(open(os.path.join(work, "roundtrip-after.layout.json"))))
PYROUNDTRIP
then pass roundtrip-save-emit-apply-refresh-exact; else fail roundtrip-save-emit-apply-refresh-exact "sales semantic round trip mismatch"; fi

# A modern (candidate-2) program persists as a revision-5 MADQL document:
# save, canonical emit, re-apply and refresh preserve columns, rows and ordering.
cat >"${WORK}/modern-sales.madql" <<'EOF'
SELECT s.id AS sale_id, s.label, s.amount
FROM sales.sales AS s
WHERE s.id <= 3
ORDER BY s.id DESC;
EOF
expect_exit modern-sales-check 0 "${MAD}" check modern-sales.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --for-save --json
expect_contains modern-sales-saveable '"saveable":true' modern-sales-check.out
expect_exit modern-sales-save 0 "${MAD}" madql save modern-sales.madql --bindings sales-bindings.json \
	--snapshot sales.schema.json --out ModernSales.mad --json
expect_contains modern-sales-saved '"madql":true' modern-sales-save.out
expect_exit modern-sales-emit 0 "${MAD}" madql emit ModernSales.mad \
	--out modern-sales.emitted.madql --json
expect_contains modern-sales-emit-as 'AS sale_id' modern-sales.emitted.madql
expect_contains modern-sales-emit-source 'FROM sales.sales AS s' modern-sales.emitted.madql
expect_contains modern-sales-emit-where 'WHERE s.id <= 3' modern-sales.emitted.madql
expect_contains modern-sales-emit-order 's.id DESC' modern-sales.emitted.madql
expect_exit modern-sales-apply 0 "${MAD}" madql apply modern-sales.emitted.madql \
	--against ModernSales.mad --out ModernSales-applied.mad --json
expect_exit modern-sales-refresh 0 "${MAD}" refresh ModernSales-applied.mad --json
expect_exit modern-sales-result 0 "${MAD}" result ModernSales-applied.mad --json
if python3 -I - "${WORK}/modern-sales-result.out" <<'PYMODERN'
import json, sys
result = json.load(open(sys.argv[1]))
assert [c["name"] for c in result["columns"]] == ["sale_id", "label", "amount"], result["columns"]
rows = [tuple(row) for row in result["rows"]]
assert rows == [(3, "日本", "1234.50"), (2, None, "60.00"), (1, "Café", "40.00")], rows
PYMODERN
then pass modern-sales-save-emit-apply-refresh; else fail modern-sales-save-emit-apply-refresh "modern document round trip mismatch"; fi
expect_exit modern-sales-validate 0 "${MAD}" validate ModernSales-applied.mad --json
expect_exit modern-sales-describe 0 "${MAD}" describe ModernSales-applied.mad --json
expect_contains modern-sales-describe-driver '"driver":"madql"' modern-sales-describe.out

# -------------------------------------------------------- archive checks ---
python3 -I - "${WORK}" <<'PY'
import bz2, io, json, os, sqlite3, sys, tarfile, tempfile
work = sys.argv[1]

def store_of(path):
    raw = open(path, "rb").read()
    assert raw[:7] == b"MADFILE", "not a MAD container"
    archive = bz2.decompress(raw[16:])
    tar = tarfile.open(fileobj=io.BytesIO(archive))
    extracted = tempfile.mkdtemp()
    tar.extractall(extracted)
    return os.path.join(extracted, "StoreContent", "store.sqlite"), archive

def check(condition, message):
    if not condition:
        raise SystemExit(message)

store, archive = store_of(os.path.join(work, "Sales.mad"))
connection = sqlite3.connect(store)
tables = [row[0] for row in connection.execute("select name from sqlite_master where type='table'")]
check(not any("cache" in name.lower() or name.lower().startswith("maddatatable") for name in tables),
      "a materialized cache table is present: %s" % tables)
credentials = list(connection.execute("select * from RptqDatabaseCredentals"))
for row in credentials:
    for value in row:
        if isinstance(value, str) and ("password" in value.lower() or "SAMPLE DATA" in value):
            raise SystemExit("credential-bearing value in the archive: %r" % (value,))
described = json.load(open(os.path.join(work, "describe.out")))
outputs = described.get("outputKeys", [])
names = []
for key in outputs:
    for name in ("amount", "id", "label"):
        if key.endswith("\"%s\"" % name):
            names.append(name)
check(names == ["amount", "id", "label"],
      "unexpected ordered outputs: %s" % outputs)

def short_name(key):
    return (key or "").split(".")[-1].strip('"')

# The canonical Sales layout's rendered data-field elements stay in the saved
# projection order (id, label, amount), while its emitted fields array and the
# compiled describe/output/CSV order are amount, id, label.  The table-style
# initializer sorts leaf fields and their header/data elements alphabetically.
canonical_layout = json.load(open(os.path.join(work, "Sales-canonical.layout.json")))
canonical_fields = [short_name(field.get("key")) for field in canonical_layout.get("fields", [])]
canonical_elements = [short_name(element.get("field") or element.get("text"))
                      for element in canonical_layout.get("elements", [])
                      if element.get("kind") == "data-field"]
check(canonical_fields == ["amount", "id", "label"],
      "canonical Sales field list order changed: %s" % canonical_fields)
check(canonical_elements == ["id", "label", "amount"],
      "canonical Sales layout element order changed: %s" % canonical_elements)
table_layout = json.load(open(os.path.join(work, "Sales.layout.json")))
table_page_header = next(section.get("id") for section in table_layout.get("sections", [])
                         if section.get("type") == "page-header")
table_fields = [short_name(field.get("key")) for field in table_layout.get("fields", [])]
table_labels = [short_name(element.get("text")) for element in table_layout.get("elements", [])
                if element.get("kind") == "static-label" and
                element.get("section") == table_page_header]
table_elements = [short_name(element.get("field") or element.get("text"))
                  for element in table_layout.get("elements", [])
                  if element.get("kind") == "data-field"]
check(table_fields == ["amount", "id", "label"],
      "table layout fields are not alphabetical: %s" % table_fields)
check(table_labels == ["amount", "id", "label"],
      "table layout headers are not alphabetical: %s" % table_labels)
check(table_elements == ["amount", "id", "label"],
      "table layout element order is not alphabetical: %s" % table_elements)
check(not any(term in archive for term in (b"Caf\xc3\xa9", "日本".encode(), b"A deliberately long synthetic label")),
      "synthetic or source rows were materialized into the archive")

edited_store, edited_archive = store_of(os.path.join(work, "Sales-Edited.mad"))
edited = sqlite3.connect(edited_store)
texts = [row[0] for row in edited.execute("select text from RptqDocumentElement where text is not null")]
check("Sales by Region" in texts, "the edited heading is missing: %s" % texts)
check(not any(term in edited_archive for term in (b"Caf\xc3\xa9", "日本".encode())),
      "the edited archive contains source rows")
json.dump({"headings": texts, "outputs": outputs}, open(os.path.join(work, "Sales-expected.json"), "w"))
PY
if [[ $? -eq 0 ]]; then pass "archive: portable graph, layout and no credentials or rows"; else
	fail "archive" "archive inspection failed"
fi

# ----------------------------------------------------- Windows handoff ---
# The handoff is verified, not merely copied: the destination must be fresh,
# every artifact must be present and readable, the copied database digest must
# match, and an independent run from that directory must reproduce the four
# rows and their exact decimal scale.
if [[ -n "${MAD_SALES_FIXTURE_DIR:-}" ]]; then
	HANDOFF_DIR="${MAD_SALES_FIXTURE_DIR}"
	HANDOFF_READY=1
	if [[ -e "${HANDOFF_DIR}" ]]; then
		if [[ ! -d "${HANDOFF_DIR}" ]]; then
			fail "handoff-destination" "the destination exists and is not a directory"
			HANDOFF_READY=0
		elif [[ -n "$(ls -A "${HANDOFF_DIR}" 2>/dev/null)" ]]; then
			fail "handoff-destination" "the destination is not a fresh directory"
			HANDOFF_READY=0
		fi
	elif ! mkdir -p "${HANDOFF_DIR}"; then
		fail "handoff-mkdir" "the destination directory could not be created"
		HANDOFF_READY=0
	fi
	if [[ ${HANDOFF_READY} -eq 1 ]]; then
		HANDOFF_FILES="sales.sqlite3 sales-bindings.json sales.madql sales.schema.json Sales.mad Sales-Edited.mad Sales.layout.json sales.rows.json Sales-expected.json"
		COPIES_OK=1
		for name in ${HANDOFF_FILES}; do
			if ! cp "${WORK}/${name}" "${HANDOFF_DIR}/${name}" 2>"${WORK}/handoff-copy-${name}.err"; then
				fail "handoff-copy-${name}" "$(head -2 "${WORK}/handoff-copy-${name}.err" | tr '\n' ' ')"
				COPIES_OK=0
			fi
		done
		if [[ ${COPIES_OK} -eq 1 ]]; then
			pass "handoff: all expected artifacts copied"
			HANDOFF_DIGEST="$(python3 -I - "${HANDOFF_DIR}/sales.sqlite3" <<'PY3'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY3
)"
			if [[ "${HANDOFF_DIGEST}" == "${ORIGINAL_DIGEST}" ]]; then
				pass "handoff: the copied source digest matches"
			else
				fail "handoff-source-digest" "the copied source digest differs"
			fi
			READABLE=1
			for name in ${HANDOFF_FILES}; do
				if [[ ! -s "${HANDOFF_DIR}/${name}" ]] || [[ ! -r "${HANDOFF_DIR}/${name}" ]]; then
					fail "handoff-artifact-${name}" "missing, empty or unreadable"
					READABLE=0
				fi
			done
			[[ ${READABLE} -eq 1 ]] && pass "handoff: every expected artifact is readable"
			# Independent bindings are written in the destination; they do not
			# depend on the authoring work directory or its bindings file.
			python3 -I - "${HANDOFF_DIR}/handoff-bindings.json" <<'PY3'
import json, sys
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}}, open(sys.argv[1], "w"))
PY3
			EXPECTED_CONTENTS="$(printf '%s\n' ${HANDOFF_FILES} handoff-bindings.json | sort)"
			ACTUAL_CONTENTS="$(cd "${HANDOFF_DIR}" && find . -maxdepth 1 -type f -print | sed 's|^\./||' | sort)"
			if [[ "${ACTUAL_CONTENTS}" == "${EXPECTED_CONTENTS}" ]]; then
				pass "handoff: the fresh directory contains no stale artifacts"
			else
				fail "handoff-stale-artifacts" "unexpected contents: $(printf '%s ' ${ACTUAL_CONTENTS})"
			fi
			HANDOFF_PREVIOUS="${PWD}"
			if cd "${HANDOFF_DIR}"; then
				expect_exit handoff-refresh 0 "${MAD}" refresh Sales-Edited.mad --json
				expect_contains handoff-refresh-published '"published":true' "${WORK}/handoff-refresh.out"
				expect_contains handoff-refresh-rows '"rowCount":4' "${WORK}/handoff-refresh.out"
				expect_exit handoff-result 0 "${MAD}" result Sales-Edited.mad --format csv \
					--out handoff-rows.csv
				# Standalone MADQL reads candidate-2 text; run the equivalent
				# single-source projection from stdin without adding a handoff file.
				printf 'SELECT s.id, s.label, s.amount FROM sales.sales AS s ORDER BY s.id ASC;\n' | \
					expect_exit handoff-independent 0 "${MAD}" run - \
						--bindings handoff-bindings.json --format csv --out handoff-baseline.csv
				if [[ -s handoff-rows.csv && -r handoff-rows.csv ]]; then
					pass "handoff: the refreshed result is readable"
				else
					fail "handoff-result-file" "the refreshed result is missing, empty or unreadable"
				fi
				if [[ -s handoff-baseline.csv && -r handoff-baseline.csv ]]; then
					pass "handoff: the independent result is readable"
				else
					fail "handoff-independent-file" "the independent result is missing, empty or unreadable"
				fi
				if python3 -I - "${HANDOFF_DIR}" <<'PY3'
import csv, decimal, os, sys
root = sys.argv[1]
def read_csv(path):
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        names = [name.split(".")[-1].strip('"') for name in header]
        rows = [dict(zip(names, row)) for row in reader]
    return names, rows
document_names, document_rows = read_csv(os.path.join(root, "handoff-rows.csv"))
baseline_names, baseline_rows = read_csv(os.path.join(root, "handoff-baseline.csv"))
assert document_names == ["amount", "id", "label"], document_names
assert baseline_names == ["id", "label", "amount"], baseline_names
document = {int(row["id"]): row for row in document_rows}
baseline = {int(row["id"]): row for row in baseline_rows}
assert sorted(document) == [1, 2, 3, 4], sorted(document)
assert sorted(baseline) == [1, 2, 3, 4], sorted(baseline)
expected_labels = {1: "Café", 2: "", 3: "日本", 4: "Zürich"}
expected_amounts = {1: "40.00", 2: "60.00", 3: "1234.50", 4: "0.00"}
for identifier in (1, 2, 3, 4):
    assert document[identifier]["label"] == expected_labels[identifier], document[identifier]
    assert baseline[identifier]["label"] == expected_labels[identifier], baseline[identifier]
    assert document[identifier]["amount"] == expected_amounts[identifier], document[identifier]
    assert baseline[identifier]["amount"] == expected_amounts[identifier], baseline[identifier]
    assert document[identifier]["label"] == baseline[identifier]["label"]
    assert document[identifier]["amount"] == baseline[identifier]["amount"]
total = sum(decimal.Decimal(row["amount"]) for row in document.values())
assert total == decimal.Decimal("1334.50"), total
print("rows=4 total=%s" % total)
PY3
				then
					pass "handoff: four rows, NULL label, exact amounts and total 1334.50"
				else
					fail "handoff-rows" "the copied result did not match the expected rows"
				fi
				# A profiling build writes its raw profile beside the working
				# directory; it is not a handoff artifact.
				rm -f "${HANDOFF_DIR}"/*.profraw
				expect_exit handoff-invalid-destination 5 "${MAD}" export Sales-Edited.mad \
					--format csv --cached --out "${HANDOFF_DIR}"
				if ! grep -qE '"ok":true|Exported|Wrote' "${WORK}/handoff-invalid-destination.out" \
					"${WORK}/handoff-invalid-destination.err" 2>/dev/null; then
					pass "handoff: an invalid destination fails without a success message"
				else
					fail "handoff-invalid-message" "a success message accompanied the refusal"
				fi
				rm -f "${HANDOFF_DIR}"/*.profraw
				cd "${HANDOFF_PREVIOUS}"
			else
				fail "handoff-cwd" "the copied directory could not be entered"
			fi
			printf 'fixture copied to %s\n' "${HANDOFF_DIR}"
		else
			fail "handoff" "the copy was incomplete; verification skipped"
		fi
	fi
fi

printf '\nexpected source rows (id, label, amount):\n'
printf '  1  Café    40.00\n  2  NULL    60.00\n  3  日本    1234.50\n  4  Zürich  0.00\n'
printf 'MADQ  %d passed, %d failed\n' "${PASS}" "${FAIL}"
[[ ${FAIL} -eq 0 ]]
