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
cleanup() {
	trap - EXIT INT TERM
	rm -rf "${WORK}"
}
trap cleanup EXIT INT TERM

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
# Standalone MADQL now reads the candidate-2 grammar.  The legacy editing
# profile's document text remains covered by emit/apply below; exercise the
# current standalone route with the equivalent candidate-2 program.
cat >"${WORK}/run-current.madql" <<'EOF'
SELECT i.id, i.label, i.total
FROM invoices.invoices AS i
ORDER BY i.id ASC;
EOF
expect_exit emit-run 0 "${MAD}" run run-current.madql --bindings invoices-bindings.json --json
expect_exit layout-before 0 "${MAD}" layout emit invoices.mad --out before-id.json --json
expect_exit apply-noop 0 "${MAD}" madql apply emitted.madql --against invoices.mad --out applied.mad --json
# A single leaf document renamed on disk derives its source binding from the
# document stem; emit and apply must agree on that symbol.
cp invoices.mad renamed.mad
expect_exit renamed-emit 0 "${MAD}" madql emit renamed.mad --out renamed.emitted.madql --json
expect_contains renamed-emit-source 'SOURCE renamed;' renamed.emitted.madql
expect_exit renamed-apply 0 "${MAD}" madql apply renamed.emitted.madql --against renamed.mad --out renamed.applied.mad --json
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
python3 -I - "${WORK}/layout-kinds.out" <<'PYKINDS'
import json, sys
data = json.load(open(sys.argv[1]))
caps = {k["kind"]: k["capabilities"] for k in data["kinds"]}
for supported in ("static-label", "line", "data-field", "aggregate", "barcode", "image", "group-key"):
    assert caps[supported]["render"] is True and caps[supported]["preview"] is True, (supported, caps[supported])
for unsupported in ("formula", "chart", "label-link"):
    assert caps[unsupported]["render"] is False and caps[unsupported]["preview"] is False, (unsupported, caps[unsupported])
PYKINDS
if [[ $? -eq 0 ]]; then pass layout-kinds-render-capabilities; else
	fail layout-kinds-render-capabilities "layout kinds advertised unsupported element rendering"
fi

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

# ------------------------------------------------------- grouped migration ---
# A grouped report is the Stage 2.1 omission: group bands, a group key, and
# group/report aggregates all bind query fields.  Rename both the grouping field
# and the aggregated amount, then prove the same groups, bindings and totals.
python3 -I - "${WORK}" <<'PYGROUP'
import json, os, sqlite3, sys
work = sys.argv[1]
db = sqlite3.connect(os.path.join(work, "grouped-sales.sqlite3"))
db.executescript(
    "CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));"
    "INSERT INTO sales VALUES (1,'North',40.00),(2,'North',2.50),"
    "(3,'South',1234.50),(4,'South',0.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "grouped-sales.sqlite3"}},
          open(os.path.join(work, "grouped-bindings.json"), "w"))
open(os.path.join(work, "grouped.madql"), "w").write(
    "MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
    "  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.region ASC;\n"
    "ROOT sales;\n")
PYGROUP
expect_exit grouped-capture 0 "${MAD}" sources capture --bindings grouped-bindings.json \
	--source sales --out grouped.schema.json --json
expect_exit grouped-save 0 "${MAD}" madql save grouped.madql --bindings grouped-bindings.json \
	--snapshot grouped.schema.json --out Grouped.mad --json
expect_exit grouped-layout-init 0 "${MAD}" layout init Grouped.mad --style table \
	--out grouped-table.json --json
python3 -I - "${WORK}" <<'PYGROUP'
import json, os, sys
work = sys.argv[1]
layout = json.load(open(os.path.join(work, "grouped-table.json")))
detail = next(s["id"] for s in layout["sections"] if s["type"] == "detail")
footer = next(s["id"] for s in layout["sections"] if s["type"] == "report-footer")
next_element = max(e["id"] for e in layout["elements"]) + 1
header_id = max(s["id"] for s in layout["sections"]) + 1
footer_id = header_id + 1
layout["groups"] = [{"index": 1, "field": "s.region",
                     "sections": [header_id, footer_id], "sort": 0, "weight": 1}]
layout["sections"] += [
    {"group": 1, "groupField": "s.region", "height": 44, "id": header_id,
     "pageBreak": False, "type": "group-header", "visible": True},
    {"group": 1, "groupField": "s.region", "height": 44, "id": footer_id,
     "pageBreak": False, "type": "group-footer", "visible": True}]
layout["elements"] += [
    {"id": next_element, "kind": "data-field", "field": "s.region",
     "section": header_id, "frame": {"x": 8, "y": 2, "width": 200, "height": 20},
     "style": {"bold": True, "size": 12}, "text": "[s.region]"},
    {"id": next_element + 1, "kind": "aggregate", "section": footer_id,
     "frame": {"x": 8, "y": 2, "width": 200, "height": 20},
     "aggregate": {"function": "sum", "field": "s.amount", "scope": "group", "group": 1},
     "style": {"size": 10}},
    {"id": next_element + 2, "kind": "aggregate", "section": footer,
     "frame": {"x": 8, "y": 2, "width": 200, "height": 20},
     "aggregate": {"function": "sum", "field": "s.amount", "scope": "report"},
     "style": {"size": 10}}]
json.dump(layout, open(os.path.join(work, "grouped.layout.json"), "w"), sort_keys=True)
PYGROUP
expect_exit grouped-layout-check 0 "${MAD}" layout check grouped.layout.json \
	--against Grouped.mad --json
expect_exit grouped-layout-apply 0 "${MAD}" layout apply grouped.layout.json \
	--against Grouped.mad --out Grouped-Layout.mad --json
expect_exit grouped-layout-refresh 0 "${MAD}" refresh Grouped-Layout.mad --json
expect_contains grouped-refresh-rows '"rowCount":4' grouped-layout-refresh.out
expect_exit grouped-export 0 "${MAD}" export Grouped-Layout.mad --cached --format html \
	--out grouped-before.html --json
python3 -I - "${WORK}" <<'PYGROUP'
import json, os, sys
work = sys.argv[1]
layout = json.load(open(os.path.join(work, "grouped.layout.json")))
groups = layout["groups"]
assert len(groups) == 1 and groups[0]["field"] == "s.region", groups
sections = layout["sections"]
headers = [s for s in sections if s["type"] == "group-header"]
footers = [s for s in sections if s["type"] == "group-footer"]
assert len(headers) == 1 and len(footers) == 1, sections
assert headers[0]["group"] == 1 and footers[0]["group"] == 1
assert headers[0]["groupField"] == "s.region" and footers[0]["groupField"] == "s.region"
elements = layout["elements"]
assert any(e["kind"] == "data-field" and e.get("field") == "s.region" and
           e["section"] == headers[0]["id"] for e in elements)
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.amount" and
           e["aggregate"].get("scope") == "group" and e["aggregate"].get("group") == 1 and
           e["section"] == footers[0]["id"] for e in elements)
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.amount" and
           e["aggregate"].get("scope") == "report" for e in elements)
html = open(os.path.join(work, "grouped-before.html"), encoding="utf-8").read()
assert html.count(">North<") == 3 and html.count(">South<") == 3, html.count(">North<")
assert html.count(">40.00<") == 1 and html.count(">2.50<") == 1
assert html.count(">1234.50<") == 2 and html.count(">0.00<") == 1
assert html.count(">42.50<") == 1, html.count(">42.50<")
assert html.count(">1277.00<") == 1, html.count(">1277.00<")
PYGROUP
if [[ $? -eq 0 ]]; then pass grouped-layout-membership-and-totals; else
	fail grouped-layout-membership-and-totals "grouped layout/rendering mismatch"
fi

# Rename the grouped field and the aggregate input in one reviewed plan.
python3 -I - "${WORK}" <<'PYGROUP'
import json, os, sqlite3, sys
work = sys.argv[1]
db = sqlite3.connect(os.path.join(work, "grouped-new.sqlite3"))
db.executescript(
    "CREATE TABLE sales(id INTEGER PRIMARY KEY, territory TEXT, gross NUMERIC(12,2));"
    "INSERT INTO sales VALUES (1,'North',40.00),(2,'North',2.50),"
    "(3,'South',1234.50),(4,'South',0.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "grouped-new.sqlite3"}},
          open(os.path.join(work, "grouped-new-bindings.json"), "w"))
PYGROUP
expect_exit grouped-target-capture 0 "${MAD}" sources capture \
	--bindings grouped-new-bindings.json --source sales --out grouped-new.schema.json --json
expect_exit grouped-compare 0 "${MAD}" sources compare Grouped-Layout.mad --source 1 \
	--target sales --bindings grouped-new-bindings.json --snapshot grouped-new.schema.json \
	--out grouped-plan.json --json
python3 -I - "${WORK}/grouped-plan.json" <<'PYGROUP'
import json, sys
path = sys.argv[1]
plan = json.load(open(path))
fields = plan["changes"][0]["tables"][0]["fields"]
for field in fields:
    if field.get("from") == "amount":
        field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
    elif field.get("from") == "region":
        field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [f for f in fields if f.get("decision") != "add"]
json.dump(plan, open(path, "w"))
PYGROUP
expect_exit grouped-plan-check 0 "${MAD}" sources check grouped-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_exit grouped-plan-apply 0 "${MAD}" sources apply grouped-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Migrated.mad --json
expect_exit grouped-migrated-refresh 0 "${MAD}" refresh Grouped-Migrated.mad --json
expect_contains grouped-migrated-refresh-rows '"rowCount":4' grouped-migrated-refresh.out
expect_exit grouped-migrated-describe 0 "${MAD}" describe Grouped-Migrated.mad --json
expect_exit grouped-migrated-layout 0 "${MAD}" layout emit Grouped-Migrated.mad \
	--out grouped-migrated.layout.json --json
expect_exit grouped-migrated-export 0 "${MAD}" export Grouped-Migrated.mad --cached \
	--format html --out grouped-after.html --json
expect_contains grouped-migrated-html-north 'North' grouped-after.html
expect_contains grouped-migrated-html-south 'South' grouped-after.html
expect_contains grouped-migrated-html-north-total '42.50' grouped-after.html
expect_contains grouped-migrated-html-south-total '1234.50' grouped-after.html
expect_contains grouped-migrated-html-report-total '1277.00' grouped-after.html
python3 -I - "${WORK}" <<'PYGROUP'
import json, os, sys
work = sys.argv[1]
described = json.load(open(os.path.join(work, "grouped-migrated-describe.out")))
outputs = described.get("outputKeys", [])
names = [key.split(".")[-1].strip('"') for key in outputs]
assert names == ["gross", "id", "territory"], outputs
assert not any(name in ("amount", "region") for key in outputs
               for name in (key.split(".")[-1].strip('"'),))
layout = json.load(open(os.path.join(work, "grouped-migrated.layout.json")))
groups = layout["groups"]
assert len(groups) == 1 and groups[0]["field"] == "s.territory", groups
headers = [s for s in layout["sections"] if s["type"] == "group-header"]
footers = [s for s in layout["sections"] if s["type"] == "group-footer"]
assert len(headers) == 1 and len(footers) == 1
assert headers[0]["group"] == 1 and footers[0]["group"] == 1
assert headers[0]["groupField"] == "s.territory" and footers[0]["groupField"] == "s.territory"
elements = layout["elements"]
assert any(e["kind"] == "data-field" and e.get("field") == "s.territory" and
           e["section"] == headers[0]["id"] for e in elements)
assert any(e["kind"] == "data-field" and e.get("field") == "s.gross" for e in elements)
assert any(e["kind"] == "data-field" and e.get("field") == "s.territory" and
           e["section"] == next(s["id"] for s in layout["sections"] if s["type"] == "detail")
           for e in elements)
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.gross" and
           e["aggregate"].get("scope") == "group" and e["aggregate"].get("group") == 1 and
           e["section"] == footers[0]["id"] for e in elements)
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.gross" and
           e["aggregate"].get("scope") == "report" for e in elements)
assert not any(e.get("field") in ("s.amount", "s.region") or
               (e.get("aggregate") or {}).get("field") in ("s.amount", "s.region")
               for e in elements)
html = open(os.path.join(work, "grouped-after.html"), encoding="utf-8").read()
assert html.count(">North<") == 3 and html.count(">South<") == 3
assert html.count(">40.00<") == 1 and html.count(">2.50<") == 1
assert html.count(">1234.50<") == 2 and html.count(">0.00<") == 1
assert html.count(">42.50<") == 1 and html.count(">1277.00<") == 1
PYGROUP
if [[ $? -eq 0 ]]; then pass grouped-rename-bindings-layout-membership-totals; else
	fail grouped-rename-bindings-layout-membership-totals "grouped migration mismatch"
fi

# ------------------------------------------------------ formula migration ---
# A formula's source is a string, so migration rewrites only tokens confirmed
# against typed query-field identities.  A label-link has no typed field edge
# (only text and url); it is preserved untouched and reported as a limitation.
python3 -I - "${WORK}" <<'PYFORMULA'
import bz2, io, json, os, sqlite3, sys, tarfile
work = sys.argv[1]
base = open(os.path.join(work, "Grouped-Layout.mad"), "rb").read()
header = base[:16]

def insert_elements(target_doc, elements):
    root = os.path.join(work, "fm-" + os.urandom(4).hex())
    os.makedirs(root)
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(base[16:]))) as archive:
        archive.extractall(root)
    db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
    detail_row = db.execute(
        "select r.identifier from RptqDocumentSectionRows r "
        "join RptqDocumentSection s on r.inSection_identifier=s.identifier "
        "where s.type=5 order by r.identifier limit 1").fetchone()[0]
    next_id = db.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0]
    position = db.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0]
    ids = {}
    for spec in elements:
        kind = spec["kind"]
        if kind == "formula":
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementFormula", 4, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["name"], spec["source"]))
        elif kind == "static-label":
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text) "
                "values (?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementLabel", 1, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["text"]))
        elif kind == "label-link":
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text,url) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementLabelLink", 10, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["text"], spec["url"]))
        ids[spec["key"]] = next_id
        next_id += 1
        position += 1
    db.commit(); db.close()
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w:bz2") as archive:
        for name in os.listdir(root):
            archive.add(os.path.join(root, name), arcname=name)
    open(os.path.join(work, target_doc), "wb").write(header + output.getvalue())
    return ids

ids = insert_elements("Grouped-Formula.mad", [
    {"key": "formula", "kind": "formula", "name": "Double Amount", "source": "s.amount * 2"},
    {"key": "link", "kind": "label-link", "text": "Open", "url": "https://example.invalid/report"},
])
json.dump(ids, open(os.path.join(work, "grouped-formula-ids.json"), "w"))

link_ids = insert_elements("Grouped-Link.mad", [
    {"key": "link", "kind": "label-link", "text": "Open", "url": "https://example.invalid/report"},
])
json.dump(link_ids, open(os.path.join(work, "grouped-link-ids.json"), "w"))

expr_ids = insert_elements("Grouped-Expressions.mad", [
    {"key": "if", "kind": "formula", "name": "Amount Formula",
     "source": "IF(s.amount > 0, 'amount', s.amount + 1)"},
    {"key": "quoted", "kind": "formula", "name": "Quoted Formula",
     "source": "ROUND([s].[amount], 2) + \"amount\""},
    {"key": "braces", "kind": "formula", "name": "Brace Formula",
     "source": "{amount} + ${amount} + {s}.{amount} + [amount] + `amount` + \"amount\""},
    {"key": "brace_literal", "kind": "formula", "name": "Brace Literal Comments",
     "source": "'{amount}' + \"${amount}\" /* {amount} */ -- ${amount}\n + {amount} + ${amount} + {amount}"},
    {"key": "noop", "kind": "formula", "name": "amount", "source": "1 + 1"},
    {"key": "static_amount", "kind": "static-label", "text": "amount"},
    {"key": "static_field", "kind": "static-label", "text": "s.amount"},
    {"key": "link", "kind": "label-link", "text": "amount", "url": "https://example.invalid/s.amount"},
])
json.dump(expr_ids, open(os.path.join(work, "grouped-expr-ids.json"), "w"))
PYFORMULA
if [[ $? -eq 0 ]]; then pass grouped-fixtures; else fail grouped-fixtures "formula fixtures could not be built"; fi

# Formula source `s.amount * 2` is rewritten to `s.gross * 2`; the label-link
# is preserved unchanged and named as a limitation warning.
expect_exit grouped-formula-compare 0 "${MAD}" sources compare Grouped-Formula.mad --source 1 \
	--target sales --bindings grouped-new-bindings.json --snapshot grouped-new.schema.json \
	--out grouped-formula-plan.json --json
python3 -I - "${WORK}/grouped-formula-plan.json" <<'PYPLAN'
import json, sys
path = sys.argv[1]
plan = json.load(open(path))
fields = plan["changes"][0]["tables"][0]["fields"]
for field in fields:
    if field.get("from") == "amount":
        field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
    elif field.get("from") == "region":
        field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [f for f in fields if f.get("decision") != "add"]
json.dump(plan, open(path, "w"))
PYPLAN
expect_exit grouped-formula-check 0 "${MAD}" sources check grouped-formula-plan.json \
	--against Grouped-Formula.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains grouped-formula-warning-code '"code":"label-link-not-field-bound"' grouped-formula-check.out
FORMULA_ID="$(json_value "${WORK}/grouped-formula-ids.json" formula)"
LINK_ID="$(json_value "${WORK}/grouped-formula-ids.json" link)"
expect_contains grouped-formula-warning-element "\"element\":${LINK_ID}" grouped-formula-check.out
FORMULA_DIGEST="$(python3 -I - "${WORK}/Grouped-Formula.mad" <<'PYFORMULA'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYFORMULA
)"
expect_exit grouped-formula-apply 0 "${MAD}" sources apply grouped-formula-plan.json \
	--against Grouped-Formula.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Formula-Migrated.mad --json
expect_contains grouped-formula-rewrite '"after":"s.gross * 2"' grouped-formula-apply.out
expect_contains grouped-formula-rewrite-element "\"element\":${FORMULA_ID}" grouped-formula-apply.out
expect_contains grouped-formula-warning-apply '"code":"label-link-not-field-bound"' grouped-formula-apply.out
CURRENT_FORMULA_DIGEST="$(python3 -I - "${WORK}/Grouped-Formula.mad" <<'PYFORMULA'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYFORMULA
)"
if [[ "${CURRENT_FORMULA_DIGEST}" == "${FORMULA_DIGEST}" ]]; then
	pass grouped-formula-input-unchanged
else
	fail grouped-formula-input-unchanged "the migration changed its input"
