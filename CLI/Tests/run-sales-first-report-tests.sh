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

ORIGINAL_DIGEST="$(python3 -I - "${WORK}/sales.sqlite3" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY
)"
chmod 000 sales.sqlite3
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
# The source file is inaccessible to the engine by design; its bytes are read
# back after the mode is restored at the end of the run for the digest check.
chmod 644 sales.sqlite3
CURRENT_DIGEST="$(python3 -I - "${WORK}/sales.sqlite3" <<'PY'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], 'rb').read()).hexdigest())
PY
)"
if [[ "${CURRENT_DIGEST}" == "${ORIGINAL_DIGEST}" ]]; then
	pass "offline: the source bytes are unchanged"
else
	fail "offline-source" "the source changed"
fi
chmod 000 sales.sqlite3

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
check(len(outputs) == 3 and all(any(key.endswith("\"%s\"" % name) for key in outputs)
                                for name in ("amount", "id", "label")),
      "unexpected ordered outputs: %s" % outputs)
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
if [[ -n "${MAD_SALES_FIXTURE_DIR:-}" ]]; then
	mkdir -p "${MAD_SALES_FIXTURE_DIR}"
	cp sales.sqlite3 sales-bindings.json sales.madql sales.schema.json Sales.mad \
		Sales-Edited.mad Sales.layout.json sales.rows.json Sales-expected.json \
		"${MAD_SALES_FIXTURE_DIR}/"
	printf 'fixture copied to %s\n' "${MAD_SALES_FIXTURE_DIR}"
fi

printf '\nexpected source rows (id, label, amount):\n'
printf '  1  Café    40.00\n  2  NULL    60.00\n  3  日本    1234.50\n  4  Zürich  0.00\n'
printf 'MADQ  %d passed, %d failed\n' "${PASS}" "${FAIL}"
[[ ${FAIL} -eq 0 ]]
