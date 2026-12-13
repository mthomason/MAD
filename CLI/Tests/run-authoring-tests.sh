#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-authoring-tests.sh -- the Stage 2 authoring surface.
#
#  One offline SQLite fixture exercises capture, save, inspect, validate,
#  emit/run/apply round trips, layout init/check/apply/verify/preview, labels,
#  semantic diff, a two-document composition, and the reviewed source
#  migration.  It never needs a server and never reads a stored credential.
#
#  Usage:
#    CLI/Tests/run-authoring-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-authoring-tests.sh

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-authoring.XXXXXX")"
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

json_value() {
	# json_value FILE JQ-EXPR
	python3 -I - "$1" "$2" <<'PY'
import json, sys
value = json.load(open(sys.argv[1]))
for part in sys.argv[2].split('.'):
    if part == '': continue
    if part.isdigit(): value = value[int(part)]
    else: value = value[part]
if isinstance(value, bool): print('true' if value else 'false')
elif value is None: print('null')
else: print(value)
PY
}

expect_exit() {
	# expect_exit NAME EXPECTED COMMAND...
	local name="$1" expected="$2"; shift 2
	local output="${WORK}/${name}.out"
	"$@" >"${output}" 2>"${WORK}/${name}.err"
	local status=$?
	if [[ ${status} -eq ${expected} ]]; then pass "${name}"; else
		fail "${name}" "exit ${status}, expected ${expected}: $(head -3 "${WORK}/${name}.err" | tr '\n' ' ')"
	fi
}

expect_contains() {
	# expect_contains NAME NEEDLE FILE
	if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1" "missing '$2' in $3"; fi
}

# ---------------------------------------------------------------- fixture ---
python3 -I - "${WORK}" <<'PY'
import sqlite3, sys, os, json
work = sys.argv[1]
def make(name, sql):
    path = os.path.join(work, name)
    if os.path.exists(path): os.remove(path)
    db = sqlite3.connect(path)
    db.executescript(sql)
    db.commit(); db.close()
make('invoices.sqlite3', '''
CREATE TABLE invoices(id INTEGER, label TEXT, total NUMERIC(10,2));
INSERT INTO invoices VALUES (1, 'Cafe', 40.00), (2, NULL, 60.00);
''')
make('payments.sqlite3', '''
CREATE TABLE payments(id INTEGER, amount NUMERIC(10,2));
INSERT INTO payments VALUES (1, 10.00), (1, 15.00), (3, 0.00);
''')
make('nonfinite.sqlite3', '''
CREATE TABLE measurement(v REAL);
INSERT INTO measurement VALUES (1e999);
''')
json.dump({"invoices": {"driver": "sqlite3", "file": "invoices.sqlite3"}},
          open(os.path.join(work, 'invoices-bindings.json'), 'w'))
json.dump({"payments": {"driver": "sqlite3", "file": "payments.sqlite3"}},
          open(os.path.join(work, 'payments-bindings.json'), 'w'))
json.dump({"nonfinite": {"driver": "sqlite3", "file": "nonfinite.sqlite3"}},
          open(os.path.join(work, 'nonfinite-bindings.json'), 'w'))
PY

cat >"${WORK}/invoices.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i ORDER BY i.id ASC;
ROOT invoices;
EOF
cat >"${WORK}/payments.madql" <<'EOF'
MADQL 1;
SOURCE payments;
QUERY payments ON payments AS
  SELECT p.id, p.amount FROM payments AS p ORDER BY p.id ASC;
ROOT payments;
EOF
cat >"${WORK}/nonfinite.madql" <<'EOF'
MADQL 1;
SOURCE nonfinite;
QUERY nonfinite ON nonfinite AS
  SELECT m.v FROM measurement AS m;
ROOT nonfinite;
EOF

cd "${WORK}"