fi
expect_exit grouped-formula-refresh 0 "${MAD}" refresh Grouped-Formula-Migrated.mad --json
expect_contains grouped-formula-refresh-rows '"rowCount":4' grouped-formula-refresh.out
expect_exit grouped-formula-layout-emit 0 "${MAD}" layout emit Grouped-Formula-Migrated.mad \
	--out grouped-formula-migrated.layout.json --json
expect_exit grouped-formula-export 0 "${MAD}" export Grouped-Formula-Migrated.mad --cached \
	--format html --out grouped-formula-migrated.html --json
python3 -I - "${WORK}" "${FORMULA_ID}" "${LINK_ID}" <<'PYFORMULA'
import json, os, sys
work, formula_id, link_id = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
layout = json.load(open(os.path.join(work, "grouped-formula-migrated.layout.json")))
elements = {e["id"]: e for e in layout["elements"]}
formula = elements[formula_id]
assert formula["kind"] == "formula"
assert formula["formula"]["source"] == "s.gross * 2", formula
assert formula["formula"]["name"] == "Double Amount", formula
link = elements[link_id]
assert link["kind"] == "label-link"
assert link["text"] == "Open" and link["url"] == "https://example.invalid/report", link
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.gross" for e in layout["elements"])
assert any(e["kind"] == "data-field" and e.get("field") == "s.gross" for e in layout["elements"])
html = open(os.path.join(work, "grouped-formula-migrated.html"), encoding="utf-8").read()
assert html.count(">North<") == 3 and html.count(">South<") == 3
assert html.count(">42.50<") == 1 and html.count(">1234.50<") == 2 and html.count(">1277.00<") == 1
PYFORMULA
if [[ $? -eq 0 ]]; then pass grouped-formula-rewrite-layout-values; else
	fail grouped-formula-rewrite-layout-values "formula migration layout/values mismatch"
fi

# Label-link alone is preserved untouched with the limitation warning; the rest
# of the grouped migration still succeeds and renders the same totals.
expect_exit grouped-link-compare 0 "${MAD}" sources compare Grouped-Link.mad --source 1 \
	--target sales --bindings grouped-new-bindings.json --snapshot grouped-new.schema.json \
	--out grouped-link-plan.json --json
python3 -I - "${WORK}/grouped-link-plan.json" <<'PYPLAN'
import json, sys
path = sys.argv[1]
plan = json.load(open(path))
fields = plan["changes"][0]["tables"][0]["fields"]
for field in fields:
    if field.get("from") == "amount":
        field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
    elif field.get("from") == "region":
        field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [f for f in fields if f.get("decision") != "add"]
json.dump(plan, open(path, "w"))
PYPLAN
expect_exit grouped-link-check 0 "${MAD}" sources check grouped-link-plan.json \
	--against Grouped-Link.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains grouped-link-warning '"code":"label-link-not-field-bound"' grouped-link-check.out
LINK_DIGEST="$(python3 -I - "${WORK}/Grouped-Link.mad" <<'PYLINK'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYLINK
)"
expect_exit grouped-link-apply 0 "${MAD}" sources apply grouped-link-plan.json \
	--against Grouped-Link.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Link-Migrated.mad --json
expect_contains grouped-link-apply-warning '"code":"label-link-not-field-bound"' grouped-link-apply.out
CURRENT_LINK_DIGEST="$(python3 -I - "${WORK}/Grouped-Link.mad" <<'PYLINK'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYLINK
)"
if [[ "${CURRENT_LINK_DIGEST}" == "${LINK_DIGEST}" ]]; then
	pass grouped-link-input-unchanged
else
	fail grouped-link-input-unchanged "the migration changed its input"
fi
expect_exit grouped-link-layout-emit 0 "${MAD}" layout emit Grouped-Link-Migrated.mad \
	--out grouped-link-migrated.layout.json --json
expect_exit grouped-link-refresh 0 "${MAD}" refresh Grouped-Link-Migrated.mad --json
expect_exit grouped-link-export 0 "${MAD}" export Grouped-Link-Migrated.mad --cached \
	--format html --out grouped-link-migrated.html --json
python3 -I - "${WORK}" "$(json_value "${WORK}/grouped-link-ids.json" link)" <<'PYLINK'
import json, os, sys
work, link_id = sys.argv[1], int(sys.argv[2])
layout = json.load(open(os.path.join(work, "grouped-link-migrated.layout.json")))
links = [e for e in layout["elements"] if e["kind"] == "label-link"]
assert len(links) == 1 and links[0]["id"] == link_id, links
assert links[0]["text"] == "Open" and links[0]["url"] == "https://example.invalid/report", links
html = open(os.path.join(work, "grouped-link-migrated.html"), encoding="utf-8").read()
assert html.count(">42.50<") == 1 and html.count(">1234.50<") == 2 and html.count(">1277.00<") == 1
PYLINK
if [[ $? -eq 0 ]]; then pass grouped-link-preserved; else fail grouped-link-preserved "label-link text or url changed"; fi

# Token-aware expressions: string literals, quoted identifiers, functions,
# no-op formulas, static labels and formula names coinciding with field names.
expect_exit grouped-expr-compare 0 "${MAD}" sources compare Grouped-Expressions.mad --source 1 \
	--target sales --bindings grouped-new-bindings.json --snapshot grouped-new.schema.json \
	--out grouped-expr-plan.json --json
python3 -I - "${WORK}/grouped-expr-plan.json" <<'PYPLAN'
import json, sys
path = sys.argv[1]
plan = json.load(open(path))
fields = plan["changes"][0]["tables"][0]["fields"]
for field in fields:
    if field.get("from") == "amount":
        field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
    elif field.get("from") == "region":
        field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [f for f in fields if f.get("decision") != "add"]
json.dump(plan, open(path, "w"))
PYPLAN
expect_exit grouped-expr-check 0 "${MAD}" sources check grouped-expr-plan.json \
	--against Grouped-Expressions.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_exit grouped-expr-apply 0 "${MAD}" sources apply grouped-expr-plan.json \
	--against Grouped-Expressions.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Expr-Migrated.mad --json
expect_contains grouped-expr-apply-if '"after":"IF(s.gross > 0, '\''amount'\'', s.gross + 1)"' grouped-expr-apply.out
expect_exit grouped-expr-refresh 0 "${MAD}" refresh Grouped-Expr-Migrated.mad --json
expect_exit grouped-expr-layout-emit 0 "${MAD}" layout emit Grouped-Expr-Migrated.mad \
	--out grouped-expr-migrated.layout.json --json
python3 -I - "${WORK}" <<'PYEXPR'
import json, os, sys
work = sys.argv[1]
ids = json.load(open(os.path.join(work, "grouped-expr-ids.json")))
layout = json.load(open(os.path.join(work, "grouped-expr-migrated.layout.json")))
elements = {e["id"]: e for e in layout["elements"]}
assert elements[ids["if"]]["formula"] == {
    "name": "Amount Formula", "source": "IF(s.gross > 0, 'amount', s.gross + 1)"}, elements[ids["if"]]
assert elements[ids["quoted"]]["formula"] == {
    "name": "Quoted Formula", "source": "ROUND([s].[gross], 2) + \"amount\""}, elements[ids["quoted"]]
assert elements[ids["braces"]]["formula"] == {
    "name": "Brace Formula",
    "source": "{gross} + ${gross} + {s}.{gross} + [gross] + `gross` + \"amount\""}, elements[ids["braces"]]
assert elements[ids["brace_literal"]]["formula"] == {
    "name": "Brace Literal Comments",
    "source": "'{amount}' + \"${amount}\" /* {amount} */ -- ${amount}\n + {gross} + ${gross} + {gross}"}, elements[ids["brace_literal"]]
assert elements[ids["noop"]]["formula"] == {
    "name": "amount", "source": "1 + 1"}, elements[ids["noop"]]
assert elements[ids["static_amount"]]["text"] == "amount"
assert elements[ids["static_field"]]["text"] == "s.amount"
link = elements[ids["link"]]
assert link["text"] == "amount" and link["url"] == "https://example.invalid/s.amount", link
assert any(e["kind"] == "aggregate" and e["aggregate"].get("field") == "s.gross" for e in layout["elements"])
PYEXPR
if [[ $? -eq 0 ]]; then pass grouped-expr-token-aware-and-unrelated; else
	fail grouped-expr-token-aware-and-unrelated "formula token rewrite or unrelated element changed"
fi

# No-op stability: a plan with no table changes leaves the document semantically
# identical, keeps every layout identity and does not rewrite credential data.
expect_exit grouped-expr-noop-compare 0 "${MAD}" sources compare Grouped-Expr-Migrated.mad \
	--source 1 --target sales --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out grouped-expr-noop-plan.json --json
python3 -I - "${WORK}/grouped-expr-noop-plan.json" <<'PYNOOP'
import json, sys
plan = json.load(open(sys.argv[1]))
assert plan["ready"] is True, plan
assert plan["changes"][0]["tables"] == [], plan
PYNOOP
if [[ $? -eq 0 ]]; then pass grouped-noop-plan-ready; else fail grouped-noop-plan-ready "no-op plan is not empty"; fi
expect_exit grouped-noop-check 0 "${MAD}" sources check grouped-expr-noop-plan.json \
	--against Grouped-Expr-Migrated.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
NOOP_DIGEST="$(python3 -I - "${WORK}/Grouped-Expr-Migrated.mad" <<'PYNOOP'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYNOOP
)"
expect_exit grouped-noop-apply 0 "${MAD}" sources apply grouped-expr-noop-plan.json \
	--against Grouped-Expr-Migrated.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Expr-Noop.mad --json
expect_exit grouped-noop-diff 0 "${MAD}" diff Grouped-Expr-Migrated.mad Grouped-Expr-Noop.mad \
	--scope all --exit-code
expect_contains grouped-noop-identical 'identical' grouped-noop-diff.out
NOOP_AFTER="$(python3 -I - "${WORK}/Grouped-Expr-Migrated.mad" <<'PYNOOP'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYNOOP
)"
if [[ "${NOOP_DIGEST}" == "${NOOP_AFTER}" ]]; then
	pass grouped-noop-input-unchanged
else
	fail grouped-noop-input-unchanged "no-op apply changed its input"
fi

# Pre-existing destinations are never replaced, even by a valid plan.
printf 'sentinel destination\n' >"${WORK}/Grouped-Existing.mad"
expect_exit grouped-existing-destination 7 "${MAD}" sources apply grouped-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Existing.mad --json
expect_contains grouped-existing-code 'E_CONFLICT' grouped-existing-destination.out
EXISTING_CONTENT="$(cat "${WORK}/Grouped-Existing.mad")"
if [[ "${EXISTING_CONTENT}" == "sentinel destination" ]]; then
	pass grouped-existing-preserved
else
	fail grouped-existing-preserved "the pre-existing destination changed"
fi

# Stale plan: the plan names Grouped-Layout.mad bytes, not Grouped-Formula.mad.
expect_exit stale-plan-check 6 "${MAD}" sources check grouped-plan.json \
	--against Grouped-Formula.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains stale-plan-diagnostic 'stale-document' stale-plan-check.out
STALE_DIGEST="$(python3 -I - "${WORK}/Grouped-Formula.mad" <<'PYSTALE'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYSTALE
)"
expect_exit stale-plan-apply 6 "${MAD}" sources apply grouped-plan.json \
	--against Grouped-Formula.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Stale-Out.mad --json
expect_contains stale-plan-message 'different document bytes' stale-plan-apply.out
STALE_AFTER="$(python3 -I - "${WORK}/Grouped-Formula.mad" <<'PYSTALE'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYSTALE
)"
if [[ "${STALE_DIGEST}" == "${STALE_AFTER}" && ! -e "${WORK}/Grouped-Stale-Out.mad" ]]; then
	pass stale-plan-no-output-input-unchanged
else
	fail stale-plan-no-output-input-unchanged "stale apply changed input or wrote output"
fi

# A plan naming different bindings bytes is stale; an apply writes nothing and
# leaves both the input document and bindings bytes untouched.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-stale-bindings.json" <<'PYBIND'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["bindingsSha256"] = "0" * 64
json.dump(plan, open(sys.argv[2], "w"))
PYBIND
BIND_LAYOUT_BEFORE="$(python3 -I - "${WORK}/Grouped-Layout.mad" <<'PYDIG'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYDIG
)"
BIND_BYTES_BEFORE="$(python3 -I - "${WORK}/grouped-new-bindings.json" <<'PYDIG'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYDIG
)"
expect_exit stale-bindings-check 6 "${MAD}" sources check grouped-stale-bindings.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains stale-bindings-diagnostic 'stale-bindings' stale-bindings-check.out
expect_exit stale-bindings-apply 6 "${MAD}" sources apply grouped-stale-bindings.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Bindings-Out.mad --json
expect_contains stale-bindings-apply-message 'stale-bindings' stale-bindings-apply.out
BIND_LAYOUT_AFTER="$(python3 -I - "${WORK}/Grouped-Layout.mad" <<'PYDIG'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYDIG
)"
BIND_BYTES_AFTER="$(python3 -I - "${WORK}/grouped-new-bindings.json" <<'PYDIG'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYDIG
)"
if [[ "${BIND_LAYOUT_BEFORE}" == "${BIND_LAYOUT_AFTER}" && \
	"${BIND_BYTES_BEFORE}" == "${BIND_BYTES_AFTER}" && \
	! -e "${WORK}/Grouped-Bindings-Out.mad" ]]; then
	pass stale-bindings-no-output-input-unchanged
else
	fail stale-bindings-no-output-input-unchanged "stale-bindings apply changed input or wrote output"
fi

# The per-change bindings digest and a target binding without --bindings are
# refused by the same stale-bindings rule before any output.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-per-change-bindings.json" <<'PYBIND2'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["changes"][0]["bindingsSha256"] = "0" * 64
json.dump(plan, open(sys.argv[2], "w"))
PYBIND2
expect_exit per-change-bindings-check 6 "${MAD}" sources check grouped-per-change-bindings.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains per-change-bindings-diagnostic 'stale-bindings' per-change-bindings-check.out
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-target-no-bindings.json" <<'PYBIND3'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["changes"][0]["target"] = "synthetic-source"
json.dump(plan, open(sys.argv[2], "w"))
PYBIND3
expect_exit target-without-bindings-check 6 "${MAD}" sources check grouped-target-no-bindings.json \
	--against Grouped-Layout.mad --snapshot grouped-new.schema.json --json
expect_contains target-without-bindings-diagnostic 'stale-bindings' target-without-bindings-check.out

# Boolean JSON values are not valid leaf identifiers.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-boolean-leaf-plan.json" <<'PYBOOL'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["changes"][0]["leaf"] = True
json.dump(plan, open(sys.argv[2], "w"))
PYBOOL
expect_exit boolean-leaf-check 6 "${MAD}" sources check grouped-boolean-leaf-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains boolean-leaf-diagnostic 'unknown-leaf' boolean-leaf-check.out
expect_exit boolean-leaf-apply 6 "${MAD}" sources apply grouped-boolean-leaf-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Boolean-Leaf-Out.mad --json
expect_contains boolean-leaf-apply-diagnostic 'unknown-leaf' boolean-leaf-apply.out
if [[ ! -e "${WORK}/Grouped-Boolean-Leaf-Out.mad" ]]; then
	pass boolean-leaf-no-output
else
	fail boolean-leaf-no-output "boolean-leaf apply wrote output"
fi

# With a valid leaf, a boolean occurrence must reach and fail the occurrence
# rule rather than being coerced to occurrence 1.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-boolean-occurrence-plan.json" <<'PYBOOL2'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["changes"][0]["tables"][0]["occurrence"] = True
json.dump(plan, open(sys.argv[2], "w"))
PYBOOL2
expect_exit boolean-occurrence-check 6 "${MAD}" sources check grouped-boolean-occurrence-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains boolean-occurrence-diagnostic 'unknown-occurrence' boolean-occurrence-check.out
expect_exit boolean-occurrence-apply 6 "${MAD}" sources apply grouped-boolean-occurrence-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Boolean-Occurrence-Out.mad --json
expect_contains boolean-occurrence-apply-diagnostic 'unknown-occurrence' boolean-occurrence-apply.out
if [[ ! -e "${WORK}/Grouped-Boolean-Occurrence-Out.mad" ]]; then
	pass boolean-occurrence-no-output
else
	fail boolean-occurrence-no-output "boolean-occurrence apply wrote output"
fi

# Ambiguous plan mappings are refused before output.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-ambiguous-plan.json" <<'PYAMB'
import json, sys
plan = json.load(open(sys.argv[1]))
for field in plan["changes"][0]["tables"][0]["fields"]:
    if field.get("from") in ("amount", "region"):
        field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [
    f for f in plan["changes"][0]["tables"][0]["fields"] if f.get("decision") != "add"]
json.dump(plan, open(sys.argv[2], "w"))
PYAMB
expect_exit ambiguous-plan-check 6 "${MAD}" sources check grouped-ambiguous-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains ambiguous-plan-diagnostic 'ambiguous-mapping' ambiguous-plan-check.out
expect_exit ambiguous-plan-apply 6 "${MAD}" sources apply grouped-ambiguous-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Ambiguous-Out.mad --json
if [[ ! -e "${WORK}/Grouped-Ambiguous-Out.mad" ]]; then
	pass ambiguous-plan-no-output
else
	fail ambiguous-plan-no-output "ambiguous apply wrote output"
fi

# Dropping a field a layout still binds is a dangling reference with the element
# named; nothing is written and the input bytes stay intact.
python3 -I - "${WORK}/grouped-plan.json" "${WORK}/grouped-drop-plan.json" <<'PYDROP'
import json, sys
plan = json.load(open(sys.argv[1]))
for field in plan["changes"][0]["tables"][0]["fields"]:
    if field.get("from") == "amount":
        field["decision"] = "drop"; field.pop("to", None); field.pop("candidates", None)
    elif field.get("from") == "region":
        field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [
    f for f in plan["changes"][0]["tables"][0]["fields"] if f.get("decision") != "add"]
json.dump(plan, open(sys.argv[2], "w"))
PYDROP
expect_exit drop-referenced-check 6 "${MAD}" sources check grouped-drop-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --json
expect_contains drop-referenced-diagnostic 'dangling-reference' drop-referenced-check.out
expect_exit drop-referenced-apply 6 "${MAD}" sources apply grouped-drop-plan.json \
	--against Grouped-Layout.mad --bindings grouped-new-bindings.json \
	--snapshot grouped-new.schema.json --out Grouped-Drop-Out.mad --json
expect_contains drop-referenced-message 'which the plan drops' drop-referenced-apply.out
expect_contains drop-referenced-element '"element":' drop-referenced-apply.out
if [[ ! -e "${WORK}/Grouped-Drop-Out.mad" ]]; then
	pass drop-referenced-no-output
else
	fail drop-referenced-no-output "drop refusal wrote output"
fi

# Unsupported and dangling formula expressions are refused with the formula
# element id, leave the input untouched, and write no partial output.
python3 -I - "${WORK}" <<'PYBADFIX'
import bz2, io, json, os, sqlite3, sys, tarfile
work = sys.argv[1]
base = open(os.path.join(work, "Grouped-Layout.mad"), "rb").read()
header = base[:16]
specs = {
    "Bad-Syntax.mad": ("syntax", "(s.amount + 1", "Bad Syntax"),
    "Bad-Dangling.mad": ("dangling", "s.amount + s.missing", "Bad Dangling"),
    "Bad-Unknown.mad": ("unknown", "missing", "Bad Unknown"),
    "Bad-SQL.mad": ("sql", "SELECT amount FROM sales", "Bad SQL"),
    "Bad-Brace-Syntax.mad": ("brace", "s.amount + {amount", "Bad Brace"),
    "Bad-Dollar-Brace-Syntax.mad": ("dollar", "s.amount + ${amount", "Bad Dollar Brace"),
}
ids = {}
for name, (key, source, title) in specs.items():
    root = os.path.join(work, "bad-" + name.replace(".", "-"))
    os.makedirs(root)
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(base[16:]))) as archive:
        archive.extractall(root)
    db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
    detail_row = db.execute(
        "select r.identifier from RptqDocumentSectionRows r "
        "join RptqDocumentSection s on r.inSection_identifier=s.identifier "
        "where s.type=5 order by r.identifier limit 1").fetchone()[0]
    next_id = db.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0]
    position = db.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0]
    db.execute(
        "insert into RptqDocumentElement "
        "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
        "values (?,?,?,?,?,?,?,?,?,?)",
        (next_id, "RptqDocumentElementFormula", 4, position, 10.0, "Helvetica Neue",
         detail_row, position, title, source))
    db.commit(); db.close()
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:bz2") as archive:
        for member in os.listdir(root):
            archive.add(os.path.join(root, member), arcname=member)
    open(os.path.join(work, name), "wb").write(header + out.getvalue())
    ids[key] = next_id
json.dump(ids, open(os.path.join(work, "bad-formula-ids.json"), "w"))
PYBADFIX
if [[ $? -eq 0 ]]; then pass bad-formula-fixtures; else fail bad-formula-fixtures "fixture build failed"; fi

python3 -I - "${WORK}" "${MAD}" <<'PYBADPLANS'
import json, os, subprocess, sys
work = sys.argv[1]
mad = sys.argv[2]
env = dict(os.environ)
for name in ("Bad-Syntax", "Bad-Dangling", "Bad-Unknown", "Bad-SQL",
             "Bad-Brace-Syntax", "Bad-Dollar-Brace-Syntax"):
    plan = os.path.join(work, f"{name}.plan.json")
    subprocess.run([mad, "sources", "compare", f"{name}.mad", "--source", "1",
                    "--target", "sales", "--bindings", "grouped-new-bindings.json",
                    "--snapshot", "grouped-new.schema.json", "--out", plan, "--json"],
                   cwd=work, check=True, stdout=subprocess.DEVNULL, env=env)
    data = json.load(open(plan))
    for field in data["changes"][0]["tables"][0]["fields"]:
        if field.get("from") == "amount":
            field["decision"] = "map"; field["to"] = "gross"; field.pop("candidates", None)
        elif field.get("from") == "region":
            field["decision"] = "map"; field["to"] = "territory"; field.pop("candidates", None)
    data["changes"][0]["tables"][0]["fields"] = [
        f for f in data["changes"][0]["tables"][0]["fields"] if f.get("decision") != "add"]
    json.dump(data, open(plan, "w"))
PYBADPLANS
if [[ $? -eq 0 ]]; then pass bad-formula-plans; else fail bad-formula-plans "plan build failed"; fi

for bad in Bad-Syntax Bad-Dangling Bad-Unknown Bad-SQL Bad-Brace-Syntax Bad-Dollar-Brace-Syntax; do
	case "${bad}" in
		Bad-Syntax)  bad_key=syntax ;;
		Bad-Dangling) bad_key=dangling ;;
		Bad-Unknown) bad_key=unknown ;;
		Bad-SQL)     bad_key=sql ;;
		Bad-Brace-Syntax) bad_key=brace ;;
		Bad-Dollar-Brace-Syntax) bad_key=dollar ;;
	esac
	BAD_ID="$(json_value "${WORK}/bad-formula-ids.json" "${bad_key}")"
	BAD_DIGEST="$(python3 -I - "${WORK}/${bad}.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
	expect_exit "${bad}-check" 6 "${MAD}" sources check "${bad}.plan.json" \
		--against "${bad}.mad" --bindings grouped-new-bindings.json \
		--snapshot grouped-new.schema.json --json
	expect_contains "${bad}-check-unsupported" 'E_UNSUPPORTED' "${bad}-check.out"
	expect_contains "${bad}-check-element" "\"element\":${BAD_ID}" "${bad}-check.out"
	expect_exit "${bad}-apply" 6 "${MAD}" sources apply "${bad}.plan.json" \
		--against "${bad}.mad" --bindings grouped-new-bindings.json \
		--snapshot grouped-new.schema.json --out "${bad}-Out.mad" --json
	expect_contains "${bad}-apply-element" "element ${BAD_ID}" "${bad}-apply.out"
	if [[ ! -e "${WORK}/${bad}-Out.mad" ]]; then
		pass "${bad}-no-output"
	else
		fail "${bad}-no-output" "refused apply wrote output"
	fi
	BAD_AFTER="$(python3 -I - "${WORK}/${bad}.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
	if [[ "${BAD_DIGEST}" == "${BAD_AFTER}" ]]; then
		pass "${bad}-input-unchanged"
	else
		fail "${bad}-input-unchanged" "refused apply changed input"
	fi
done

# ------------------------------------------------- multi-table migration ---
# Two query tables with aliases o and r, a join, a predicate with a literal
# cache, a hidden sort key, and repeated field names.  The formula uses both
# aliases so a field-name substitution would rewrite the wrong occurrence; a
# bare field name is ambiguous and must be refused.
python3 -I - "${WORK}" <<'PYMULTI'
import sqlite3, json, os, sys
work = sys.argv[1]
db = sqlite3.connect(os.path.join(work, "multi.sqlite3"))
db.executescript(
    "CREATE TABLE orders(id INTEGER, amount NUMERIC(10,2), region TEXT);"
    "INSERT INTO orders VALUES (1,40.00,'North'),(2,2.50,'North'),(3,1234.50,'South');"
    "CREATE TABLE refunds(id INTEGER, amount NUMERIC(10,2));"
    "INSERT INTO refunds VALUES (1,10.00),(2,1.50),(3,500.00);")
db.commit(); db.close()
json.dump({"orders": {"driver": "sqlite3", "file": "multi.sqlite3"}},
          open(os.path.join(work, "multi-bindings.json"), "w"))
open(os.path.join(work, "multi.madql"), "w").write(
    "MADQL 1;\nSOURCE orders;\nQUERY orders ON orders AS\n"
    "  SELECT o.id, o.amount, o.region FROM orders AS o ORDER BY o.id ASC;\n"
    "ROOT orders;\n")
PYMULTI
expect_exit multi-capture 0 "${MAD}" sources capture --bindings multi-bindings.json \
	--source orders --out multi.schema.json --json
expect_exit multi-save 0 "${MAD}" madql save multi.madql --bindings multi-bindings.json \
	--snapshot multi.schema.json --out Multi-Base.mad --json
python3 -I - "${WORK}" <<'PYMULTI'
import io, os, bz2, tarfile, sqlite3, sys
work = sys.argv[1]
raw = open(os.path.join(work, "Multi-Base.mad"), "rb").read()
header, root = raw[:16], os.path.join(work, "multi-edit")
os.makedirs(root)
with tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:]))) as archive:
    archive.extractall(root)
db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
fields = {(t, n): i for i, t, n in db.execute(
    "select identifier,inTable_identifier,name from RptqDatabaseSchemaField")}
orders_table = db.execute("select identifier from RptqDatabaseSchemaTable where name='orders'").fetchone()[0]
refunds_table = db.execute("select identifier from RptqDatabaseSchemaTable where name='refunds'").fetchone()[0]
qfs = {}
for qfid, sfid in db.execute("select identifier,databaseSchemaField_identifier from RptqQueryField"):
    name = db.execute("select name from RptqDatabaseSchemaField where identifier=?", (sfid,)).fetchone()[0]
    qfs[name] = qfid
next_table = db.execute("select coalesce(max(identifier),0)+1 from RptqQueryTable").fetchone()[0]
next_field = db.execute("select coalesce(max(identifier),0)+1 from RptqQueryField").fetchone()[0]
db.execute("insert into RptqQueryTable (identifier,alias,dropIndex,databaseSchemaTable_identifier,inQuery_identifier,position) "
           "values (?,?,?,?,?,?)", (next_table, "r", 0, refunds_table, 1, 1))
refund_id_qf = next_field
refund_amount_qf = next_field + 1
db.execute("insert into RptqQueryField (identifier,databaseSchemaField_identifier,inQueryTable_identifier) values (?,?,?)",
           (refund_id_qf, fields[(refunds_table, "id")], next_table))
db.execute("insert into RptqQueryField (identifier,databaseSchemaField_identifier,inQueryTable_identifier) values (?,?,?)",
           (refund_amount_qf, fields[(refunds_table, "amount")], next_table))
db.execute("insert into RptqQueryLinks (identifier,fieldLeftID,fieldRightID,tableLeftID,tableRightID,type,"
           "hasLeftField_identifier,hasRightField_identifier,inQuery_identifier) values (1,'id','id','o','r',0,?,?,1)",
           (qfs["id"], refund_id_qf))
db.execute("insert into RptqQueryPredicate (identifier,comparson,leftFieldID,rigthFieldID,"
           "hasLeftField_identifier,hasRightField_identifier,inQuery_identifier) values (1,2,'amount','0',?,NULL,1)",
           (qfs["amount"],))
db.commit(); db.close()
out = io.BytesIO()
with tarfile.open(fileobj=out, mode="w:bz2") as archive:
    for name in os.listdir(root):
        archive.add(os.path.join(root, name), arcname=name)
open(os.path.join(work, "Multi.mad"), "wb").write(header + out.getvalue())
PYMULTI
expect_exit multi-layout-init 0 "${MAD}" layout init Multi.mad --style table --out multi.layout.json --json
expect_exit multi-layout-apply 0 "${MAD}" layout apply multi.layout.json --against Multi.mad \
	--out Multi-Layout.mad --json
python3 -I - "${WORK}" <<'PYMULTI'
import bz2, io, json, os, sqlite3, sys, tarfile
work = sys.argv[1]
base = open(os.path.join(work, "Multi-Layout.mad"), "rb").read()
header = base[:16]

def build(target_doc, elements):
    root = os.path.join(work, "multi-el-" + os.urandom(4).hex())
    os.makedirs(root)
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(base[16:]))) as archive:
        archive.extractall(root)
    db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
    detail_row = db.execute(
        "select r.identifier from RptqDocumentSectionRows r "
        "join RptqDocumentSection s on r.inSection_identifier=s.identifier "
        "where s.type=5 order by r.identifier limit 1").fetchone()[0]
    next_id = db.execute("select coalesce(max(identifier),0)+1 from RptqDocumentElement").fetchone()[0]
    position = db.execute("select coalesce(max(position),0)+1 from RptqDocumentElement").fetchone()[0]
    ids = {}
    for spec in elements:
        if spec["kind"] == "formula":
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,name,source) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementFormula", 4, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["name"], spec["source"]))
        elif spec["kind"] == "static-label":
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text) "
                "values (?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementLabel", 1, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["text"]))
        else:
            db.execute(
                "insert into RptqDocumentElement "
                "(identifier,kind,type,dropIndex,fontsize,fontname,inSectionRow_identifier,position,text,url) "
                "values (?,?,?,?,?,?,?,?,?,?)",
                (next_id, "RptqDocumentElementLabelLink", 10, position, 10.0, "Helvetica Neue",
                 detail_row, position, spec["text"], spec["url"]))
        ids[spec["key"]] = next_id
        next_id += 1
        position += 1
    db.commit(); db.close()
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:bz2") as archive:
        for name in os.listdir(root):
            archive.add(os.path.join(root, name), arcname=name)
    open(os.path.join(work, target_doc), "wb").write(header + out.getvalue())
    return ids

common = [
    {"key": "static_label", "kind": "static-label", "text": "amount"},
    {"key": "link", "kind": "label-link", "text": "amount", "url": "https://example.invalid/o.amount"},
]
ids = build("Multi-Formula.mad", [
    {"key": "formula", "kind": "formula", "name": "Net", "source": "r.amount - o.amount"},
] + common)
json.dump(ids, open(os.path.join(work, "multi-formula-ids.json"), "w"))
amb = build("Multi-Ambiguous.mad", [
    {"key": "formula", "kind": "formula", "name": "Bare", "source": "amount"},
] + common)
json.dump(amb, open(os.path.join(work, "multi-ambiguous-ids.json"), "w"))
# Target database renames fields in both occurrences to different target names.
target = os.path.join(work, "multi-new.sqlite3")
if os.path.exists(target):
    os.remove(target)
db = sqlite3.connect(target)
db.executescript(
    "CREATE TABLE orders(order_id INTEGER, gross NUMERIC(10,2), territory TEXT);"
    "INSERT INTO orders VALUES (1,40.00,'North'),(2,2.50,'North'),(3,1234.50,'South');"
    "CREATE TABLE refunds(credit_id INTEGER, credit NUMERIC(10,2));"
    "INSERT INTO refunds VALUES (1,10.00),(2,1.50),(3,500.00);")
db.commit(); db.close()
json.dump({"orders": {"driver": "sqlite3", "file": "multi-new.sqlite3"}},
          open(os.path.join(work, "multi-new-bindings.json"), "w"))
PYMULTI
expect_exit multi-refresh-source 0 "${MAD}" refresh Multi-Formula.mad --json
expect_exit multi-target-capture 0 "${MAD}" sources capture --bindings multi-new-bindings.json \
	--source orders --out multi-new.schema.json --json
python3 -I - "${WORK}" "${MAD}" <<'PYMULTILP'
import json, os, subprocess, sys
work = sys.argv[1]
mad = sys.argv[2]
env = dict(os.environ)
for name in ("Multi-Formula", "Multi-Ambiguous"):
    plan = os.path.join(work, f"{name}.plan.json")
    subprocess.run([mad, "sources", "compare", f"{name}.mad", "--source", "1",
                    "--target", "orders", "--bindings", "multi-new-bindings.json",
                    "--snapshot", "multi-new.schema.json", "--out", plan, "--json"],
                   cwd=work, check=True, stdout=subprocess.DEVNULL, env=env)
    data = json.load(open(plan))
    for change in data["changes"][0]["tables"]:
        mapping = ({"id": "order_id", "amount": "gross", "region": "territory"}
                   if change["from"][0] == "orders"
                   else {"id": "credit_id", "amount": "credit"})
        for field in change["fields"]:
            old = field.get("from")
            if old in mapping:
                field["decision"] = "map"; field["to"] = mapping[old]
                field.pop("candidates", None)
        change["fields"] = [f for f in change["fields"] if f.get("decision") != "add"]
    json.dump(data, open(plan, "w"))
PYMULTILP
# The bare formula field name matches both tables' old amount column.
MULTI_AMB_ID="$(json_value "${WORK}/multi-ambiguous-ids.json" formula)"
expect_exit multi-ambiguous-check 6 "${MAD}" sources check Multi-Ambiguous.plan.json \
	--against Multi-Ambiguous.mad --bindings multi-new-bindings.json \
	--snapshot multi-new.schema.json --json
expect_contains multi-ambiguous-code 'E_UNSUPPORTED' multi-ambiguous-check.out
expect_contains multi-ambiguous-element "\"element\":${MULTI_AMB_ID}" multi-ambiguous-check.out
expect_contains multi-ambiguous-message 'matches more than one field' multi-ambiguous-check.out
expect_exit multi-ambiguous-apply 6 "${MAD}" sources apply Multi-Ambiguous.plan.json \
	--against Multi-Ambiguous.mad --bindings multi-new-bindings.json \
	--snapshot multi-new.schema.json --out Multi-Ambiguous-Out.mad --json
if [[ ! -e "${WORK}/Multi-Ambiguous-Out.mad" ]]; then
	pass multi-ambiguous-no-output
else
	fail multi-ambiguous-no-output "ambiguous formula apply wrote output"
fi
expect_exit multi-formula-check 0 "${MAD}" sources check Multi-Formula.plan.json \
	--against Multi-Formula.mad --bindings multi-new-bindings.json \
	--snapshot multi-new.schema.json --json
expect_exit multi-formula-apply 0 "${MAD}" sources apply Multi-Formula.plan.json \
	--against Multi-Formula.mad --bindings multi-new-bindings.json \
	--snapshot multi-new.schema.json --out Multi-Out.mad --json
expect_contains multi-formula-rewrite '"after":"r.credit - o.gross"' multi-formula-apply.out
expect_exit multi-out-refresh 0 "${MAD}" refresh Multi-Out.mad --json
expect_contains multi-out-rows '"rowCount":3' multi-out-refresh.out
expect_exit multi-out-layout 0 "${MAD}" layout emit Multi-Out.mad --out multi-out.layout.json --json
expect_exit multi-out-export 0 "${MAD}" export Multi-Out.mad --cached --format html \
	--out multi-out.html --json
python3 -I - "${WORK}" "$(json_value "${WORK}/multi-formula-ids.json" formula)" \
	"$(json_value "${WORK}/multi-formula-ids.json" link)" "$(json_value "${WORK}/multi-formula-ids.json" static_label)" <<'PYMULTI'