# ----------------------------------------------------------------- create ---
expect_exit create-empty 0 "${MAD}" create empty.mad --empty --json
expect_exit validate-empty 0 "${MAD}" validate empty.mad --json
expect_exit create-source 0 "${MAD}" create created.mad --driver sqlite3 \
	--file invoices.sqlite3 --json
expect_exit schema-created 0 "${MAD}" schema created.mad --json
expect_contains created-schema '"invoices"' schema-created.out
expect_exit create-existing 7 "${MAD}" create created.mad --empty --json

# --------------------------------------------------------------- capture ---
expect_exit capture-invoices 0 "${MAD}" sources capture --bindings invoices-bindings.json \
	--source invoices --out invoices.schema.json --json
expect_contains capture-complete '"complete":true' capture-invoices.out
expect_exit capture-payments 0 "${MAD}" sources capture --bindings payments-bindings.json \
	--source payments --out payments.schema.json --json

# ------------------------------------------------------------------ save ---
expect_exit save-check 0 "${MAD}" check invoices.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --for-save --json
expect_contains save-check-saveable '"saveable":true' save-check.out
expect_exit save-report 0 "${MAD}" madql save invoices.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --out invoices.mad --json
expect_contains save-live-pending '"liveValidation":"pending"' save-report.out
expect_exit save-payments 0 "${MAD}" madql save payments.madql --bindings payments-bindings.json \
	--snapshot payments.schema.json --out payments.mad --json

# The destination is never replaced silently.
expect_exit save-existing 7 "${MAD}" madql save invoices.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --out invoices.mad --json

# A projection that the stored leaf cannot preserve fails with a span.
cat >"${WORK}/bad.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY bad ON invoices AS
  SELECT i.id, i.total FROM invoices AS i;
ROOT bad;
EOF
expect_exit save-unrepresentable 6 "${MAD}" madql save bad.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --out Bad.mad --json
expect_contains save-diagnostic '"code":"E_UNREPRESENTABLE"' save-unrepresentable.out
if [[ -e Bad.mad ]]; then fail save-no-output "Bad.mad exists"; else pass save-no-output; fi

# ------------------------------------------------------- inspect/refresh ---
expect_exit inspect 0 "${MAD}" inspect invoices.mad --json
expect_contains inspect-standard '"type":"standard"' inspect.out
expect_exit validate 0 "${MAD}" validate invoices.mad --json
expect_exit refresh 0 "${MAD}" refresh invoices.mad --json
expect_exit result-scale 0 "${MAD}" result invoices.mad --json
expect_contains result-decimal '"40.00"' result-scale.out
expect_contains result-null 'null' result-scale.out

# A non-finite source value is refused, not published and not turned into NULL.
expect_exit nonfinite-capture 0 "${MAD}" sources capture --bindings nonfinite-bindings.json \
	--source nonfinite --out nonfinite.schema.json --json
expect_exit nonfinite-save 0 "${MAD}" madql save nonfinite.madql --bindings nonfinite-bindings.json \
	--snapshot nonfinite.schema.json --out nonfinite.mad --json
expect_exit nonfinite-refresh 6 "${MAD}" refresh nonfinite.mad --json
expect_contains nonfinite-code 'E_UNREPRESENTABLE' nonfinite-refresh.out
expect_contains nonfinite-not-published '"published":false' nonfinite-refresh.out
expect_exit nonfinite-no-result 4 "${MAD}" result nonfinite.mad --json

# --------------------------------------------------------- emit and apply ---
expect_exit emit 0 "${MAD}" madql emit invoices.mad --out emitted.madql
expect_exit emit-run 0 "${MAD}" run emitted.madql --bindings invoices-bindings.json --json
expect_exit layout-before 0 "${MAD}" layout emit invoices.mad --out before-id.json --json
expect_exit apply-noop 0 "${MAD}" madql apply emitted.madql --against invoices.mad --out applied.mad --json
expect_exit layout-after 0 "${MAD}" layout emit applied.mad --out after-id.json --json
python3 -I - "${WORK}/before-id.json" "${WORK}/after-id.json" <<'PYID'
import json, sys
before, after = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
def ids(doc):
    return ([s["id"] for s in doc["sections"]], [e["id"] for e in doc["elements"]])