import bz2, io, json, os, sqlite3, sys, tarfile
work, formula_id, link_id, label_id = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
layout = json.load(open(os.path.join(work, "multi-out.layout.json")))
fields = {f["key"] for f in layout["fields"]}
assert fields == {"r.credit", "r.credit_id", "o.gross", "o.order_id", "o.territory"}, fields
elements = {e["id"]: e for e in layout["elements"]}
assert elements[formula_id]["formula"]["source"] == "r.credit - o.gross", elements[formula_id]
assert elements[label_id]["text"] == "amount", elements[label_id]
assert elements[link_id]["text"] == "amount", elements[link_id]
assert elements[link_id]["url"] == "https://example.invalid/o.amount", elements[link_id]
assert any(e["kind"] == "data-field" and e.get("field") == "o.gross" for e in layout["elements"])
assert any(e["kind"] == "data-field" and e.get("field") == "r.credit" for e in layout["elements"])
html = open(os.path.join(work, "multi-out.html"), encoding="utf-8").read()
for needle in (">40.00<", ">2.50<", ">1234.50<", ">10.00<", ">1.50<", ">500.00<"):
    assert needle in html, needle
raw = open(os.path.join(work, "Multi-Out.mad"), "rb").read()
root = os.path.join(work, "multi-out-store")
os.makedirs(root)
with tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:]))) as archive:
    archive.extractall(root)
db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
links = db.execute("select fieldLeftID,fieldRightID,tableLeftID,tableRightID,type from RptqQueryLinks").fetchall()
assert links == [("order_id", "credit_id", "o", "r", 0)], links
preds = db.execute("select leftFieldID,rigthFieldID,comparson from RptqQueryPredicate").fetchall()
assert preds == [("gross", "0", 2)], preds
sort_name = db.execute(
    "select s.name from RptqQuerySort q join RptqQueryField f on q.hasField_identifier=f.identifier "
    "join RptqDatabaseSchemaField s on f.databaseSchemaField_identifier=s.identifier").fetchone()[0]
assert sort_name == "order_id", sort_name
tables = sorted(r[0] for r in db.execute("select name from RptqDatabaseSchemaTable"))
assert tables == ["orders", "refunds"], tables
schema_fields = {(t, n) for t, n in db.execute(
    "select t.name, f.name from RptqDatabaseSchemaField f join RptqDatabaseSchemaTable t on f.inTable_identifier=t.identifier")}
assert schema_fields == {("orders", "order_id"), ("orders", "gross"), ("orders", "territory"),
                         ("refunds", "credit_id"), ("refunds", "credit")}, schema_fields
data_field_ids = dict(db.execute(
    "select s.name, e.fieldID from RptqDocumentElement e "
    "join RptqQueryField qf on e.referencesQueryField_identifier=qf.identifier "
    "join RptqDatabaseSchemaField s on qf.databaseSchemaField_identifier=s.identifier "
    "where e.kind='RptqDocumentElementLabelDataField'"))
assert data_field_ids.get("gross") == "o.gross", data_field_ids
assert data_field_ids.get("credit") == "r.credit", data_field_ids
PYMULTI
if [[ $? -eq 0 ]]; then pass multi-table-join-predicate-sort-formula-and-aliases; else
	fail multi-table-join-predicate-sort-formula-and-aliases "multi-table migration mismatch"
fi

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

# ------------------------------------------------- composed parent migration ---
# A composed root projects each child leaf's fields and joins them.  Migrating
# the invoices leaf must rebind the root's projections and join, preserve the
# root's output keys and the payments child (which repeats the name `id`), and
# keep both child layouts and the root layout intact.
expect_exit compose-layout-init 0 "${MAD}" layout init combined.mad --style table \
	--out compose-table.json --json
expect_exit compose-layout-apply 0 "${MAD}" layout apply compose-table.json --against combined.mad \
	--out Combined-Layout.mad --json
expect_exit compose-inspect 0 "${MAD}" inspect Combined-Layout.mad --json
python3 -I - "${WORK}/compose-inspect.out" "${WORK}/compose-query-ids.json" <<'PYCOMPOSE'
import json, sys
inspect = json.load(open(sys.argv[1]))
ids = {q["name"]: q["id"] for q in inspect["document"]["queries"]}
assert set(ids) == {"invoices", "payments", "joined"}, ids
json.dump(ids, open(sys.argv[2], "w"))
PYCOMPOSE
INVOICE_QUERY="$(json_value "${WORK}/compose-query-ids.json" invoices)"
PAYMENT_QUERY="$(json_value "${WORK}/compose-query-ids.json" payments)"
expect_exit compose-root-layout-before 0 "${MAD}" layout emit Combined-Layout.mad \
	--out compose-root-before.layout.json --json
expect_exit compose-child-layout-before 0 "${MAD}" layout emit Combined-Layout.mad \
	--query "${INVOICE_QUERY}" --out compose-child-before.layout.json --json
expect_exit compose-payments-layout-before 0 "${MAD}" layout emit Combined-Layout.mad \
	--query "${PAYMENT_QUERY}" --out compose-payments-before.layout.json --json
python3 -I - "${WORK}" <<'PYCOMPOSE'
import sqlite3, json, os, sys
work = sys.argv[1]
target = os.path.join(work, "invoices-comp-new.sqlite3")
if os.path.exists(target):
    os.remove(target)
db = sqlite3.connect(target)
db.executescript("CREATE TABLE invoices(invoice_key INTEGER, label TEXT, gross NUMERIC(10,2));"
                 "INSERT INTO invoices VALUES (1,'Cafe',40.00),(2,NULL,60.00);")
db.commit(); db.close()
json.dump({"invoices": {"driver": "sqlite3", "file": "invoices-comp-new.sqlite3"}},
          open(os.path.join(work, "invoices-comp-new-bindings.json"), "w"))
PYCOMPOSE
expect_exit compose-target-capture 0 "${MAD}" sources capture \
	--bindings invoices-comp-new-bindings.json --source invoices \
	--out invoices-comp-new.schema.json --json
expect_exit compose-leaf-compare 0 "${MAD}" sources compare Combined-Layout.mad \
	--source invoices --target invoices --bindings invoices-comp-new-bindings.json \
	--snapshot invoices-comp-new.schema.json --out compose-leaf-plan.json --json
python3 -I - "${WORK}/compose-leaf-plan.json" <<'PYCOMPOSE'
import json, sys
path = sys.argv[1]
plan = json.load(open(path))
fields = plan["changes"][0]["tables"][0]["fields"]
mapping = {"id": "invoice_key", "total": "gross"}
for field in fields:
    if field.get("from") in mapping:
        field["decision"] = "map"; field["to"] = mapping[field["from"]]
        field.pop("candidates", None)
plan["changes"][0]["tables"][0]["fields"] = [
    f for f in fields if f.get("decision") != "add"]
json.dump(plan, open(path, "w"))
PYCOMPOSE
expect_exit compose-leaf-check 0 "${MAD}" sources check compose-leaf-plan.json \
	--against Combined-Layout.mad --bindings invoices-comp-new-bindings.json \
	--snapshot invoices-comp-new.schema.json --json
COMPOSE_DIGEST="$(python3 -I - "${WORK}/Combined-Layout.mad" <<'PYCOMPOSE'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYCOMPOSE
)"
expect_exit compose-leaf-apply 0 "${MAD}" sources apply compose-leaf-plan.json \
	--against Combined-Layout.mad --bindings invoices-comp-new-bindings.json \
	--snapshot invoices-comp-new.schema.json --out Combined-Out.mad --json
COMPOSE_AFTER="$(python3 -I - "${WORK}/Combined-Layout.mad" <<'PYCOMPOSE'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYCOMPOSE
)"
if [[ "${COMPOSE_DIGEST}" == "${COMPOSE_AFTER}" ]]; then
	pass compose-leaf-input-unchanged
else
	fail compose-leaf-input-unchanged "leaf migration changed its input"
fi
expect_exit compose-out-refresh 0 "${MAD}" refresh Combined-Out.mad --json
expect_exit compose-out-result 0 "${MAD}" result Combined-Out.mad --json
expect_exit compose-out-root-layout 0 "${MAD}" layout emit Combined-Out.mad \
	--out compose-root-after.layout.json --json
expect_exit compose-out-child-layout 0 "${MAD}" layout emit Combined-Out.mad \
	--query "${INVOICE_QUERY}" --out compose-child-after.layout.json --json
expect_exit compose-out-payments-layout 0 "${MAD}" layout emit Combined-Out.mad \
	--query "${PAYMENT_QUERY}" --out compose-payments-after.layout.json --json
expect_exit compose-out-export 0 "${MAD}" export Combined-Out.mad --cached --format html \
	--out compose-out.html --json
python3 -I - "${WORK}" <<'PYCOMPOSE'
import json, os, sys
work = sys.argv[1]
result = json.load(open(os.path.join(work, "compose-out-result.out")))
columns = {c["key"]: c for c in result["columns"]}
assert list(columns) == ["invoice_id", "total", "amount"], result["columns"]
assert columns["invoice_id"]["name"] == "invoice_key", columns
assert columns["total"]["name"] == "gross", columns
assert columns["amount"]["name"] == "amount", columns
assert result["rowCount"] == 3, result
assert result["rows"] == [[1, "40.00", "10.00"], [1, "40.00", "15.00"], [2, "60.00", None]], result["rows"]

def ids(doc):
    return ([s["id"] for s in doc["sections"]], [e["id"] for e in doc["elements"]])

root_before = json.load(open(os.path.join(work, "compose-root-before.layout.json")))
root_after = json.load(open(os.path.join(work, "compose-root-after.layout.json")))
assert ids(root_before) == ids(root_after), (ids(root_before), ids(root_after))
assert [s["id"] for s in root_before["sections"]] == [s["id"] for s in root_after["sections"]]

child_before = json.load(open(os.path.join(work, "compose-child-before.layout.json")))
child_after = json.load(open(os.path.join(work, "compose-child-after.layout.json")))
assert ids(child_before) == ids(child_after), (ids(child_before), ids(child_after))
before_elements = {e["id"]: e for e in child_before["elements"]}
after_elements = {e["id"]: e for e in child_after["elements"]}
field_changes = {eid: (before_elements[eid].get("field"), after_elements[eid].get("field"))
                 for eid in before_elements if before_elements[eid]["kind"] == "data-field"}
assert any(old == "i.id" and new == "i.invoice_key" for old, new in field_changes.values()), field_changes
assert any(old == "i.total" and new == "i.gross" for old, new in field_changes.values()), field_changes
assert any(old == "i.label" and new == "i.label" for old, new in field_changes.values()), field_changes
for eid, element in before_elements.items():
    if element["kind"] == "static-label":
        assert after_elements[eid]["text"] == element["text"], (eid, element, after_elements[eid])
        assert after_elements[eid]["frame"] == element["frame"]

payments_before = json.load(open(os.path.join(work, "compose-payments-before.layout.json")))
payments_after = json.load(open(os.path.join(work, "compose-payments-after.layout.json")))
for key in ("sections", "groups", "fields", "elements"):
    assert payments_before[key] == payments_after[key], ("the unrelated payments child changed", key)
html = open(os.path.join(work, "compose-out.html"), encoding="utf-8").read()
for needle in (">40.00<", ">60.00<", ">10.00<", ">15.00<"):
    assert needle in html, needle
PYCOMPOSE
if [[ $? -eq 0 ]]; then pass compose-leaf-parent-projection-join-child-layouts; else
	fail compose-leaf-parent-projection-join-child-layouts "composed migration mismatch"
fi

# --------------------------------- modern MADQL document capabilty (3C) ---
# Standalone MADQL text persists as a revision-5 document and round-trips
# through save, canonical emit, re-apply, refresh and validation.
cat >"${WORK}/standalone-select.madql" <<'EOF'
-- a comment before the query
/* and a block comment */
  SELECT
    i.id,
    i.label,
    i.total
  FROM invoices.invoices AS i
  ORDER BY i.id ASC;
EOF
expect_exit standalone-check 0 "${MAD}" check standalone-select.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --for-save --json
expect_contains standalone-check-saveable '"saveable":true' standalone-check.out
expect_exit standalone-save 0 "${MAD}" madql save standalone-select.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out Standalone.mad --json
expect_contains standalone-save-madql '"madql":true' standalone-save.out
expect_exit standalone-emit 0 "${MAD}" madql emit Standalone.mad --out standalone.emitted.madql --json
expect_contains standalone-emit-source 'FROM invoices.invoices AS i' standalone.emitted.madql
expect_contains standalone-emit-order 'i.id ASC' standalone.emitted.madql
expect_exit standalone-apply-noop 0 "${MAD}" madql apply standalone.emitted.madql \
	--against Standalone.mad --out Standalone-noop.mad --json
cat >"${WORK}/standalone-with.madql" <<'EOF'
WITH inv AS (
  SELECT i.id, i.total FROM invoices.invoices AS i
)
SELECT inv.id, inv.total FROM inv ORDER BY inv.id ASC;
EOF
expect_exit standalone-with-save 0 "${MAD}" madql save standalone-with.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out StandaloneWith.mad --json
expect_exit standalone-with-emit 0 "${MAD}" madql emit StandaloneWith.mad \
	--out standalone-with.emitted.madql --json
expect_contains standalone-with-emit-with 'WITH inv AS' standalone-with.emitted.madql
expect_exit standalone-with-refresh 0 "${MAD}" refresh StandaloneWith.mad --json
cp Standalone.mad safe-input.mad
SAFE_DIGEST="$(python3 -I - "${WORK}/safe-input.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
expect_exit standalone-apply 0 "${MAD}" madql apply standalone-select.madql \
	--against safe-input.mad --out Standalone-Applied.mad --json
expect_exit standalone-apply-output 7 "${MAD}" madql apply standalone-select.madql \
	--against safe-input.mad --out Standalone-Applied.mad --json
expect_exit standalone-refresh 0 "${MAD}" refresh Standalone-Applied.mad --json
expect_exit standalone-result 0 "${MAD}" result Standalone-Applied.mad --json
expect_contains standalone-row-count '"rowCount":2' standalone-result.out
expect_contains standalone-row-decimal '"60.00"' standalone-result.out
SAFE_AFTER="$(python3 -I - "${WORK}/safe-input.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
if [[ "${SAFE_DIGEST}" == "${SAFE_AFTER}" ]]; then pass standalone-apply-input-unchanged; else fail standalone-apply-input-unchanged "apply changed its input"; fi

# A live save check certifies saveable for a representable modern program.
expect_exit live-save-profile-check 0 "${MAD}" check standalone-select.madql \
	--bindings invoices-bindings.json --live --for-save --json
expect_contains live-save-profile-saveable '"saveable":true' live-save-profile-check.out

# A leaf cannot persist a renamed output key; refusing beats dropping the alias.
cat >"${WORK}/leaf-alias.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY main ON invoices AS
  SELECT i.id AS invoice_id, i.label, i.total FROM invoices AS i;
ROOT main;
EOF
expect_exit leaf-alias-save 6 "${MAD}" madql save leaf-alias.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --out LeafAlias.mad --json
expect_contains leaf-alias-code '"code":"E_UNREPRESENTABLE"' leaf-alias-save.out
expect_contains leaf-alias-reason '"reason":"not_representable"' leaf-alias-save.out
if [[ -e LeafAlias.mad ]]; then fail leaf-alias-no-output "LeafAlias.mad exists"; else pass leaf-alias-no-output; fi
expect_contains emitted-leaf-alias 'FROM invoices AS i' emitted.madql
expect_contains emitted-leaf-order 'ORDER BY i.id ASC' emitted.madql

# Predicate lowering and emission, including literal quoting and AND terms.
cat >"${WORK}/predicates.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY main ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i
  WHERE i.id >= 1 AND i.label = 'Cafe'
  ORDER BY i.id DESC;
ROOT main;
EOF
expect_exit predicate-save 0 "${MAD}" madql save predicates.madql --bindings invoices-bindings.json \
	--snapshot invoices.schema.json --out Predicates.mad --json
expect_exit predicate-emit 0 "${MAD}" madql emit Predicates.mad --out predicates.emitted.madql --json
expect_contains predicate-emit-where "WHERE i.id >= 1 AND i.label = 'Cafe'" predicates.emitted.madql
expect_contains predicate-emit-order 'ORDER BY i.id DESC' predicates.emitted.madql
expect_exit predicate-apply 0 "${MAD}" madql apply predicates.emitted.madql --against Predicates.mad \
	--out Predicates-applied.mad --json
expect_exit predicate-refresh 0 "${MAD}" refresh Predicates-applied.mad --json
expect_exit predicate-result 0 "${MAD}" result Predicates-applied.mad --json
expect_contains predicate-row-count '"rowCount":1' predicate-result.out
expect_contains predicate-row-cafe '"Cafe"' predicate-result.out
expect_contains predicate-row-total '"40.00"' predicate-result.out

# Composed query: offsets, aliases, joins, output order and sort direction all
# survive save/emit/apply; structural changes are refused without side effects.
cat >"${WORK}/joined.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON payments AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT a.id AS invoice_id, a.total AS total, b.amount AS amount
  FROM inv AS a LEFT JOIN pay AS b ON a.id = b.id
  ORDER BY a.id DESC;
ROOT joined;
EOF
python3 -I - "${WORK}" <<'PYBIND'
import json, os, sys
work = sys.argv[1]
merged = json.load(open(os.path.join(work, "invoices-bindings.json")))
merged.update(json.load(open(os.path.join(work, "payments-bindings.json"))))
json.dump(merged, open(os.path.join(work, "joined-bindings.json"), "w"))
PYBIND
expect_exit joined-save 0 "${MAD}" madql save joined.madql --bindings joined-bindings.json \
	--snapshot invoices.schema.json --snapshot payments.schema.json --out Joined.mad --json
expect_exit joined-emit 0 "${MAD}" madql emit Joined.mad --out joined.emitted.madql --json
expect_contains joined-emit-leaf-alias 'FROM invoices AS i' joined.emitted.madql
expect_contains joined-emit-input-alias 'FROM inv AS a' joined.emitted.madql
expect_contains joined-emit-join-alias 'LEFT JOIN pay AS b ON a.id = b.id' joined.emitted.madql
expect_contains joined-emit-order 'ORDER BY a.id DESC' joined.emitted.madql
expect_contains joined-emit-output 'a.id AS invoice_id' joined.emitted.madql
expect_exit joined-apply-noop 0 "${MAD}" madql apply joined.emitted.madql --against Joined.mad \
	--out Joined-applied.mad --json
expect_exit joined-noop-diff 0 "${MAD}" diff Joined.mad Joined-applied.mad --scope all --exit-code
JOINED_DIGEST="$(python3 -I - "${WORK}/Joined.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
cat >"${WORK}/joined-alias.madql" <<'EOF'
MADQL 1;
SOURCE inv;
SOURCE pay;
QUERY inv ON inv AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON pay AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT z.id AS invoice_id, z.total AS total, b.amount AS amount
  FROM inv AS z LEFT JOIN pay AS b ON z.id = b.id
  ORDER BY z.id DESC;
ROOT joined;
EOF
expect_exit joined-alias-refused 6 "${MAD}" madql apply joined-alias.madql --against Joined.mad \
	--out Joined-Alias.mad --json
expect_contains joined-alias-code '"code":"E_UNSUPPORTED"' joined-alias-refused.out
if [[ -e Joined-Alias.mad ]]; then fail joined-alias-no-output "Joined-Alias.mad exists"; else pass joined-alias-no-output; fi
python3 -I - "${WORK}/joined.emitted.madql" "${WORK}/joined-kind.madql" <<'PYJOIN'
import sys
text = open(sys.argv[1]).read()
assert "LEFT JOIN" in text, text
open(sys.argv[2], "w").write(text.replace("LEFT JOIN", "INNER JOIN", 1))
PYJOIN
expect_exit joined-kind-refused 6 "${MAD}" madql apply joined-kind.madql --against Joined.mad \
	--out Joined-Kind.mad --json
expect_contains joined-kind-code '"code":"E_UNSUPPORTED"' joined-kind-refused.out
if [[ -e Joined-Kind.mad ]]; then fail joined-kind-no-output "Joined-Kind.mad exists"; else pass joined-kind-no-output; fi
cat >"${WORK}/joined-subset.madql" <<'EOF'
MADQL 1;
SOURCE inv;
SOURCE pay;
QUERY inv ON inv AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON pay AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT a.id AS invoice_id, a.total AS total
  FROM inv AS a LEFT JOIN pay AS b ON a.id = b.id
  ORDER BY a.id DESC;
ROOT joined;
EOF
expect_exit joined-subset-refused 6 "${MAD}" madql apply joined-subset.madql --against Joined.mad \
	--out Joined-Subset.mad --json
expect_contains joined-subset-code '"code":"E_UNSUPPORTED"' joined-subset-refused.out
if [[ -e Joined-Subset.mad ]]; then fail joined-subset-no-output "Joined-Subset.mad exists"; else pass joined-subset-no-output; fi
python3 -I - "${WORK}/joined.emitted.madql" "${WORK}/joined-asc.madql" <<'PYJOIN'
import sys
text = open(sys.argv[1]).read()
assert "ORDER BY a.id DESC" in text, text
open(sys.argv[2], "w").write(text.replace("ORDER BY a.id DESC", "ORDER BY a.id ASC", 1))
PYJOIN
expect_exit joined-sort-apply 0 "${MAD}" madql apply joined-asc.madql --against Joined.mad \
	--out Joined-asc.mad --json
expect_exit joined-sort-emit 0 "${MAD}" madql emit Joined-asc.mad --out joined-asc.emitted.madql --json
expect_contains joined-sort-direction 'ORDER BY a.id ASC' joined-asc.emitted.madql
cat >"${WORK}/joined-multisort.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON payments AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT a.id AS invoice_id, a.total AS total, b.amount AS amount
  FROM inv AS a LEFT JOIN pay AS b ON a.id = b.id
  ORDER BY a.id DESC, b.amount ASC;
ROOT joined;
EOF
expect_exit joined-multisort-save 6 "${MAD}" madql save joined-multisort.madql \
	--bindings joined-bindings.json --snapshot invoices.schema.json \
	--snapshot payments.schema.json --out Joined-MultiSort.mad --json
expect_contains joined-multisort-code '"code":"E_UNREPRESENTABLE"' joined-multisort-save.out
if [[ -e Joined-MultiSort.mad ]]; then fail joined-multisort-no-output "Joined-MultiSort.mad exists"; else pass joined-multisort-no-output; fi
expect_exit joined-multisort-apply 6 "${MAD}" madql apply joined-multisort.madql --against Joined.mad \
	--out Joined-MultiSort-Applied.mad --json
if [[ -e Joined-MultiSort-Applied.mad ]]; then fail joined-multisort-apply-no-output "output exists"; else pass joined-multisort-apply-no-output; fi
JOINED_AFTER="$(python3 -I - "${WORK}/Joined.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
if [[ "${JOINED_DIGEST}" == "${JOINED_AFTER}" ]]; then pass joined-refusals-input-unchanged; else fail joined-refusals-input-unchanged "refused apply changed Joined.mad"; fi

# Join kind preserves in save/emit for all four supported kinds.
python3 -I - "${WORK}" <<'PYJOINKINDS'
import os, sys
work = sys.argv[1]
base = open(os.path.join(work, "joined.madql")).read()
for keyword in ("INNER JOIN", "LEFT JOIN", "RIGHT JOIN", "FULL JOIN"):
    name = keyword.split()[0]
    open(os.path.join(work, f"joined-{name}.madql"), "w").write(
        base.replace("LEFT JOIN", keyword, 1))
PYJOINKINDS
for kind in INNER LEFT RIGHT FULL; do
	if [[ "${kind}" == "LEFT" ]]; then expected="LEFT JOIN"; else expected="${kind} JOIN"; fi
	expect_exit "joined-kind-${kind}-save" 0 "${MAD}" madql save "joined-${kind}.madql" \
		--bindings joined-bindings.json --snapshot invoices.schema.json \
		--snapshot payments.schema.json --out "Joined-${kind}.mad" --json
	expect_exit "joined-kind-${kind}-emit" 0 "${MAD}" madql emit "Joined-${kind}.mad" \
		--out "joined-${kind}.emitted.madql" --json
	expect_contains "joined-kind-${kind}-preserved" "${expected}" "joined-${kind}.emitted.madql"
done

# Reversed ON operands must not invert which side a LEFT JOIN preserves.
cat >"${WORK}/joined-reversed.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON payments AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT b.id AS payment_id, b.amount AS amount, a.total AS total
  FROM pay AS b LEFT JOIN inv AS a ON a.id = b.id;
ROOT joined;
EOF
expect_exit joined-reversed-save 0 "${MAD}" madql save joined-reversed.madql \
	--bindings joined-bindings.json --snapshot invoices.schema.json \
	--snapshot payments.schema.json --out Joined-Reversed.mad --json
expect_exit joined-reversed-refresh 0 "${MAD}" refresh Joined-Reversed.mad --json
expect_exit joined-reversed-result 0 "${MAD}" result Joined-Reversed.mad --json
expect_contains joined-reversed-rowcount '"rowCount":3' joined-reversed-result.out
expect_contains joined-reversed-left-row '[3,"0.00",null]' joined-reversed-result.out
expect_exit joined-reversed-emit 0 "${MAD}" madql emit Joined-Reversed.mad \
	--out joined-reversed.emitted.madql --json
expect_exit joined-reversed-apply 0 "${MAD}" madql apply joined-reversed.emitted.madql \
	--against Joined-Reversed.mad --out Joined-Reversed-applied.mad --json
expect_exit joined-reversed-noop 0 "${MAD}" diff Joined-Reversed.mad Joined-Reversed-applied.mad \
	--scope all --exit-code

# ---------------------------------------- persistence round trip (3B) ---
# A supported program lowers, emits, re-applies and refreshes to the same
# columns and rows.  It exercises leaf and composing predicates (including a
# quoted literal and a decimal-looking string), a left join, non-projected
# join/filter fields, output aliases, subset projections, a nested composing
# query, explicit ordering and clearing a sort.
cat >"${WORK}/rt-nested.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i
  WHERE i.id >= 1 AND i.total >= '-6.00'
  ORDER BY i.id DESC;
QUERY pay ON payments AS
  SELECT p.id, p.amount FROM payments AS p
  WHERE p.id <= 3 AND p.amount >= '0.00';
QUERY mid AS
  SELECT a.id AS invoice_id, a.total AS total, b.amount AS amount
  FROM inv AS a LEFT JOIN pay AS b ON a.id = b.id
  WHERE b.id >= 0 AND a.label <> 'no''pe'
  ORDER BY b.id ASC;
QUERY top AS
  SELECT m.invoice_id AS invoice_id, m.total AS total
  FROM mid AS m
  WHERE m.amount >= 0
  ORDER BY m.invoice_id ASC;
ROOT top;
EOF
expect_exit rt-save 0 "${MAD}" madql save rt-nested.madql --bindings joined-bindings.json \
	--snapshot invoices.schema.json --snapshot payments.schema.json --out RtNested.mad --json
expect_exit rt-refresh 0 "${MAD}" refresh RtNested.mad --json
expect_exit rt-result 0 "${MAD}" result RtNested.mad --json
expect_exit rt-layout-before 0 "${MAD}" layout emit RtNested.mad --out rt-before.layout.json --json
expect_exit rt-emit 0 "${MAD}" madql emit RtNested.mad --out rt-nested.emitted.madql --json
expect_contains rt-emit-predicate "a.label <> 'no''pe'" rt-nested.emitted.madql
expect_contains rt-emit-decimal "i.total >= '-6.00'" rt-nested.emitted.madql
expect_contains rt-emit-subset "m.invoice_id AS invoice_id" rt-nested.emitted.madql
expect_exit rt-apply 0 "${MAD}" madql apply rt-nested.emitted.madql --against RtNested.mad \
	--out RtNested-applied.mad --json
expect_exit rt-layout-after 0 "${MAD}" layout emit RtNested-applied.mad --out rt-after.layout.json --json
expect_exit rt-diff 0 "${MAD}" diff RtNested.mad RtNested-applied.mad --scope all --exit-code
expect_exit rt-refresh-applied 0 "${MAD}" refresh RtNested-applied.mad --json
expect_exit rt-result-applied 0 "${MAD}" result RtNested-applied.mad --json
python3 -I - "${WORK}" <<'PYRT'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "rt-result.out")))
after = json.load(open(os.path.join(work, "rt-result-applied.out")))
assert [c["key"] for c in before["columns"]] == ["invoice_id", "total"], before["columns"]
assert before["columns"] == after["columns"], (before["columns"], after["columns"])
expected = [[1, "40.00"], [1, "40.00"]]
assert before["rows"] == after["rows"], (before["rows"], after["rows"])
key = lambda row: (row[0], row[1])
assert sorted(before["rows"], key=key) == sorted(expected, key=key), before["rows"]
def ids(doc):
    return ([s["id"] for s in doc["sections"]], [e["id"] for e in doc["elements"]])
lbefore = json.load(open(os.path.join(work, "rt-before.layout.json")))
lafter = json.load(open(os.path.join(work, "rt-after.layout.json")))
assert ids(lbefore) == ids(lafter), (ids(lbefore), ids(lafter))
PYRT
if [[ $? -eq 0 ]]; then pass rt-roundtrip-rows-columns-layout; else fail rt-roundtrip-rows-columns-layout "semantic round trip mismatch"; fi

# Removing ORDER BY through apply replaces the stored sort explicitly.
python3 -I - "${WORK}/rt-nested.emitted.madql" "${WORK}/rt-nested-nosort.madql" <<'PYNOSORT'
import sys
text = open(sys.argv[1]).read()
needle = "\n  ORDER BY m.invoice_id ASC"
assert needle in text, text
open(sys.argv[2], "w").write(text.replace(needle, "", 1))
PYNOSORT
expect_exit rt-apply-nosort 0 "${MAD}" madql apply rt-nested-nosort.madql --against RtNested.mad \
	--out RtNested-nosort.mad --json
expect_exit rt-emit-nosort 0 "${MAD}" madql emit RtNested-nosort.mad --out rt-nested-nosort.emitted.madql --json
if python3 -I - "${WORK}/rt-nested-nosort.emitted.madql" <<'PYNOSORTCHECK'
import sys
text = open(sys.argv[1]).read()
assert "ORDER BY m.invoice_id" not in text, text
assert text.count("ORDER BY") == 2, text
PYNOSORTCHECK
then pass rt-clear-sort; else fail rt-clear-sort "cleared sort was not replaced"; fi

# A leaf table/alias change is structural and is refused with no output.
python3 -I - "${WORK}/rt-nested.emitted.madql" "${WORK}/rt-nested-realias.madql" <<'PYREALIAS'
import sys
text = open(sys.argv[1]).read()
start = text.index("QUERY inv")
end = text.index("QUERY pay")
block = text[start:end].replace("i.", "j.").replace("AS i", "AS j")
open(sys.argv[2], "w").write(text[:start] + block + text[end:])
PYREALIAS
expect_exit rt-apply-realias 6 "${MAD}" madql apply rt-nested-realias.madql --against RtNested.mad \
	--out RtNested-realias.mad --json
expect_contains rt-apply-realias-code '"code":"E_UNSUPPORTED"' rt-apply-realias.out
if [[ -e RtNested-realias.mad ]]; then fail rt-apply-realias-no-output "output exists"; else pass rt-apply-realias-no-output; fi

# Supporting the same input query twice (even under two aliases) cannot be
# represented: the document addresses both inputs as the same attached table.
cat >"${WORK}/rt-selfjoin.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY selfjoin AS
  SELECT a.id, b.label FROM inv AS a LEFT JOIN inv AS b ON a.id = b.id;
ROOT selfjoin;
EOF
expect_exit rt-selfjoin-save 6 "${MAD}" madql save rt-selfjoin.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out RtSelfJoin.mad --json
expect_contains rt-selfjoin-code '"code":"E_UNREPRESENTABLE"' rt-selfjoin-save.out
expect_contains rt-selfjoin-message 'cannot self-join the same input' rt-selfjoin-save.out
if [[ -e RtSelfJoin.mad ]]; then fail rt-selfjoin-no-output "output exists"; else pass rt-selfjoin-no-output; fi
expect_exit rt-selfjoin-check 6 "${MAD}" check rt-selfjoin.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --for-save --json
expect_contains rt-selfjoin-saveable '"saveable":false' rt-selfjoin-check.out

# A parent consuming a composing child whose outputs share one stored schema
# field cannot distinguish the child outputs; save and check refuse it.
cat >"${WORK}/rt-lineage.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
QUERY l1 ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY l2 ON invoices AS
  SELECT j.id, j.label, j.total FROM invoices AS j;
QUERY c AS
  SELECT a.id AS left_id, b.id AS right_id
  FROM l1 AS a INNER JOIN l2 AS b ON a.label = b.label;
QUERY d AS
  SELECT c.left_id AS x, c.right_id AS y FROM c;
ROOT d;
EOF
expect_exit rt-lineage-save 6 "${MAD}" madql save rt-lineage.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out RtLineage.mad --json
expect_contains rt-lineage-code '"code":"E_UNREPRESENTABLE"' rt-lineage-save.out
expect_contains rt-lineage-message 'share one stored schema field' rt-lineage-save.out
if [[ -e RtLineage.mad ]]; then fail rt-lineage-no-output "output exists"; else pass rt-lineage-no-output; fi
expect_exit rt-lineage-check 6 "${MAD}" check rt-lineage.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --for-save --json
expect_contains rt-lineage-saveable '"saveable":false' rt-lineage-check.out

# Source declarations must be exact: undeclared, duplicate and unused
# declarations refuse before a document is built.
cat >"${WORK}/rt-undeclared.madql" <<'EOF'
MADQL 1;
QUERY main ON missing AS
  SELECT m.id, m.label, m.total FROM invoices AS m;
ROOT main;
EOF
expect_exit rt-undeclared-save 6 "${MAD}" madql save rt-undeclared.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out RtUndeclared.mad --json
expect_contains rt-undeclared-code '"code":"E_BINDING"' rt-undeclared-save.out
expect_contains rt-undeclared-message "undeclared source 'missing'" rt-undeclared-save.out
if [[ -e RtUndeclared.mad ]]; then fail rt-undeclared-no-output "output exists"; else pass rt-undeclared-no-output; fi
cat >"${WORK}/rt-dupsource.madql" <<'EOF'
MADQL 1;
SOURCE invoices;
SOURCE invoices;
QUERY main ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
ROOT main;
EOF
expect_exit rt-dupsource-save 6 "${MAD}" madql save rt-dupsource.madql \
	--bindings invoices-bindings.json --snapshot invoices.schema.json --out RtDupSource.mad --json
expect_contains rt-dupsource-code '"code":"E_SYNTAX"' rt-dupsource-save.out
expect_contains rt-dupsource-message 'declared more than once' rt-dupsource-save.out
if [[ -e RtDupSource.mad ]]; then fail rt-dupsource-no-output "output exists"; else pass rt-dupsource-no-output; fi
cat >"${WORK}/rt-unused.madql" <<'EOF'
MADQL 1;
SOURCE payments;
SOURCE invoices;
QUERY main ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
ROOT main;
EOF
expect_exit rt-unused-save 6 "${MAD}" madql save rt-unused.madql \
	--bindings joined-bindings.json --snapshot invoices.schema.json \
	--snapshot payments.schema.json --out RtUnused.mad --json
expect_contains rt-unused-code '"code":"E_UNREPRESENTABLE"' rt-unused-save.out
expect_contains rt-unused-message 'no query reads it' rt-unused-save.out
if [[ -e RtUnused.mad ]]; then fail rt-unused-no-output "output exists"; else pass rt-unused-no-output; fi

# Emit refuses a stored predicate with a value on the left instead of silently
# dropping it, and refuses a leaf output alias instead of emitting text the
# profile itself rejects.
python3 -I - "${WORK}" <<'PYMUTATE'
import bz2, io, os, sqlite3, sys, tarfile, tempfile
work = sys.argv[1]

def mutate(source, target, callback):
    base = open(os.path.join(work, source), "rb").read()
    header = base[:16]
    root = tempfile.mkdtemp(dir=work)
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(base[16:]))) as archive:
        archive.extractall(root)
    db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
    callback(db)
    db.commit()
    db.close()
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w:bz2") as archive:
        for name in os.listdir(root):
            archive.add(os.path.join(root, name), arcname=name)
    open(os.path.join(work, target), "wb").write(header + output.getvalue())

def left_value_predicate(db):
    next_id = db.execute("select coalesce(max(identifier),0)+1 from RptqQueryPredicate").fetchone()[0]
    field = db.execute("select identifier from RptqQueryField order by identifier limit 1").fetchone()[0]
    query = db.execute("select identifier from RptqQuery order by identifier limit 1").fetchone()[0]
    db.execute("insert into RptqQueryPredicate "
               "(identifier,comparson,leftFieldID,rigthFieldID,hasLeftField_identifier,"
               "hasRightField_identifier,inQuery_identifier) values (?,?,?,?,?,?,?)",
               (next_id, 0, "Cafe", None, None, field, query))

def leaf_alias(db):
    row = db.execute("select f.identifier from RptqQueryField f "
                     "join RptqQueryTable t on f.inQueryTable_identifier=t.identifier "
                     "where t.upstreamQuery_identifier is null and f.outputKey is null "
                     "order by f.identifier limit 1").fetchone()
    assert row is not None, "no leaf field to rename"
    db.execute("update RptqQueryField set outputKey=? where identifier=?", ("renamed_id", row[0]))