assert ids(before) == ids(after), (ids(before), ids(after))
PYID
if [[ $? -eq 0 ]]; then pass noop-preserves-identities; else fail noop-preserves-identities "layout ids changed"; fi
expect_exit diff-noop 0 "${MAD}" diff invoices.mad applied.mad --scope all --exit-code
expect_contains diff-identical 'identical' diff-noop.out

# A wrong expected digest is a conflict, not a silent overwrite.
expect_exit apply-stale 7 "${MAD}" madql apply emitted.madql --against invoices.mad --out stale.mad \
	--if-match 0000000000000000000000000000000000000000000000000000000000000000 --json
if [[ -e stale.mad ]]; then fail stale-no-output "stale.mad exists"; else pass stale-no-output; fi

# ------------------------------------------------------------------ layout ---
expect_exit layout-init 0 "${MAD}" layout init invoices.mad --style table --out table.layout.json --json
expect_exit layout-check 0 "${MAD}" layout check table.layout.json --against invoices.mad --json
expect_contains layout-valid '"valid":true' layout-check.out
expect_exit layout-apply 0 "${MAD}" layout apply table.layout.json --against invoices.mad \
	--out relaid.mad --json
expect_exit layout-refresh 0 "${MAD}" refresh relaid.mad --json
expect_exit layout-verify 0 "${MAD}" layout verify relaid.mad --json
expect_exit layout-kinds 0 "${MAD}" layout kinds --json
expect_contains layout-kind-aggregate '"kind":"aggregate"' layout-kinds.out

cat >"${WORK}/rows.json" <<'EOF'
{"version":1,"columns":[{"key":"id","type":"Integer"},{"key":"label","type":"String"},{"key":"total","type":"Number"}],
 "rows":[[1,"A deliberately long synthetic label",40.00],[2,null,-5.5]]}
EOF
expect_exit layout-preview 0 "${MAD}" layout preview invoices.mad --fixture rows.json --out preview.html --json
expect_contains preview-banner 'SAMPLE DATA' preview.html

# ------------------------------------------------------------------ labels ---
expect_exit labels-extract 0 "${MAD}" labels extract invoices.mad --report-locale de-DE --out de.json --json
python3 -I - "${WORK}/de.json" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p))
for e in d['entries']:
    e['target'] = 'DE:' + e['source']
json.dump(d, open(p,'w'))
PY
expect_exit labels-check 0 "${MAD}" labels check de.json --against invoices.mad --strict --json
expect_exit labels-export 0 "${MAD}" export invoices.mad --format html --labels de.json \
	--report-locale de-DE --out labels.html --json
expect_contains labels-export-translated 'DE:' labels.html

python3 -I - "${WORK}" <<'PY'
import sqlite3, sys, os, json
work=sys.argv[1]
path=os.path.join(work,'invoices-new.sqlite3')
db=sqlite3.connect(path)
db.executescript("CREATE TABLE invoices(id INTEGER, label TEXT, gross NUMERIC(10,2));"
                 "INSERT INTO invoices VALUES (1,'Cafe',40.00),(2,NULL,60.00);")
db.commit(); db.close()
json.dump({"invoices":{"driver":"sqlite3","file":"invoices-new.sqlite3"}},
          open(os.path.join(work,'invoices-new-bindings.json'),'w'))
PY
expect_exit target-capture 0 "${MAD}" sources capture --bindings invoices-new-bindings.json \
	--source invoices --out invoices-new.schema.json --json
expect_exit sources-compare 0 "${MAD}" sources compare invoices.mad --source invoices \
	--target invoices --bindings invoices-new-bindings.json --snapshot invoices-new.schema.json \
	--out plan.json --json