mutate("Predicates.mad", "RtLeftValue.mad", left_value_predicate)
mutate("RtNested.mad", "RtLeafAlias.mad", leaf_alias)
PYMUTATE
expect_exit rt-emit-leftvalue 6 "${MAD}" madql emit RtLeftValue.mad \
	--out rt-leftvalue.emitted.madql --json
expect_contains rt-emit-leftvalue-code '"code":"E_UNREPRESENTABLE"' rt-emit-leftvalue.out
expect_contains rt-emit-leftvalue-message 'value on the left' rt-emit-leftvalue.out
if [[ -e rt-leftvalue.emitted.madql ]]; then fail rt-emit-leftvalue-no-output "emitted text exists"; else pass rt-emit-leftvalue-no-output; fi
expect_exit rt-emit-leafalias 6 "${MAD}" madql emit RtLeafAlias.mad \
	--out rt-leafalias.emitted.madql --json
expect_contains rt-emit-leafalias-code '"code":"E_UNREPRESENTABLE"' rt-emit-leafalias.out
expect_contains rt-emit-leafalias-message "renames field 'id'" rt-emit-leafalias.out
if [[ -e rt-leafalias.emitted.madql ]]; then fail rt-emit-leafalias-no-output "emitted text exists"; else pass rt-emit-leafalias-no-output; fi

# Applying a program whose ROOT names a different stored query is refused; the
# document's root is never silently ignored.
python3 -I - "${WORK}/rt-nested.emitted.madql" "${WORK}/rt-nested-rootmid.madql" <<'PYROOT'
import sys
text = open(sys.argv[1]).read()
assert "ROOT top;" in text, text
open(sys.argv[2], "w").write(text.replace("ROOT top;", "ROOT mid;", 1))
PYROOT
RT_DIGEST="$(python3 -I - "${WORK}/RtNested.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
expect_exit rt-root-change 6 "${MAD}" madql apply rt-nested-rootmid.madql --against RtNested.mad \
	--out RtNested-rootmid.mad --json
expect_contains rt-root-change-code '"code":"E_UNSUPPORTED"' rt-root-change.out
expect_contains rt-root-change-message 'document root' rt-root-change.out
if [[ -e RtNested-rootmid.mad ]]; then fail rt-root-change-no-output "output exists"; else pass rt-root-change-no-output; fi
RT_DIGEST_AFTER="$(python3 -I - "${WORK}/RtNested.mad" <<'PYHASH'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYHASH
)"
if [[ "${RT_DIGEST}" == "${RT_DIGEST_AFTER}" ]]; then pass rt-root-change-input-unchanged; else fail rt-root-change-input-unchanged "input changed"; fi


# ------------------------------------- persistence review (3B.1) ---
no_temp_artifacts() {
	local name="$1"
	if ls -A "${WORK}" | grep -Eq '^(\.mad-build-|\.mad-apply-|.*\.tmp-)'; then
		fail "${name}" "temporary artifact left: $(ls -A "${WORK}" | grep -E '^(\.mad-build-|\.mad-apply-|.*\.tmp-)' | head -1)"
	else
		pass "${name}"
	fi
}

p2_digest() {
	python3 -I - "$1" <<'PYDIG'
import hashlib, sys
print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())
PYDIG
}

cat >"${WORK}/p2-store-compare.py" <<'PYSTORE'
import bz2, io, os, sqlite3, sys, tarfile, tempfile

def store_rows(path, skip):
    raw = open(path, "rb").read()
    assert raw[:7] == b"MADFILE", path
    folder = tempfile.mkdtemp()
    with tarfile.open(fileobj=io.BytesIO(bz2.decompress(raw[16:]))) as archive:
        archive.extractall(folder)
    db = sqlite3.connect(os.path.join(folder, "StoreContent", "store.sqlite"))
    tables = [row[0] for row in db.execute(
        "select name from sqlite_master where type='table' order by name")]
    result = {}
    for table in tables:
        if table in skip or table.startswith("sqlite_"):
            continue
        rows = db.execute('select * from "%s"' % table).fetchall()
        result[table] = sorted([tuple(row) for row in rows], key=repr)
    db.close()
    return result

mode, before_path, after_path = sys.argv[1], sys.argv[2], sys.argv[3]
skip = set(sys.argv[4:])
before = store_rows(before_path, skip)
after = store_rows(after_path, skip)
diffs = [table for table in sorted(set(before) | set(after))
         if before.get(table) != after.get(table)]
if diffs:
    details = [(table, len(before.get(table, [])), len(after.get(table, [])))
               for table in diffs[:5]]
    raise SystemExit("store tables differ: %r" % (details,))
PYSTORE

cat >"${WORK}/p2-layout-compare.py" <<'PYLAYOUT'
import json, sys
before = json.load(open(sys.argv[1]))
after = json.load(open(sys.argv[2]))
for doc in (before, after):
    if isinstance(doc.get("document"), dict):
        doc["document"].pop("sha256", None)
if before != after:
    raise SystemExit("layout models differ")
PYLAYOUT

cat >"${WORK}/p2-mutate.py" <<'PYMUT'
import bz2, io, os, sqlite3, sys, tarfile, tempfile

mode, source, target = sys.argv[1], sys.argv[2], sys.argv[3]
base = open(source, "rb").read()
assert base[:7] == b"MADFILE", source
header = base[:16]
root = tempfile.mkdtemp()
with tarfile.open(fileobj=io.BytesIO(bz2.decompress(base[16:]))) as archive:
    archive.extractall(root)
db = sqlite3.connect(os.path.join(root, "StoreContent", "store.sqlite"))
if mode == "bad-predicate":
    field_name, value = sys.argv[4], sys.argv[5]
    row = db.execute(
        "select p.identifier from RptqQueryPredicate p "
        "join RptqQueryField f on p.hasLeftField_identifier=f.identifier "
        "join RptqDatabaseSchemaField sf on f.databaseSchemaField_identifier=sf.identifier "
        "where sf.name=? order by p.identifier limit 1", (field_name,)).fetchone()
    assert row is not None, ("no predicate on field", field_name)
    db.execute("update RptqQueryPredicate set rigthFieldID=? where identifier=?",
               (value, row[0]))
elif mode == "delete-field":
    field_name = sys.argv[4] if len(sys.argv) > 4 else None
    sql = ("select f.identifier from RptqQueryField f "
           "join RptqQueryTable t on f.inQueryTable_identifier=t.identifier "
           "join RptqDatabaseSchemaField sf on f.databaseSchemaField_identifier=sf.identifier "
           "where t.databaseSchemaTable_identifier is not null ")
    args = ()
    if field_name is not None:
        sql += "and sf.name=? "
        args = (field_name,)
    sql += "order by f.identifier limit 1"
    row = db.execute(sql, args).fetchone()
    assert row is not None, ("no leaf field to delete", field_name)
    db.execute("delete from RptqQueryField where identifier=?", (row[0],))
else:
    raise SystemExit("unknown mutation %s" % mode)
db.commit()
db.close()
output = io.BytesIO()
with tarfile.open(fileobj=output, mode="w:bz2") as archive:
    for name in os.listdir(root):
        archive.add(os.path.join(root, name), arcname=name)
open(target, "wb").write(header + output.getvalue())
PYMUT

# ------------------------------------------- realistic composition ---
python3 -I - "${WORK}" <<'PYFIX'
import json, os, sqlite3, sys
work = sys.argv[1]
def make(name, sql):
    path = os.path.join(work, name)
    if os.path.exists(path): os.remove(path)
    db = sqlite3.connect(path)
    db.executescript(sql)
    db.commit(); db.close()

make("p2-sales.sqlite3", """
CREATE TABLE customers(customer_id INTEGER PRIMARY KEY, name TEXT, region TEXT,
  credit_limit NUMERIC(10,2), active INTEGER, since TEXT, note TEXT);
INSERT INTO customers VALUES
 (1,'Acme','North',500.00,1,'2024-02-01','ok'),
 (2,'Beta','South',250.50,1,'2024-01-15','keep'),
 (3,'Gamma','North',100.00,0,'2024-03-01','ok'),
 (4,'Delta','West',NULL,1,'2024-04-01','keep'),
 (5,'Echo','West',75.25,1,'2024-05-01','latest'),
 (6,'Foxtrot','South',10.00,1,'2023-12-31','old');
CREATE TABLE orders(order_id INTEGER PRIMARY KEY, customer_id INTEGER, status TEXT,
  amount NUMERIC(12,2));
INSERT INTO orders VALUES
 (10,1,'open',120.50),(11,1,'void',99.99),(12,2,'open',40.00),
 (13,2,'open',5.25),(14,3,'open',70.00),(15,4,'open',0.00),
 (16,5,'open',30.00),(17,6,'open',20.00);
CREATE TABLE regions(region TEXT PRIMARY KEY, manager TEXT, target NUMERIC(12,2));
INSERT INTO regions VALUES
 ('North','Nina',1000.00),('South','Sam',800.00),('West',NULL,300.00),
 ('East','Eve',0.00);
""")
make("p2-hr.sqlite3", """
CREATE TABLE employees(employee_id INTEGER PRIMARY KEY, name TEXT, region TEXT,
  salary NUMERIC(12,2));
INSERT INTO employees VALUES
 (101,'Ann','North',3000.00),(102,'Bob','South',2500.00),
 (103,'Cid','North',3200.00),(104,'Dee','East',2100.00),
 (105,'Wes','West',2000.00);
""")
make("p2-lits.sqlite3", """
CREATE TABLE items(id INTEGER, flag INTEGER, price NUMERIC(12,2), code TEXT,
  note TEXT, made TEXT);
INSERT INTO items VALUES
 (1,1,10.50,'123','','2024-01-01'),
 (2,0,-1.50,'A''B','line1
line2','2024-06-30'),
 (3,1,0.00,'abc','abc','2023-12-31'),
 (4,NULL,NULL,NULL,NULL,NULL),
 (5,1,1234.50,'123','Café','2025-02-01'),
 (6,1,0.00,'123','y','2024-12-31');
""")
make("p2-swap-a.sqlite3", """
CREATE TABLE t(id INTEGER, label TEXT);
INSERT INTO t VALUES (1,'alpha'),(2,'beta');
""")
make("p2-swap-b.sqlite3", """
CREATE TABLE t(id INTEGER, label TEXT);
INSERT INTO t VALUES (1,'gamma'),(2,'delta');
""")
json.dump({"sales": {"driver": "sqlite3", "file": "p2-sales.sqlite3"},
           "hr": {"driver": "sqlite3", "file": "p2-hr.sqlite3"}},
          open(os.path.join(work, "p2-bindings.json"), "w"))
json.dump({"lits": {"driver": "sqlite3", "file": "p2-lits.sqlite3"}},
          open(os.path.join(work, "p2-lits-bindings.json"), "w"))
json.dump({"qa": {"driver": "sqlite3", "file": "p2-swap-a.sqlite3"},
           "qb": {"driver": "sqlite3", "file": "p2-swap-b.sqlite3"}},
          open(os.path.join(work, "p2-swap-bindings.json"), "w"))
json.dump({"invoices": {"driver": "sqlite3", "file": "invoices.sqlite3"},
           "payments": {"driver": "sqlite3", "file": "payments.sqlite3"}},
          open(os.path.join(work, "p2-join-bindings.json"), "w"))
PYFIX

expect_exit p2-capture-sales 0 "${MAD}" sources capture --bindings p2-bindings.json \
	--source sales --out p2-sales.schema.json --json
expect_exit p2-capture-hr 0 "${MAD}" sources capture --bindings p2-bindings.json \
	--source hr --out p2-hr.schema.json --json
expect_exit p2-capture-lits 0 "${MAD}" sources capture --bindings p2-lits-bindings.json \
	--source lits --out p2-lits.schema.json --json
expect_exit p2-capture-qa 0 "${MAD}" sources capture --bindings p2-swap-bindings.json \
	--source qa --out p2-swap-qa.schema.json --json
expect_exit p2-capture-qb 0 "${MAD}" sources capture --bindings p2-swap-bindings.json \
	--source qb --out p2-swap-qb.schema.json --json

cat >"${WORK}/P2Composed.madql" <<'EOF'
MADQL 1;
SOURCE sales;
SOURCE hr;
QUERY customers ON sales AS
  SELECT c.customer_id, c.name, c.region, c.credit_limit, c.active, c.since, c.note FROM customers AS c
  WHERE c.active = 1 AND c.credit_limit >= '0.00' AND c.credit_limit < '1000.00'
    AND c.since >= '2024-01-01' AND c.note <> ''
  ORDER BY c.customer_id ASC;
QUERY orders ON sales AS
  SELECT o.order_id, o.customer_id, o.status, o.amount FROM orders AS o
  WHERE o.amount > 0 AND o.status <> 'void' AND o.order_id >= 10 AND o.order_id <= 17
  ORDER BY o.order_id DESC;
QUERY regions ON sales AS
  SELECT r.region, r.manager, r.target FROM regions AS r
  WHERE r.target <> '0.00';
QUERY employees ON hr AS
  SELECT e.employee_id, e.name, e.region, e.salary FROM employees AS e
  WHERE e.salary >= '0.00'
  ORDER BY e.employee_id DESC;
QUERY cust_orders AS
  SELECT c.customer_id AS customer_id, c.name AS customer_name, c.region AS region, o.amount AS order_amount
  FROM customers AS c INNER JOIN orders AS o ON c.customer_id = o.customer_id
  WHERE o.status <> 'void' AND c.region <> o.status
  ORDER BY o.status ASC;
QUERY by_region AS
  SELECT co.customer_name AS customer_name, r.manager AS manager, co.order_amount AS order_amount
  FROM cust_orders AS co LEFT JOIN regions AS r ON co.region = r.region
  WHERE co.customer_id >= 0
  ORDER BY co.region DESC;
QUERY by_employee AS
  SELECT co.customer_name AS customer_name, e.name AS employee_name, e.salary AS salary
  FROM cust_orders AS co INNER JOIN employees AS e ON co.region = e.region
  WHERE e.salary >= '0.00'
  ORDER BY e.name ASC;
QUERY summary AS
  SELECT a.manager AS manager, a.customer_name AS customer_name, a.order_amount AS order_amount, b.employee_name AS employee_name, b.salary AS salary
  FROM by_region AS a INNER JOIN by_employee AS b ON a.customer_name = b.customer_name
  WHERE a.order_amount >= '10.00'
  ORDER BY a.manager ASC;
ROOT summary;
EOF
expect_exit p2-composed-check 0 "${MAD}" check P2Composed.madql --bindings p2-bindings.json \
	--snapshot p2-sales.schema.json --snapshot p2-hr.schema.json --for-save --json
expect_contains p2-composed-saveable '"saveable":true' p2-composed-check.out
expect_exit p2-composed-save 0 "${MAD}" madql save P2Composed.madql --bindings p2-bindings.json \
	--snapshot p2-sales.schema.json --snapshot p2-hr.schema.json --out P2Composed.mad --json
expect_contains p2-composed-outputs '"outputs":["manager","customer_name","order_amount","employee_name","salary"]' p2-composed-save.out
expect_exit p2-composed-refresh 0 "${MAD}" refresh P2Composed.mad --json
expect_exit p2-composed-result 0 "${MAD}" result P2Composed.mad --json
cp "${WORK}/p2-composed-result.out" "${WORK}/p2-composed-before-result.json"
expect_exit p2-composed-layout-before 0 "${MAD}" layout emit P2Composed.mad \
	--out p2-before.layout.json --json
expect_exit p2-composed-emit 0 "${MAD}" madql emit P2Composed.mad \
	--out p2-composed.emitted.madql --json
expect_contains p2-emit-decimal "c.credit_limit >= '0.00'" p2-composed.emitted.madql
expect_contains p2-emit-date "c.since >= '2024-01-01'" p2-composed.emitted.madql
expect_contains p2-emit-empty "c.note <> ''" p2-composed.emitted.madql
expect_contains p2-emit-int "o.amount > 0" p2-composed.emitted.madql
expect_contains p2-emit-text "o.status <> 'void'" p2-composed.emitted.madql
expect_contains p2-emit-hidden-predicate "c.region <> o.status" p2-composed.emitted.madql
expect_contains p2-emit-hidden-sort "ORDER BY o.status ASC" p2-composed.emitted.madql
expect_contains p2-emit-hidden-join "LEFT JOIN regions AS r ON co.region = r.region" p2-composed.emitted.madql
expect_contains p2-emit-hidden-filter "WHERE co.customer_id >= 0" p2-composed.emitted.madql
expect_contains p2-emit-hidden-join-sort "ORDER BY co.region DESC" p2-composed.emitted.madql
expect_contains p2-emit-subset "SELECT co.customer_name AS customer_name, r.manager AS manager, co.order_amount AS order_amount" p2-composed.emitted.madql
expect_contains p2-emit-root-output "SELECT a.manager AS manager, a.customer_name AS customer_name, a.order_amount AS order_amount, b.employee_name AS employee_name, b.salary AS salary" p2-composed.emitted.madql
expect_contains p2-emit-root-where "a.order_amount >= '10.00'" p2-composed.emitted.madql
expect_contains p2-emit-root-sort "ORDER BY a.manager ASC" p2-composed.emitted.madql
expect_exit p2-composed-apply 0 "${MAD}" madql apply p2-composed.emitted.madql \
	--against P2Composed.mad --out P2Composed-applied.mad --json
expect_exit p2-composed-diff 0 "${MAD}" diff P2Composed.mad P2Composed-applied.mad --scope all --exit-code
expect_contains p2-composed-diff-identical 'identical' p2-composed-diff.out
expect_exit p2-composed-layout-after 0 "${MAD}" layout emit P2Composed-applied.mad \
	--out p2-after.layout.json --json
expect_exit p2-composed-refresh-applied 0 "${MAD}" refresh P2Composed-applied.mad --json
expect_exit p2-composed-result-applied 0 "${MAD}" result P2Composed-applied.mad --json
cp "${WORK}/p2-composed-result-applied.out" "${WORK}/p2-composed-after-result.json"
python3 -I - "${WORK}" <<'PYRESULT'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "p2-composed-before-result.json")))
after = json.load(open(os.path.join(work, "p2-composed-after-result.json")))
expected_columns = [
    ("manager", "String", "string"),
    ("customer_name", "String", "string"),
    ("order_amount", "Number", "decimal-string"),
    ("employee_name", "String", "string"),
    ("salary", "Number", "decimal-string"),
]
assert [(c["key"], c["type"], c["encoding"]) for c in before["columns"]] == expected_columns, before["columns"]
assert before["columns"] == after["columns"], (before["columns"], after["columns"])
expected_rows = [
    [None, "Echo", "30.00", "Wes", "2000.00"],
    ["Nina", "Acme", "120.50", "Ann", "3000.00"],
    ["Nina", "Acme", "120.50", "Cid", "3200.00"],
    ["Sam", "Beta", "40.00", "Bob", "2500.00"],
    ["Sam", "Beta", "40.00", "Bob", "2500.00"],
]
assert sorted(before["rows"], key=repr) == sorted(expected_rows, key=repr), before["rows"]
assert sorted(after["rows"], key=repr) == sorted(expected_rows, key=repr), after["rows"]
assert before["rowCount"] == 5 and after["rowCount"] == 5
PYRESULT
if [[ $? -eq 0 ]]; then pass p2-composed-semantic-roundtrip; else fail p2-composed-semantic-roundtrip "composition result mismatch"; fi
python3 -I "${WORK}/p2-store-compare.py" equal "${WORK}/P2Composed.mad" \
	"${WORK}/P2Composed-applied.mad" RptqQueryPredicate RptqQuerySort
if [[ $? -eq 0 ]]; then pass p2-composed-store-identities; else fail p2-composed-store-identities "composition identity tables changed"; fi
python3 -I "${WORK}/p2-layout-compare.py" "${WORK}/p2-before.layout.json" "${WORK}/p2-after.layout.json"
if [[ $? -eq 0 ]]; then pass p2-composed-layout-model; else fail p2-composed-layout-model "layout model changed"; fi

# Predicate and sort edits change only predicate/sort rows and preserve every
# query/field/source/section/element identity and layout reference.
python3 -I - "${WORK}" <<'PYEDIT'
import os, sys
work = sys.argv[1]
text = open(os.path.join(work, "p2-composed.emitted.madql")).read()
for old, new in [
    ("c.credit_limit >= '0.00'", "c.credit_limit >= '100.00'"),
    ("a.order_amount >= '10.00'", "a.order_amount >= '50.00'"),
    ("ORDER BY a.manager ASC", "ORDER BY a.manager DESC"),
]:
    assert old in text, old
    text = text.replace(old, new, 1)
needle = "WHERE r.target <> '0.00'"
assert needle in text, needle
text = text.replace(needle, needle + "\n  ORDER BY r.region DESC", 1)
open(os.path.join(work, "p2-composed-edited.madql"), "w").write(text)
PYEDIT
P2_COMPOSED_DIGEST="$(p2_digest "${WORK}/P2Composed.mad")"
expect_exit p2-composed-edit-apply 0 "${MAD}" madql apply p2-composed-edited.madql \
	--against P2Composed.mad --out P2Composed-edited.mad --json
P2_COMPOSED_AFTER_EDIT="$(p2_digest "${WORK}/P2Composed.mad")"
if [[ "${P2_COMPOSED_DIGEST}" == "${P2_COMPOSED_AFTER_EDIT}" ]]; then pass p2-composed-edit-input-unchanged; else fail p2-composed-edit-input-unchanged "input changed"; fi
expect_exit p2-composed-edit-emit 0 "${MAD}" madql emit P2Composed-edited.mad \
	--out p2-composed-edited.emitted.madql --json
expect_contains p2-composed-edit-where "c.credit_limit >= '100.00'" p2-composed-edited.emitted.madql
expect_contains p2-composed-edit-root-where "a.order_amount >= '50.00'" p2-composed-edited.emitted.madql
expect_contains p2-composed-edit-root-sort "ORDER BY a.manager DESC" p2-composed-edited.emitted.madql
expect_contains p2-composed-edit-new-sort "ORDER BY r.region DESC" p2-composed-edited.emitted.madql
if grep -qF "a.order_amount >= '10.00'" "${WORK}/p2-composed-edited.emitted.madql"; then
	fail p2-composed-edit-old-where-removed "old predicate survived"
else pass p2-composed-edit-old-where-removed; fi
python3 -I "${WORK}/p2-store-compare.py" equal "${WORK}/P2Composed.mad" \
	"${WORK}/P2Composed-edited.mad" RptqQueryPredicate RptqQuerySort
if [[ $? -eq 0 ]]; then pass p2-composed-edit-identities; else fail p2-composed-edit-identities "edit changed identity tables"; fi
expect_exit p2-composed-edit-layout-after 0 "${MAD}" layout emit P2Composed-edited.mad \
	--out p2-edited.layout.json --json
python3 -I "${WORK}/p2-layout-compare.py" "${WORK}/p2-before.layout.json" "${WORK}/p2-edited.layout.json"
if [[ $? -eq 0 ]]; then pass p2-composed-edit-layout-model; else fail p2-composed-edit-layout-model "edit changed layout model"; fi
expect_exit p2-composed-edit-refresh 0 "${MAD}" refresh P2Composed-edited.mad --json
expect_exit p2-composed-edit-result 0 "${MAD}" result P2Composed-edited.mad --json
python3 -I - "${WORK}" <<'PYEDITRESULT'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "p2-composed-before-result.json")))
edited = json.load(open(os.path.join(work, "p2-composed-edit-result.out")))
assert before["columns"] == edited["columns"], (before["columns"], edited["columns"])
expected = [
    ["Nina", "Acme", "120.50", "Ann", "3000.00"],
    ["Nina", "Acme", "120.50", "Cid", "3200.00"],
]
assert sorted(edited["rows"], key=repr) == sorted(expected, key=repr), edited["rows"]
assert edited["rowCount"] == 2
PYEDITRESULT
if [[ $? -eq 0 ]]; then pass p2-composed-edit-result-exact; else fail p2-composed-edit-result-exact "edited rows mismatch"; fi
expect_exit p2-composed-edited-apply-noop 0 "${MAD}" madql apply p2-composed-edited.emitted.madql \
	--against P2Composed-edited.mad --out P2Composed-edited-applied.mad --json
expect_exit p2-composed-edited-diff 0 "${MAD}" diff P2Composed-edited.mad \
	P2Composed-edited-applied.mad --scope all --exit-code
expect_contains p2-composed-edited-diff-identical 'identical' p2-composed-edited-diff.out

# --------------------------------------------- literal and type edges ---
cat >"${WORK}/P2Lits.madql" <<'EOF'
MADQL 1;
SOURCE lits;
QUERY main ON lits AS
  SELECT i.id, i.flag, i.price, i.code, i.note, i.made FROM items AS i
  WHERE i.id >= 1 AND i.id <= 6 AND i.id <> 3 AND i.id > 0 AND i.id < 100
    AND i.flag = 1 AND i.flag >= 1 AND i.flag <= 1
    AND i.price >= '0.00' AND i.price > '-1.00' AND i.price <= '1234.50' AND i.price < '1234.51'
    AND i.price >= i.price AND i.id >= i.flag
    AND i.code = '123' AND i.code <> 'A''B'
    AND i.note <> '' AND i.made >= '2024-01-01' AND i.made < '2026-01-01'
  ORDER BY i.id DESC;
ROOT main;
EOF
expect_exit p2-lits-check 0 "${MAD}" check P2Lits.madql --bindings p2-lits-bindings.json \
	--snapshot p2-lits.schema.json --for-save --json
expect_contains p2-lits-saveable '"saveable":true' p2-lits-check.out
expect_exit p2-lits-save 0 "${MAD}" madql save P2Lits.madql --bindings p2-lits-bindings.json \
	--snapshot p2-lits.schema.json --out P2Lits.mad --json
expect_exit p2-lits-refresh 0 "${MAD}" refresh P2Lits.mad --json
expect_exit p2-lits-result 0 "${MAD}" result P2Lits.mad --json
cp "${WORK}/p2-lits-result.out" "${WORK}/p2-lits-before-result.json"
expect_exit p2-lits-layout-before 0 "${MAD}" layout emit P2Lits.mad \
	--out p2-lits-before.layout.json --json
expect_exit p2-lits-emit 0 "${MAD}" madql emit P2Lits.mad --out p2-lits.emitted.madql --json
expect_contains p2-lits-emit-text-number "i.code = '123'" p2-lits.emitted.madql
expect_contains p2-lits-emit-text-quote "i.code <> 'A''B'" p2-lits.emitted.madql
expect_contains p2-lits-emit-integer "i.id >= 1" p2-lits.emitted.madql
expect_contains p2-lits-emit-not-equal "i.id <> 3" p2-lits.emitted.madql
expect_contains p2-lits-emit-greater "i.id > 0" p2-lits.emitted.madql
expect_contains p2-lits-emit-less "i.id < 100" p2-lits.emitted.madql
expect_contains p2-lits-emit-decimal-ge "i.price >= '0.00'" p2-lits.emitted.madql
expect_contains p2-lits-emit-decimal-gt "i.price > '-1.00'" p2-lits.emitted.madql
expect_contains p2-lits-emit-decimal-le "i.price <= '1234.50'" p2-lits.emitted.madql
expect_contains p2-lits-emit-empty "i.note <> ''" p2-lits.emitted.madql
expect_contains p2-lits-emit-temporal-ge "i.made >= '2024-01-01'" p2-lits.emitted.madql
expect_contains p2-lits-emit-temporal-lt "i.made < '2026-01-01'" p2-lits.emitted.madql
expect_contains p2-lits-emit-field-field "i.price >= i.price" p2-lits.emitted.madql
expect_contains p2-lits-emit-field-field-int "i.id >= i.flag" p2-lits.emitted.madql
expect_contains p2-lits-emit-sort "ORDER BY i.id DESC" p2-lits.emitted.madql
expect_exit p2-lits-apply 0 "${MAD}" madql apply p2-lits.emitted.madql \
	--against P2Lits.mad --out P2Lits-applied.mad --json
expect_exit p2-lits-diff 0 "${MAD}" diff P2Lits.mad P2Lits-applied.mad --scope all --exit-code
expect_exit p2-lits-layout-after 0 "${MAD}" layout emit P2Lits-applied.mad \
	--out p2-lits-after.layout.json --json
expect_exit p2-lits-refresh-applied 0 "${MAD}" refresh P2Lits-applied.mad --json
expect_exit p2-lits-result-applied 0 "${MAD}" result P2Lits-applied.mad --json
cp "${WORK}/p2-lits-result-applied.out" "${WORK}/p2-lits-after-result.json"
python3 -I - "${WORK}" <<'PYLITS'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "p2-lits-before-result.json")))
after = json.load(open(os.path.join(work, "p2-lits-after-result.json")))
expected_columns = [
    ("code", "String", "string"),
    ("flag", "Integer", "number"),
    ("id", "Integer", "number"),
    ("made", "String", "string"),
    ("note", "String", "string"),
    ("price", "Number", "decimal-string"),
]
assert [(c["name"], c["type"], c["encoding"]) for c in before["columns"]] == expected_columns, before["columns"]
assert before["columns"] == after["columns"]
expected_rows = [
    ["123", 1, 5, "2025-02-01", "Café", "1234.50"],
    ["123", 1, 6, "2024-12-31", "y", "0.00"],
]
assert sorted(before["rows"], key=repr) == sorted(expected_rows, key=repr), before["rows"]
assert sorted(after["rows"], key=repr) == sorted(expected_rows, key=repr), after["rows"]
PYLITS
if [[ $? -eq 0 ]]; then pass p2-lits-semantic-roundtrip; else fail p2-lits-semantic-roundtrip "literal result mismatch"; fi
python3 -I "${WORK}/p2-store-compare.py" equal "${WORK}/P2Lits.mad" \
	"${WORK}/P2Lits-applied.mad" RptqQueryPredicate RptqQuerySort
if [[ $? -eq 0 ]]; then pass p2-lits-store-identities; else fail p2-lits-store-identities "literal identity tables changed"; fi
python3 -I "${WORK}/p2-layout-compare.py" "${WORK}/p2-lits-before.layout.json" "${WORK}/p2-lits-after.layout.json"
if [[ $? -eq 0 ]]; then pass p2-lits-layout-model; else fail p2-lits-layout-model "literal layout changed"; fi

# A Date-typed snapshot must quote its temporal literal (non-numeric field).
python3 -I - "${WORK}" <<'PYDATE'
import json, os, sys
work = sys.argv[1]
path = os.path.join(work, "p2-lits.schema.json")
data = json.load(open(path))
changed = False
for table in data["catalog"]["tables"]:
    for field in table["fields"]:
        if field["name"] == "made":
            assert field["type"] == "String"
            field["type"] = "Date"
            changed = True
assert changed
json.dump(data, open(os.path.join(work, "p2-lits-date.schema.json"), "w"))
PYDATE
cat >"${WORK}/P2Date.madql" <<'EOF'
MADQL 1;
SOURCE lits;
QUERY main ON lits AS
  SELECT i.id, i.flag, i.price, i.code, i.note, i.made FROM items AS i
  WHERE i.made >= '2024-01-01'
  ORDER BY i.id ASC;
ROOT main;
EOF
expect_exit p2-date-save 0 "${MAD}" madql save P2Date.madql --bindings p2-lits-bindings.json \
	--snapshot p2-lits-date.schema.json --out P2Date.mad --json
expect_exit p2-date-refresh 0 "${MAD}" refresh P2Date.mad --json
expect_exit p2-date-result 0 "${MAD}" result P2Date.mad --json
expect_exit p2-date-emit 0 "${MAD}" madql emit P2Date.mad --out p2-date.emitted.madql --json
expect_contains p2-date-emit-where "i.made >= '2024-01-01'" p2-date.emitted.madql
expect_exit p2-date-apply 0 "${MAD}" madql apply p2-date.emitted.madql \
	--against P2Date.mad --out P2Date-applied.mad --json
expect_exit p2-date-refresh-applied 0 "${MAD}" refresh P2Date-applied.mad --json
expect_exit p2-date-result-applied 0 "${MAD}" result P2Date-applied.mad --json
python3 -I - "${WORK}" <<'PYDATEOUT'
import json, os, sys
work = sys.argv[1]
before = json.load(open(os.path.join(work, "p2-date-result.out")))
after = json.load(open(os.path.join(work, "p2-date-result-applied.out")))
columns = {c["name"]: c for c in before["columns"]}
assert columns["made"]["type"] == "Date" and columns["made"]["encoding"] == "string", before["columns"]
assert before["columns"] == after["columns"]
expected_rows = [
    ["123", 1, 1, "2024-01-01", "", "10.50"],
    ["A'B", 0, 2, "2024-06-30", "line1\nline2", "-1.50"],
    ["123", 1, 5, "2025-02-01", "Café", "1234.50"],
    ["123", 1, 6, "2024-12-31", "y", "0.00"],
]
assert sorted(before["rows"], key=repr) == sorted(expected_rows, key=repr), before["rows"]
assert sorted(after["rows"], key=repr) == sorted(expected_rows, key=repr), after["rows"]
PYDATEOUT
if [[ $? -eq 0 ]]; then pass p2-date-temporal-roundtrip; else fail p2-date-temporal-roundtrip "date result mismatch"; fi

# ------------------------------------------------ join kind round trips ---
for kind in RIGHT FULL; do
	if [[ "${kind}" == "RIGHT" ]]; then on_expr="b.id = a.id"; else on_expr="a.id = b.id"; fi
	cat >"${WORK}/P2Join${kind}.madql" <<EOF
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY inv ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i;
QUERY pay ON payments AS
  SELECT p.id, p.amount FROM payments AS p;
QUERY j${kind} AS
  SELECT a.id AS aid, b.id AS bid, b.amount AS amount, a.total AS total
  FROM inv AS a ${kind} JOIN pay AS b ON ${on_expr}
  ORDER BY b.id ASC;
ROOT j${kind};
EOF
	expect_exit "p2-join-${kind}-save" 0 "${MAD}" madql save "P2Join${kind}.madql" \
		--bindings p2-join-bindings.json --snapshot invoices.schema.json \
		--snapshot payments.schema.json --out "P2Join${kind}.mad" --json
	expect_exit "p2-join-${kind}-refresh" 0 "${MAD}" refresh "P2Join${kind}.mad" --json
	expect_exit "p2-join-${kind}-result" 0 "${MAD}" result "P2Join${kind}.mad" --json
	cp "${WORK}/p2-join-${kind}-result.out" "${WORK}/p2-join-${kind}-before.json"
	expect_exit "p2-join-${kind}-emit" 0 "${MAD}" madql emit "P2Join${kind}.mad" \
		--out "p2-join-${kind}.emitted.madql" --json
	expect_contains "p2-join-${kind}-emit-kind" "${kind} JOIN" "p2-join-${kind}.emitted.madql"
	expect_exit "p2-join-${kind}-apply" 0 "${MAD}" madql apply "p2-join-${kind}.emitted.madql" \
		--against "P2Join${kind}.mad" --out "P2Join${kind}-applied.mad" --json
	expect_exit "p2-join-${kind}-diff" 0 "${MAD}" diff "P2Join${kind}.mad" \
		"P2Join${kind}-applied.mad" --scope all --exit-code
	expect_exit "p2-join-${kind}-refresh-applied" 0 "${MAD}" refresh "P2Join${kind}-applied.mad" --json
	expect_exit "p2-join-${kind}-result-applied" 0 "${MAD}" result "P2Join${kind}-applied.mad" --json
	python3 -I - "${WORK}" "${kind}" <<'PYJOINOUT'
import json, os, sys
work, kind = sys.argv[1], sys.argv[2]
before = json.load(open(os.path.join(work, f"p2-join-{kind}-before.json")))
after = json.load(open(os.path.join(work, f"p2-join-{kind}-result-applied.out")))
assert [c["key"] for c in before["columns"]] == ["aid", "bid", "amount", "total"], before["columns"]
assert before["columns"] == after["columns"]
rows = [[1, 1, "10.00", "40.00"], [1, 1, "15.00", "40.00"], [None, 3, "0.00", None]]
if kind == "FULL":
    rows.append([2, None, None, "60.00"])
assert sorted(before["rows"], key=repr) == sorted(rows, key=repr), (kind, before["rows"])
assert sorted(after["rows"], key=repr) == sorted(rows, key=repr), (kind, after["rows"])
PYJOINOUT
	if [[ $? -eq 0 ]]; then pass "p2-join-${kind}-semantic-roundtrip"; else fail "p2-join-${kind}-semantic-roundtrip" "${kind} join rows mismatch"; fi
done

# ------------------------------------ grouped layout identity and totals ---
expect_exit p2-grouped-emit 0 "${MAD}" madql emit Grouped-Layout.mad \
	--out p2-grouped.emitted.madql --json