expect_contains compare-unresolved '"unresolved":1' sources-compare.out
python3 -I - "${WORK}/plan.json" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p))
fields=d['changes'][0]['tables'][0]['fields']
d['changes'][0]['tables'][0]['fields']=[f for f in fields if f.get('decision')!='add']
for f in d['changes'][0]['tables'][0]['fields']:
    if f.get('from')=='total':
        f['decision']='map'; f['to']='gross'; f.pop('candidates',None)
json.dump(d,open(p,'w'))
PY
expect_exit sources-check 0 "${MAD}" sources check plan.json --against invoices.mad \
	--bindings invoices-new-bindings.json --snapshot invoices-new.schema.json --json
expect_exit sources-apply 0 "${MAD}" sources apply plan.json --against invoices.mad \
	--bindings invoices-new-bindings.json --snapshot invoices-new.schema.json --out migrated.mad --json
expect_exit migrated-refresh 0 "${MAD}" refresh migrated.mad --json
expect_exit migrated-result 0 "${MAD}" result migrated.mad --json
expect_contains migrated-column '"name":"gross"' migrated-result.out
expect_exit migrated-layout 0 "${MAD}" layout emit migrated.mad --out migrated.layout.json --json
expect_contains migrated-layout-gross '"gross"' migrated.layout.json
expect_exit migrated-layout-check 0 "${MAD}" layout check migrated.layout.json --against migrated.mad --json
expect_exit migrated-export 0 "${MAD}" export migrated.mad --cached --format html --out migrated.html --json
expect_contains migrated-export-rows '40.00' migrated.html

# -------------------------------------------------------------- compose ---
expect_exit compose-init 0 "${MAD}" compose init --input invoices=invoices.mad \
	--input payments=payments.mad --out compose.json --json
expect_exit compose-unfinished 6 "${MAD}" compose check compose.json --json
python3 -I - "${WORK}/compose.json" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p))
d['nodes']=[{"name":"joined","left":"invoices","right":"payments","kind":"left",
 "on":[{"leftKey":"id","rightKey":"id"}],
 "outputs":[{"input":"invoices","key":"id","as":"invoice_id"},
            {"input":"invoices","key":"total","as":"total"},
            {"input":"payments","key":"amount","as":"amount"}]}]
d['root']='joined'
json.dump(d,open(p,'w'))
PY
expect_exit compose-check 0 "${MAD}" compose check compose.json --json
expect_exit compose-build 0 "${MAD}" compose build compose.json --out combined.mad --json
expect_exit compose-refresh 0 "${MAD}" refresh combined.mad --json
expect_exit compose-result 0 "${MAD}" result combined.mad --json
expect_contains compose-rows '"rowCount":3' compose-result.out
expect_contains compose-null 'null' compose-result.out
expect_exit compose-emit 0 "${MAD}" madql emit combined.mad --out combined.madql
# A structural change to the composed query graph is refused, not ignored.
# Flip the root join kind; the program stays valid but the plan is not the same.
python3 -I - combined.madql changed.madql <<'PYCHANGE'
import sys
text = open(sys.argv[1]).read()
if " LEFT JOIN " in text:
    changed = text.replace(" LEFT JOIN ", " INNER JOIN ", 1)
elif " INNER JOIN " in text:
    changed = text.replace(" INNER JOIN ", " LEFT JOIN ", 1)
else:
    raise SystemExit("no join to change")
open(sys.argv[2], 'w').write(changed)
PYCHANGE
expect_exit compose-structural 6 "${MAD}" madql apply changed.madql --against combined.mad \
	--out structural.mad --json
expect_contains compose-structural-code 'E_UNSUPPORTED' compose-structural.out
if [[ -e structural.mad ]]; then fail compose-structural-no-output "structural.mad exists"; else pass compose-structural-no-output; fi
expect_exit compose-diff 0 "${MAD}" diff combined.mad combined.mad --exit-code

echo
echo "MADAUTHOR $((${PASS})) passed, $((${FAIL})) failed"
[[ ${FAIL} -eq 0 ]]