python3 -I - "${WORK}" <<'PYGROUPEDIT'
import os, sys
work = sys.argv[1]
text = open(os.path.join(work, "p2-grouped.emitted.madql")).read()
needle = "ORDER BY s.region ASC"
assert needle in text, text
text = text.replace(needle, "WHERE s.id <> 2\n  ORDER BY s.amount DESC", 1)
open(os.path.join(work, "p2-grouped-edited.madql"), "w").write(text)
PYGROUPEDIT
expect_exit p2-grouped-layout-before 0 "${MAD}" layout emit Grouped-Layout.mad \
	--out p2-grouped-before.layout.json --json
P2_GROUPED_DIGEST="$(p2_digest "${WORK}/Grouped-Layout.mad")"
expect_exit p2-grouped-apply 0 "${MAD}" madql apply p2-grouped-edited.madql \
	--against Grouped-Layout.mad --out P2Grouped-edited.mad --json
P2_GROUPED_AFTER="$(p2_digest "${WORK}/Grouped-Layout.mad")"
if [[ "${P2_GROUPED_DIGEST}" == "${P2_GROUPED_AFTER}" ]]; then pass p2-grouped-input-unchanged; else fail p2-grouped-input-unchanged "grouped input changed"; fi
python3 -I "${WORK}/p2-store-compare.py" equal "${WORK}/Grouped-Layout.mad" \
	"${WORK}/P2Grouped-edited.mad" RptqQueryPredicate RptqQuerySort
if [[ $? -eq 0 ]]; then pass p2-grouped-identities; else fail p2-grouped-identities "grouped edit changed identity tables"; fi
expect_exit p2-grouped-layout-after 0 "${MAD}" layout emit P2Grouped-edited.mad \
	--out p2-grouped-after.layout.json --json
python3 -I "${WORK}/p2-layout-compare.py" "${WORK}/p2-grouped-before.layout.json" "${WORK}/p2-grouped-after.layout.json"
if [[ $? -eq 0 ]]; then pass p2-grouped-layout-model; else fail p2-grouped-layout-model "grouped layout changed"; fi
expect_exit p2-grouped-emit-after 0 "${MAD}" madql emit P2Grouped-edited.mad \
	--out p2-grouped-edited.emitted.madql --json
expect_contains p2-grouped-emit-where "s.id <> 2" p2-grouped-edited.emitted.madql
expect_contains p2-grouped-emit-sort "ORDER BY s.amount DESC" p2-grouped-edited.emitted.madql
expect_exit p2-grouped-refresh 0 "${MAD}" refresh P2Grouped-edited.mad --json
expect_exit p2-grouped-html 0 "${MAD}" export P2Grouped-edited.mad --cached \
	--format html --out p2-grouped.html --json
if grep -qF '>1274.50<' "${WORK}/p2-grouped.html" && \
   grep -qF '>40.00<' "${WORK}/p2-grouped.html" && \
   ! grep -qF '>1277.00<' "${WORK}/p2-grouped.html" && \
   ! grep -qF '>42.50<' "${WORK}/p2-grouped.html"; then
	pass p2-grouped-totals-after-filter
else
	fail p2-grouped-totals-after-filter "grouped totals did not change as expected"
fi

# ------------------------------------------ refusal diagnostics/no side effects ---
cat >"${WORK}/P2BadNum.madql" <<'EOF'
MADQL 1;
SOURCE lits;
QUERY main ON lits AS
  SELECT i.id, i.flag, i.price, i.code, i.note, i.made FROM items AS i
  WHERE i.id >= '0 OR 1=1';
ROOT main;
EOF
P2_BADNUM_PROGRAM_DIGEST="$(p2_digest "${WORK}/P2BadNum.madql")"
expect_exit p2-badnum-check 6 "${MAD}" check P2BadNum.madql --bindings p2-lits-bindings.json \
	--snapshot p2-lits.schema.json --for-save --json
expect_contains p2-badnum-check-saveable '"saveable":false' p2-badnum-check.out
expect_contains p2-badnum-check-code '"code":"E_UNREPRESENTABLE"' p2-badnum-check.out
expect_contains p2-badnum-check-message 'not a numeric literal' p2-badnum-check.out
expect_exit p2-badnum-save 6 "${MAD}" madql save P2BadNum.madql --bindings p2-lits-bindings.json \
	--snapshot p2-lits.schema.json --out P2BadNum.mad --json
expect_contains p2-badnum-save-code '"code":"E_UNREPRESENTABLE"' p2-badnum-save.out
expect_contains p2-badnum-save-message 'not a numeric literal' p2-badnum-save.out
if [[ -e "${WORK}/P2BadNum.mad" ]]; then fail p2-badnum-no-output "P2BadNum.mad exists"; else pass p2-badnum-no-output; fi
if [[ "$(p2_digest "${WORK}/P2BadNum.madql")" == "${P2_BADNUM_PROGRAM_DIGEST}" ]]; then
	pass p2-badnum-program-unchanged
else fail p2-badnum-program-unchanged "program changed"; fi
python3 -I - "${WORK}" <<'PYBADAPPLY'
import os, sys
work = sys.argv[1]
text = open(os.path.join(work, "p2-lits.emitted.madql")).read()
needle = "i.id >= 1"
assert needle in text, text
text = text.replace(needle, "i.id >= '0 OR 1=1'", 1)
open(os.path.join(work, "p2-lits-badapply.madql"), "w").write(text)
PYBADAPPLY
P2_LITS_DIGEST="$(p2_digest "${WORK}/P2Lits.mad")"
expect_exit p2-badnum-apply 6 "${MAD}" madql apply p2-lits-badapply.madql \
	--against P2Lits.mad --out P2BadNumApplied.mad --json
expect_contains p2-badnum-apply-code '"code":"E_UNREPRESENTABLE"' p2-badnum-apply.out
expect_contains p2-badnum-apply-message 'not a numeric literal' p2-badnum-apply.out
if [[ -e "${WORK}/P2BadNumApplied.mad" ]]; then fail p2-badnum-apply-no-output "P2BadNumApplied.mad exists"; else pass p2-badnum-apply-no-output; fi
if [[ "$(p2_digest "${WORK}/P2Lits.mad")" == "${P2_LITS_DIGEST}" ]]; then
	pass p2-badnum-apply-input-unchanged
else fail p2-badnum-apply-input-unchanged "apply input changed"; fi
python3 -I "${WORK}/p2-mutate.py" bad-predicate "${WORK}/P2Lits.mad" \
	"${WORK}/P2BadStored.mad" id "0 OR 1=1"
expect_exit p2-badnum-emit 6 "${MAD}" madql emit P2BadStored.mad \
	--out P2BadStored.emitted.madql --json
expect_contains p2-badnum-emit-code '"code":"E_UNREPRESENTABLE"' p2-badnum-emit.out
expect_contains p2-badnum-emit-message 'numeric field' p2-badnum-emit.out
if [[ -e "${WORK}/P2BadStored.emitted.madql" ]]; then fail p2-badnum-emit-no-output "emitted text exists"; else pass p2-badnum-emit-no-output; fi

# Emit refuses a stored partial leaf projection instead of emitting text that
# apply/save would reject.
python3 -I "${WORK}/p2-mutate.py" delete-field "${WORK}/P2Date.mad" "${WORK}/P2Partial.mad" code
expect_exit p2-partial-emit 6 "${MAD}" madql emit P2Partial.mad \
	--out P2Partial.emitted.madql --json
expect_contains p2-partial-emit-code '"code":"E_UNREPRESENTABLE"' p2-partial-emit.out
expect_contains p2-partial-emit-message 'does not project every captured field' p2-partial-emit.out
if [[ -e "${WORK}/P2Partial.emitted.madql" ]]; then fail p2-partial-emit-no-output "partial text exists"; else pass p2-partial-emit-no-output; fi

# Apply refuses a leaf source binding swap instead of keeping the old source.
cat >"${WORK}/P2Swap.madql" <<'EOF'
MADQL 1;
SOURCE qa;
SOURCE qb;
QUERY qa ON qa AS
  SELECT x.id, x.label FROM t AS x;
QUERY qb ON qb AS
  SELECT y.id, y.label FROM t AS y;
QUERY qroot AS
  SELECT a.id AS aid, b.label AS blabel
  FROM qa AS a INNER JOIN qb AS b ON a.id = b.id;
ROOT qroot;
EOF
expect_exit p2-swap-check 0 "${MAD}" check P2Swap.madql --bindings p2-swap-bindings.json \
	--snapshot p2-swap-qa.schema.json --snapshot p2-swap-qb.schema.json --for-save --json
expect_contains p2-swap-saveable '"saveable":true' p2-swap-check.out
expect_exit p2-swap-save 0 "${MAD}" madql save P2Swap.madql --bindings p2-swap-bindings.json \
	--snapshot p2-swap-qa.schema.json --snapshot p2-swap-qb.schema.json --out P2Swap.mad --json
expect_exit p2-swap-emit 0 "${MAD}" madql emit P2Swap.mad --out p2-swap.emitted.madql --json
expect_exit p2-swap-apply-noop 0 "${MAD}" madql apply p2-swap.emitted.madql \
	--against P2Swap.mad --out P2Swap-applied.mad --json
expect_exit p2-swap-diff 0 "${MAD}" diff P2Swap.mad P2Swap-applied.mad --scope all --exit-code
python3 -I - "${WORK}" <<'PYSWAP'
import os, sys
work = sys.argv[1]
text = open(os.path.join(work, "p2-swap.emitted.madql")).read()
text = text.replace("QUERY qa ON qa AS", "QUERY qa ON SWAP AS", 1)
assert "QUERY qa ON SWAP AS" in text
text = text.replace("QUERY qb ON qb AS", "QUERY qb ON qa AS", 1)
assert "QUERY qb ON qa AS" in text
text = text.replace("QUERY qa ON SWAP AS", "QUERY qa ON qb AS", 1)
open(os.path.join(work, "p2-swap-swapped.madql"), "w").write(text)
PYSWAP
P2_SWAP_DIGEST="$(p2_digest "${WORK}/P2Swap.mad")"
expect_exit p2-swap-swapped-apply 6 "${MAD}" madql apply p2-swap-swapped.madql \
	--against P2Swap.mad --out P2Swap-swapped.mad --json
expect_contains p2-swap-swapped-code '"code":"E_UNSUPPORTED"' p2-swap-swapped-apply.out
expect_contains p2-swap-swapped-message 'source binding' p2-swap-swapped-apply.out
if [[ -e "${WORK}/P2Swap-swapped.mad" ]]; then fail p2-swap-swapped-no-output "swap output exists"; else pass p2-swap-swapped-no-output; fi
if [[ "$(p2_digest "${WORK}/P2Swap.mad")" == "${P2_SWAP_DIGEST}" ]]; then
	pass p2-swap-input-unchanged
else fail p2-swap-input-unchanged "swap input changed"; fi

# Composing decimal field-to-field comparison: check --for-save E_TYPE, save
# and apply refuse with E_UNREPRESENTABLE, with no output and no temp files.
cat >"${WORK}/P2BadDecimal.madql" <<'EOF'
MADQL 1;
SOURCE sales;
QUERY customers ON sales AS
  SELECT c.customer_id, c.name, c.region, c.credit_limit, c.active, c.since, c.note FROM customers AS c;
QUERY orders ON sales AS
  SELECT o.order_id, o.customer_id, o.status, o.amount FROM orders AS o;
QUERY badbase AS
  SELECT c.customer_id AS customer_id, o.order_id AS order_id
  FROM customers AS c INNER JOIN orders AS o ON c.customer_id = o.customer_id
  WHERE c.credit_limit > o.amount;
ROOT badbase;
EOF
expect_exit p2-baddecimal-check 6 "${MAD}" check P2BadDecimal.madql --bindings p2-bindings.json \
	--snapshot p2-sales.schema.json --for-save --json
expect_contains p2-baddecimal-check-code '"code":"E_TYPE"' p2-baddecimal-check.out
expect_contains p2-baddecimal-check-message 'exact decimal' p2-baddecimal-check.out
expect_exit p2-baddecimal-save 6 "${MAD}" madql save P2BadDecimal.madql \
	--bindings p2-bindings.json --snapshot p2-sales.schema.json \
	--out P2BadDecimal.mad --json
expect_contains p2-baddecimal-save-code '"code":"E_UNREPRESENTABLE"' p2-baddecimal-save.out
expect_contains p2-baddecimal-save-message 'exact decimal' p2-baddecimal-save.out
if [[ -e "${WORK}/P2BadDecimal.mad" ]]; then fail p2-baddecimal-no-output "P2BadDecimal.mad exists"; else pass p2-baddecimal-no-output; fi
cat >"${WORK}/P2BaseDecimal.madql" <<'EOF'
MADQL 1;
SOURCE sales;
QUERY customers ON sales AS
  SELECT c.customer_id, c.name, c.region, c.credit_limit, c.active, c.since, c.note FROM customers AS c;
QUERY orders ON sales AS
  SELECT o.order_id, o.customer_id, o.status, o.amount FROM orders AS o;
QUERY badbase AS
  SELECT c.customer_id AS customer_id, o.order_id AS order_id
  FROM customers AS c INNER JOIN orders AS o ON c.customer_id = o.customer_id;
ROOT badbase;
EOF
expect_exit p2-basedecimal-save 0 "${MAD}" madql save P2BaseDecimal.madql \
	--bindings p2-bindings.json --snapshot p2-sales.schema.json \
	--out P2BaseDecimal.mad --json
expect_exit p2-basedecimal-emit 0 "${MAD}" madql emit P2BaseDecimal.mad \
	--out p2-basedecimal.emitted.madql --json
python3 -I - "${WORK}" <<'PYDECIMAL'
import os, sys
work = sys.argv[1]
text = open(os.path.join(work, "p2-basedecimal.emitted.madql")).read()
start = text.index("QUERY badbase AS")
end = text.index(";", start)
block = text[start:end]
assert "WHERE" not in block, block
block = block.rstrip() + "\n  WHERE c.credit_limit > o.amount"
text = text[:start] + block + text[end:]
open(os.path.join(work, "p2-baddecimal-apply.madql"), "w").write(text)
PYDECIMAL
P2_BASEDEC_DIGEST="$(p2_digest "${WORK}/P2BaseDecimal.mad")"
expect_exit p2-baddecimal-apply 6 "${MAD}" madql apply p2-baddecimal-apply.madql \
	--against P2BaseDecimal.mad --out P2BadDecimalApplied.mad --json
expect_contains p2-baddecimal-apply-code '"code":"E_UNREPRESENTABLE"' p2-baddecimal-apply.out
expect_contains p2-baddecimal-apply-message 'exact decimal' p2-baddecimal-apply.out
if [[ -e "${WORK}/P2BadDecimalApplied.mad" ]]; then fail p2-baddecimal-apply-no-output "decimal apply output exists"; else pass p2-baddecimal-apply-no-output; fi
if [[ "$(p2_digest "${WORK}/P2BaseDecimal.mad")" == "${P2_BASEDEC_DIGEST}" ]]; then
	pass p2-baddecimal-apply-input-unchanged
else fail p2-baddecimal-apply-input-unchanged "decimal apply input changed"; fi

# Apply never replaces an existing destination and never leaves temp files.
cp "${WORK}/P2Lits.mad" "${WORK}/P2Lits-conflict.mad"
P2_CONFLICT_DIGEST="$(p2_digest "${WORK}/P2Lits-conflict.mad")"
expect_exit p2-apply-conflict 7 "${MAD}" madql apply p2-lits.emitted.madql \
	--against P2Lits.mad --out P2Lits-conflict.mad --json
expect_contains p2-apply-conflict-code '"code":"E_CONFLICT"' p2-apply-conflict.out
if [[ "$(p2_digest "${WORK}/P2Lits-conflict.mad")" == "${P2_CONFLICT_DIGEST}" && \
      "$(p2_digest "${WORK}/P2Lits.mad")" == "${P2_LITS_DIGEST}" ]]; then
	pass p2-apply-conflict-unchanged
else fail p2-apply-conflict-unchanged "conflict changed a document"; fi

# Modern MADQL with a typed parameter is persisted, emitted and refreshed.
cat >"${WORK}/P2Candidate.madql" <<'EOF'
-- leading comment before standalone syntax
/* block comment */
PARAMETER p INTEGER;
SELECT i.id, i.price
FROM lits.items AS i
WHERE i.id >= :p
ORDER BY i.id ASC;
EOF
expect_exit p2-candidate-check 0 "${MAD}" check P2Candidate.madql \
	--bindings p2-lits-bindings.json --snapshot p2-lits.schema.json --for-save --json
expect_contains p2-candidate-check-saveable '"saveable":true' p2-candidate-check.out
expect_exit p2-candidate-save 0 "${MAD}" madql save P2Candidate.madql \
	--bindings p2-lits-bindings.json --snapshot p2-lits.schema.json \
	--out P2Candidate.mad --json
expect_exit p2-candidate-emit 0 "${MAD}" madql emit P2Candidate.mad --out p2-candidate.emitted.madql --json
expect_contains p2-candidate-emit-param 'PARAMETER p INTEGER' p2-candidate.emitted.madql
expect_contains p2-candidate-emit-bind 'WHERE i.id >= :p' p2-candidate.emitted.madql

no_temp_artifacts p2-no-temp-artifacts

# ------------------------------------------- Stage 3E.3B data integrity ---
if python3 -I "${SCRIPT_DIR}/run-data-integrity-3e3b-tests.py" --mad "${MAD}" >"${WORK}/data-integrity-3e3b.out" 2>&1; then
	pass data-integrity-3e3b
else
	fail data-integrity-3e3b "$(tail -20 "${WORK}/data-integrity-3e3b.out" | tr '\n' ' ')"
fi

# ------------------------------------------- Stage 3E.3B.1 aggregates -------
if python3 -I "${SCRIPT_DIR}/run-aggregate-render-tests.py" --mad "${MAD}" >"${WORK}/aggregate-render-3e3b1.out" 2>&1; then
	pass aggregate-render-3e3b1
else
	fail aggregate-render-3e3b1 "$(tail -20 "${WORK}/aggregate-render-3e3b1.out" | tr '\n' ' ')"
fi

# ------------------------------------------- Stage 3E.3B.3 row ids ----------
if python3 -I "${SCRIPT_DIR}/run-rowid-3e3b3-tests.py" --mad "${MAD}" >"${WORK}/rowid-render-3e3b3.out" 2>&1; then
	pass rowid-render-3e3b3
else
	fail rowid-render-3e3b3 "$(tail -20 "${WORK}/rowid-render-3e3b3.out" | tr '\n' ' ')"
fi

echo
echo "MADAUTHOR $((${PASS})) passed, $((${FAIL})) failed"
[[ ${FAIL} -eq 0 ]]
