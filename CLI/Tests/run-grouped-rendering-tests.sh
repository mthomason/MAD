#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-grouped-rendering-tests.sh -- grouped report rendering on the headless path.
#
#  Covers the S2-03/S2-04 rendering items with offline SQLite fixtures:
#    * an actual RptqDocumentElementGroupKey element in a group header (not a
#      data-field substitute), the same values as the existing grouped fixture
#      (North 42.50, South 1234.50, total 1277.00), and a separate bounded
#      data-field-in-header positive control;
#    * nested groups, NULL group keys and boundaries, a repeated inner key
#      across an outer boundary, detail retention, group/report totals;
#    * explicit page breaks after group footers and automatic pagination;
#    * styles, section visibility, numeric scale and two locales on the same
#      reviewed result through label catalogs, for a composed root and child.
#
#  Conditional formatting is not represented in the document model or the layout
#  interchange: RptqDocumentSection carries visibility, and elements carry
#  static typography and numeric format; there are no formatting rules.  This
#  suite exercises those available controls across locales and does not invent a
#  conditional-formatting model.
#
#  Usage:
#    CLI/Tests/run-grouped-rendering-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-grouped-rendering-tests.sh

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-grouped-rendering.XXXXXX")"
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
cleanup() { rm -rf "${WORK}"; }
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

expect_not_contains() {
	if grep -qF -- "$2" "$3" 2>/dev/null; then fail "$1" "unexpected '$2' in $3"; else pass "$1"; fi
}

sha256_of() {
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | cut -d' ' -f1
	else
		sha256sum "$1" | cut -d' ' -f1
	fi
}

cd "${WORK}"

# ---------------------------------------------------------------- fixture data ---
python3 -I - "${WORK}" <<'PY'
import json, os, sqlite3, sys
work = sys.argv[1]

def make_db(name, sql):
    path = os.path.join(work, name)
    db = sqlite3.connect(path)
    db.executescript(sql)
    db.commit(); db.close()
    stem = os.path.splitext(name)[0]
    json.dump({stem: {"driver": "sqlite3", "file": name}},
              open(os.path.join(work, stem + "-bindings.json"), "w"))

make_db("sales.sqlite3",
    "CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, territory TEXT, amount NUMERIC(12,2));"
    "INSERT INTO sales VALUES (1,'North','East',40.00),(2,'North','West',2.50),"
    "(3,'South','West',1234.50),(4,'South','West',0.00);")
make_db("nested.sqlite3",
    "CREATE TABLE nested(id INTEGER PRIMARY KEY, region TEXT, territory TEXT, amount NUMERIC(12,2));"
    "INSERT INTO nested VALUES "
    "(1,NULL,NULL,10.00),(2,NULL,'East',5.00),"
    "(3,'North','East',1.00),(4,'North','West',2.00),"
    "(5,'South','West',4.00),(6,'South','West',8.00);")
make_db("items.sqlite3",
    "CREATE TABLE items(id INTEGER PRIMARY KEY, grp TEXT, amount NUMERIC(12,2));"
    "INSERT INTO items VALUES (1,'A',10.00),(2,'A',5.00),"
    "(3,'B',20.00),(4,'B',30.00),(5,'C',40.00);")
make_db("targets.sqlite3",
    "CREATE TABLE targets(id INTEGER PRIMARY KEY, region TEXT, goal NUMERIC(12,2));"
    "INSERT INTO targets VALUES (1,'North',100.00),(2,'South',200.00);")

open(os.path.join(work, "sales.madql"), "w").write(
    "MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
    "  SELECT s.id, s.region, s.territory, s.amount FROM sales AS s ORDER BY s.region ASC;\n"
    "ROOT sales;\n")
open(os.path.join(work, "nested.madql"), "w").write(
    "MADQL 1;\nSOURCE nested;\nQUERY nested ON nested AS\n"
    "  SELECT n.id, n.region, n.territory, n.amount FROM nested AS n ORDER BY n.region ASC;\n"
    "ROOT nested;\n")
open(os.path.join(work, "items.madql"), "w").write(
    "MADQL 1;\nSOURCE items;\nQUERY items ON items AS\n"
    "  SELECT i.id, i.grp, i.amount FROM items AS i ORDER BY i.grp ASC;\n"
    "ROOT items;\n")
open(os.path.join(work, "targets.madql"), "w").write(
    "MADQL 1;\nSOURCE targets;\nQUERY targets ON targets AS\n"
    "  SELECT t.id, t.region, t.goal FROM targets AS t ORDER BY t.region ASC;\n"
    "ROOT targets;\n")
PY

for name in sales nested items targets; do
	expect_exit "${name}-capture" 0 "${MAD}" sources capture --bindings "${name}-bindings.json" \
		--source "${name}" --out "${name}.schema.json" --json
	expect_exit "${name}-save" 0 "${MAD}" madql save "${name}.madql" --bindings "${name}-bindings.json" \
		--snapshot "${name}.schema.json" --out "${name}.mad" --json
	expect_exit "${name}-layout-init" 0 "${MAD}" layout init "${name}.mad" --style table \
		--out "${name}-init.json" --json
done

# -------------------------------------------------- 1. basic group-key fixture ---
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]

def section_id(layout, type_name):
    return next(s["id"] for s in layout["sections"] if s["type"] == type_name)

def build_grouped_layout(name, group_field, key_kind, key_extra, key_text,
                         caption, style):
    path = os.path.join(work, name + "-init.json")
    layout = json.load(open(path))
    layout["elements"] = []
    detail = section_id(layout, "detail")
    rfooter = section_id(layout, "report-footer")
    header = max(s["id"] for s in layout["sections"]) + 1
    footer = header + 1
    layout["groups"] = [{"index": 1, "field": group_field, "sections": [header, footer],
                         "sort": 0, "weight": 1}]
    layout["sections"] += [
        {"group": 1, "groupField": group_field, "height": 30, "id": header,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 1, "groupField": group_field, "height": 30, "id": footer,
         "pageBreak": False, "type": "group-footer", "visible": True}]
    eid = 1
    def add(kind, section, x, y, extra):
        nonlocal eid
        base = {"id": eid, "kind": kind, "section": section,
                "frame": {"x": x, "y": y, "width": 200, "height": 20},
                "style": {"size": 10}}
        base.update(extra)
        eid += 1
        layout["elements"].append(base)
    key_extra = dict(key_extra)
    if key_text is not None:
        key_extra["text"] = key_text
    add(key_kind, header, 8, 2, key_extra)
    add("static-label", header, 220, 2, {"text": caption, "style": style})
    add("data-field", detail, 8, 2, {"field": "s.amount", "text": "[s.amount]"})
    add("aggregate", footer, 8, 2,
        {"aggregate": {"function": "sum", "field": "s.amount", "scope": "group", "group": 1}})
    add("aggregate", rfooter, 8, 2,
        {"aggregate": {"function": "sum", "field": "s.amount", "scope": "report"}})
    return layout

key_style = {"font": "Courier New", "size": 11, "bold": True, "italic": True,
             "underline": True, "strikethrough": True, "horizontal": 2}
caption_style = {"size": 10, "bold": True, "horizontal": 1}
json.dump(build_grouped_layout(
    "sales", "s.region", "group-key", {"group": 1, "style": key_style}, None,
    "Region", caption_style),
    open(os.path.join(work, "basic.layout.json"), "w"), sort_keys=True)

# The separate positive control: a bounded detail field in the group header,
# no group-key element.
control = build_grouped_layout(
    "sales", "s.region", "data-field", {"field": "s.region", "text": "[s.region]",
                                        "style": {"size": 10}}, None,
    "Region", {"size": 10})
json.dump(control, open(os.path.join(work, "control.layout.json"), "w"), sort_keys=True)

# Visibility variant: hide the group header band; grouping, detail and totals
# remain and the header renders no lines.
hidden = build_grouped_layout(
    "sales", "s.region", "group-key", {"group": 1, "style": key_style}, None,
    "Region", caption_style)
hidden["sections"] = [
    dict(s, visible=False) if s["type"] == "group-header" else s for s in hidden["sections"]
]
json.dump(hidden, open(os.path.join(work, "hidden-header.layout.json"), "w"), sort_keys=True)

# Invalid group reference: the model declares only group 1.
invalid = build_grouped_layout(
    "sales", "s.region", "group-key", {"group": 2, "style": key_style}, None,
    "Region", caption_style)
json.dump(invalid, open(os.path.join(work, "invalid-group.layout.json"), "w"), sort_keys=True)
PY

expect_exit basic-layout-check 0 "${MAD}" layout check basic.layout.json \
	--against sales.mad --json
expect_exit basic-layout-apply 0 "${MAD}" layout apply basic.layout.json \
	--against sales.mad --out Basic.mad --json
expect_exit basic-refresh 0 "${MAD}" refresh Basic.mad --json
expect_exit basic-json-report 0 "${MAD}" export Basic.mad --cached --format json-report \
	--out basic.json --json
expect_exit basic-html 0 "${MAD}" export Basic.mad --cached --format html \
	--out basic.html --json
expect_exit basic-pdf 0 "${MAD}" export Basic.mad --cached --format pdf \
	--out basic.pdf --json

python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "basic.json")))
lines = []
sections = []
for page in d["report"]["pages"]:
    for section in page["sections"]:
        entries = []
        for row in section["rows"]:
            for line in row["lines"]:
                entry = (line["kind"], line.get("text"))
                entries.append(entry)
                lines.append(entry)
        if entries or section["type"] in ("GroupHeader", "GroupFooter"):
            sections.append((section["type"], section["groupLevel"], section["visible"], entries))
assert len(d["report"]["pages"]) == 1, len(d["report"]["pages"])
group_keys = [text for kind, text in lines if kind == "GroupKey"]
assert group_keys == ["North", "South"], group_keys
assert [text for kind, text in lines if kind == "LabelDynamic"] == ["40.00", "2.50", "1234.50", "0.00"]
assert [text for kind, text in lines if kind == "Aggregate"] == ["42.50", "1234.50", "1277.00"]
# Group boundaries: header, its two detail rows, then its footer.
kinds = [k for k, _ in lines]
assert kinds == ["GroupKey", "LabelStatic", "LabelDynamic", "LabelDynamic",
                 "Aggregate", "GroupKey", "LabelStatic", "LabelDynamic",
                 "LabelDynamic", "Aggregate", "Aggregate"], kinds
assert [t for t, _, _, _ in sections if t in ("GroupHeader", "GroupFooter")] == \
       ["GroupHeader", "GroupFooter", "GroupHeader", "GroupFooter"], sections
html = open(os.path.join(work, "basic.html"), encoding="utf-8").read()
assert "data-kind=\"GroupKey\"" in html
assert ">North<" in html and ">South<" in html
assert "Courier New" in html and "font-weight:bold" in html
assert "font-style:italic" in html and "text-decoration:underline line-through" in html
assert "text-align:right" in html and "text-align:center" in html
assert "<null>" not in html and "NSUndefined" not in html
PY
if [[ $? -eq 0 ]]; then pass basic-group-key-rendering-and-style; else
	fail basic-group-key-rendering-and-style "basic group-key output mismatch"
fi

# Where the platform has a PDF text extractor, compare the Core Graphics
# (macOS) or Cairo (headless) PDF with the walked lines the json-report holds.
if command -v pdftotext >/dev/null 2>&1; then
	pdftotext -layout "${WORK}/basic.pdf" "${WORK}/basic.pdf.txt"
	python3 -I - "${WORK}/basic.json" "${WORK}/basic.pdf.txt" <<'PY'
import json, os, re, sys
work = sys.argv[1]
pdf_text = re.sub(r"\s+", " ", open(sys.argv[2], encoding="utf-8").read())
d = json.load(open(sys.argv[1]))
for page in d["report"]["pages"]:
    for section in page["sections"]:
        for row in section["rows"]:
            for line in row["lines"]:
                text = (line.get("text") or "").strip()
                if text:
                    assert text in pdf_text, (text, pdf_text)
for expected in ("North", "South", "Region", "42.50", "1234.50", "1277.00"):
    assert expected in pdf_text, (expected, pdf_text)
PY
	if [[ $? -eq 0 ]]; then pass basic-group-key-pdf-matches-walk; else
		fail basic-group-key-pdf-matches-walk "basic PDF text does not match the json-report walk"
	fi
fi

expect_exit control-layout-check 0 "${MAD}" layout check control.layout.json \
	--against sales.mad --json
expect_exit control-layout-apply 0 "${MAD}" layout apply control.layout.json \
	--against sales.mad --out Control.mad --json
expect_exit control-refresh 0 "${MAD}" refresh Control.mad --json
expect_exit control-json-report 0 "${MAD}" export Control.mad --cached --format json-report \
	--out control.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "control.json")))
headers, bodies, aggregates = [], [], []
for page in d["report"]["pages"]:
    for section in page["sections"]:
        lines = [(line["kind"], line.get("text"))
                 for row in section["rows"] for line in row["lines"]]
        if section["type"] == "GroupHeader":
            headers.append(lines)
        elif section["type"] == "Body":
            bodies.append(lines)
        elif section["type"] == "GroupFooter":
            aggregates.extend(t for k, t in lines if k == "Aggregate")
        elif section["type"] == "ReportFooter":
            aggregates.extend(t for k, t in lines if k == "Aggregate")
# The bounded detail field in the header is the positive control.
assert headers == [
    [("LabelDynamic", "North"), ("LabelStatic", "Region")],
    [("LabelDynamic", "South"), ("LabelStatic", "Region")],
], headers
assert [t for line in bodies for k, t in line if k == "LabelDynamic"] == \
       ["40.00", "2.50", "1234.50", "0.00"]
assert aggregates == ["42.50", "1234.50", "1277.00"], aggregates
assert not any(k == "GroupKey" for section_lines in headers for k, _ in section_lines)
PY
if [[ $? -eq 0 ]]; then pass bounded-data-field-header-positive-control; else
	fail bounded-data-field-header-positive-control "positive control mismatch"
fi

expect_exit hidden-header-layout-apply 0 "${MAD}" layout apply hidden-header.layout.json \
	--against sales.mad --out HiddenHeader.mad --json
expect_exit hidden-header-refresh 0 "${MAD}" refresh HiddenHeader.mad --json
expect_exit hidden-header-json 0 "${MAD}" export HiddenHeader.mad --cached --format json-report \
	--out hidden-header.json --json
expect_exit hidden-header-html 0 "${MAD}" export HiddenHeader.mad --cached --format html \
	--out hidden-header.html --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "hidden-header.json")))
headers = [s for p in d["report"]["pages"] for s in p["sections"] if s["type"] == "GroupHeader"]
assert len(headers) == 2, len(headers)
assert all(not s["visible"] for s in headers), headers
assert all(not any(row["lines"] for row in s["rows"]) for s in headers), headers
lines = [line.get("text") for p in d["report"]["pages"] for s in p["sections"]
         for row in s["rows"] for line in row["lines"]]
assert "GroupKey" not in [line["kind"] for p in d["report"]["pages"] for s in p["sections"]
                          for row in s["rows"] for line in row["lines"]]
assert lines.count("40.00") == 1 and lines.count("1234.50") == 2
assert "42.50" in lines and "1234.50" in lines and "1277.00" in lines
html = open(os.path.join(work, "hidden-header.html"), encoding="utf-8").read()
assert "data-kind=\"GroupKey\"" not in html
assert "Region" not in html
PY
if [[ $? -eq 0 ]]; then pass section-visibility-hides-group-header-keeps-grouping; else
	fail section-visibility-hides-group-header-keeps-grouping "hidden header output mismatch"
fi

expect_exit invalid-group-layout-check 6 "${MAD}" layout check invalid-group.layout.json \
	--against sales.mad --json
expect_contains invalid-group-code 'unknown-group' \
	"${WORK}/invalid-group-layout-check.out"
expect_exit invalid-group-apply 6 "${MAD}" layout apply invalid-group.layout.json \
	--against sales.mad --out InvalidGroup.mad --json
if [[ ! -e "${WORK}/InvalidGroup.mad" ]]; then pass invalid-group-no-output; else
	fail invalid-group-no-output "layout apply wrote a document for an unknown group reference"
fi

# ------------------------------------------------- 2. nested groups and NULLs ---
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
layout = json.load(open(os.path.join(work, "nested-init.json")))
layout["elements"] = []
detail = next(s["id"] for s in layout["sections"] if s["type"] == "detail")
rfooter = next(s["id"] for s in layout["sections"] if s["type"] == "report-footer")
h1 = max(s["id"] for s in layout["sections"]) + 1
f1, h2, f2 = h1 + 1, h1 + 2, h1 + 3
layout["groups"] = [
    {"index": 1, "field": "n.region", "sections": [h1, f1], "sort": 0, "weight": 1},
    {"index": 2, "field": "n.territory", "sections": [h2, f2], "sort": 0, "weight": 2}]
layout["sections"] += [
    {"group": 1, "groupField": "n.region", "height": 30, "id": h1,
     "pageBreak": False, "type": "group-header", "visible": True},
    {"group": 1, "groupField": "n.region", "height": 30, "id": f1,
     "pageBreak": False, "type": "group-footer", "visible": True},
    {"group": 2, "groupField": "n.territory", "height": 30, "id": h2,
     "pageBreak": False, "type": "group-header", "visible": True},
    {"group": 2, "groupField": "n.territory", "height": 30, "id": f2,
     "pageBreak": False, "type": "group-footer", "visible": True}]
eid = 1
def add(kind, section, x, y, extra):
    global eid
    base = {"id": eid, "kind": kind, "section": section,
            "frame": {"x": x, "y": y, "width": 180, "height": 18},
            "style": {"size": 10}}
    base.update(extra)
    eid += 1
    layout["elements"].append(base)
add("group-key", h1, 8, 2, {"group": 1, "style": {"bold": True, "size": 12}})
add("static-label", h1, 220, 2, {"text": "OUTER"})
add("group-key", h2, 24, 2, {"group": 2, "style": {"italic": True, "size": 11}})
add("static-label", h2, 220, 2, {"text": "INNER"})
add("data-field", detail, 8, 2, {"field": "n.amount", "text": "[n.amount]"})
add("aggregate", f2, 24, 2, {"aggregate": {"function": "sum", "field": "n.amount", "scope": "group", "group": 2}})
add("aggregate", f1, 8, 2, {"aggregate": {"function": "sum", "field": "n.amount", "scope": "group", "group": 1}})
add("aggregate", rfooter, 8, 2, {"aggregate": {"function": "sum", "field": "n.amount", "scope": "report"}})
json.dump(layout, open(os.path.join(work, "nested.layout.json"), "w"), sort_keys=True)
PY

expect_exit nested-layout-check 0 "${MAD}" layout check nested.layout.json --against nested.mad --json
expect_exit nested-layout-apply 0 "${MAD}" layout apply nested.layout.json \
	--against nested.mad --out NestedReport.mad --json
expect_exit nested-refresh 0 "${MAD}" refresh NestedReport.mad --json
expect_exit nested-json 0 "${MAD}" export NestedReport.mad --cached --format json-report \
	--out nested.json --json
expect_exit nested-html 0 "${MAD}" export NestedReport.mad --cached --format html \
	--out nested.html --json
expect_exit nested-emit 0 "${MAD}" layout emit NestedReport.mad --out nested-emitted.layout.json --json

python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "nested.json")))
sections = []
for page in d["report"]["pages"]:
    for section in page["sections"]:
        entries = [line.get("text") for row in section["rows"] for line in row["lines"]]
        if entries:
            sections.append((section["type"], section["groupLevel"], entries))
expected = [
    ("GroupHeader", 0, ["", "OUTER"]),
    ("GroupHeader", 1, ["", "INNER"]),
    ("Body", None, ["10.00"]),
    ("GroupFooter", 1, ["10.00"]),
    ("GroupHeader", 1, ["East", "INNER"]),
    ("Body", None, ["5.00"]),
    ("GroupFooter", 1, ["5.00"]),
    ("GroupFooter", 0, ["15.00"]),
    ("GroupHeader", 0, ["North", "OUTER"]),
    ("GroupHeader", 1, ["East", "INNER"]),
    ("Body", None, ["1.00"]),
    ("GroupFooter", 1, ["1.00"]),
    ("GroupHeader", 1, ["West", "INNER"]),
    ("Body", None, ["2.00"]),
    ("GroupFooter", 1, ["2.00"]),
    ("GroupFooter", 0, ["3.00"]),
    ("GroupHeader", 0, ["South", "OUTER"]),
    ("GroupHeader", 1, ["West", "INNER"]),
    ("Body", None, ["4.00"]),
    ("Body", None, ["8.00"]),
    ("GroupFooter", 1, ["12.00"]),
    ("GroupFooter", 0, ["12.00"]),
    ("ReportFooter", None, ["30.00"]),
]
assert sections == expected, "\n".join(str(s) for s in sections)
html = open(os.path.join(work, "nested.html"), encoding="utf-8").read()
assert "<null>" not in html
# The repeated inner key opens a header under both North and South.
assert html.count(">West<") == 2
assert html.count('data-kind="GroupKey"') == 8
# Round-trip: emitted group-key elements keep their 1-based model group ids.
emitted = json.load(open(os.path.join(work, "nested-emitted.layout.json")))
group_keys = sorted(e["group"] for e in emitted["elements"] if e["kind"] == "group-key")
assert group_keys == [1, 2], group_keys
assert [g["field"] for g in emitted["groups"]] == ["n.region", "n.territory"], emitted["groups"]
PY
if [[ $? -eq 0 ]]; then pass nested-groups-nulls-boundaries-and-totals; else
	fail nested-groups-nulls-boundaries-and-totals "nested group output mismatch"
fi

# The layout's weights define the level order, not the groups array's order.
# Swap the two weights: group index 1 (region) becomes the inner level and
# group index 2 (territory) the outer level.  Group-key and aggregate group
# references must resolve to their declared group's sorted level.
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
layout = json.load(open(os.path.join(work, "nested.layout.json")))
for group in layout["groups"]:
    group["weight"] = 1 if group["field"] == "n.territory" else 2
json.dump(layout, open(os.path.join(work, "reordered.layout.json"), "w"), sort_keys=True)
PY
expect_exit reordered-layout-check 0 "${MAD}" layout check reordered.layout.json \
	--against nested.mad --json
expect_exit reordered-layout-apply 0 "${MAD}" layout apply reordered.layout.json \
	--against nested.mad --out Reordered.mad --json
expect_exit reordered-refresh 0 "${MAD}" refresh Reordered.mad --json
expect_exit reordered-json 0 "${MAD}" export Reordered.mad --cached --format json-report \
	--out reordered.json --json
expect_exit reordered-emit 0 "${MAD}" layout emit Reordered.mad \
	--out reordered-emitted.layout.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "reordered.json")))
sections = []
for page in d["report"]["pages"]:
    for section in page["sections"]:
        entries = [line.get("text") for row in section["rows"] for line in row["lines"]]
        if entries:
            sections.append((section["type"], section["groupLevel"], entries))
expected = [
    ("GroupHeader", 0, ["", "INNER"]),
    ("GroupHeader", 1, ["", "OUTER"]),
    ("Body", None, ["10.00"]),
    ("GroupFooter", 1, ["10.00"]),
    ("GroupFooter", 0, ["10.00"]),
    ("GroupHeader", 0, ["East", "INNER"]),
    ("GroupHeader", 1, ["", "OUTER"]),
    ("Body", None, ["5.00"]),
    ("GroupFooter", 1, ["5.00"]),
    ("GroupHeader", 1, ["North", "OUTER"]),
    ("Body", None, ["1.00"]),
    ("GroupFooter", 1, ["1.00"]),
    ("GroupFooter", 0, ["6.00"]),
    ("GroupHeader", 0, ["West", "INNER"]),
    ("GroupHeader", 1, ["North", "OUTER"]),
    ("Body", None, ["2.00"]),
    ("GroupFooter", 1, ["2.00"]),
    ("GroupHeader", 1, ["South", "OUTER"]),
    ("Body", None, ["4.00"]),
    ("Body", None, ["8.00"]),
    ("GroupFooter", 1, ["12.00"]),
    ("GroupFooter", 0, ["14.00"]),
    ("ReportFooter", None, ["30.00"]),
]
assert sections == expected, "\n".join(str(s) for s in sections)
emitted = json.load(open(os.path.join(work, "reordered-emitted.layout.json")))
assert [g["field"] for g in emitted["groups"]] == ["n.territory", "n.region"], emitted["groups"]
section_group = {s["id"]: s["group"] for s in emitted["sections"]}
for element in emitted["elements"]:
    if element["kind"] == "group-key":
        assert element["group"] == section_group[element["section"]], element
    elif element["kind"] == "aggregate" and element["aggregate"]["scope"] == "group":
        assert element["aggregate"]["group"] == section_group[element["section"]], element
PY
if [[ $? -eq 0 ]]; then pass weight-order-maps-group-references-to-sorted-levels; else
	fail weight-order-maps-group-references-to-sorted-levels "reordered group weight output mismatch"
fi

# ---------------------------------------------------------- 3. pagination ---
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
base = json.load(open(os.path.join(work, "items-init.json")))
base["elements"] = []
sections = {s["type"]: s["id"] for s in base["sections"]}
h = max(s["id"] for s in base["sections"]) + 1
f = h + 1
base["groups"] = [{"index": 1, "field": "i.grp", "sections": [h, f], "sort": 0, "weight": 1}]
base["sections"] += [
    {"group": 1, "groupField": "i.grp", "height": 30, "id": h,
     "pageBreak": False, "type": "group-header", "visible": True},
    {"group": 1, "groupField": "i.grp", "height": 30, "id": f,
     "pageBreak": True, "type": "group-footer", "visible": True}]
eid = 1
def add(layout, kind, section, x, y, extra):
    global eid
    d = {"id": eid, "kind": kind, "section": section,
         "frame": {"x": x, "y": y, "width": 170, "height": 18}, "style": {"size": 10}}
    d.update(extra)
    eid += 1
    layout["elements"].append(d)
add(base, "static-label", sections["page-header"], 8, 2, {"text": "PAGE HEAD"})
add(base, "group-key", h, 8, 2, {"group": 1, "style": {"bold": True, "size": 12}})
add(base, "static-label", h, 220, 2, {"text": "GROUP"})
add(base, "data-field", sections["detail"], 8, 2, {"field": "i.amount", "text": "[i.amount]"})
add(base, "aggregate", f, 8, 2,
    {"aggregate": {"function": "sum", "field": "i.amount", "scope": "group", "group": 1}})
add(base, "static-label", sections["page-footer"], 8, 2, {"text": "PAGE FOOT"})
add(base, "aggregate", sections["report-footer"], 8, 2,
    {"aggregate": {"function": "sum", "field": "i.amount", "scope": "report"}})
json.dump(base, open(os.path.join(work, "paged.layout.json"), "w"), sort_keys=True)

# Automatic pagination: a tall detail band forces page breaks across groups.
auto = json.loads(json.dumps(base))
for element in auto["elements"]:
    if element["kind"] == "data-field":
        element["frame"]["height"] = 330
for section in auto["sections"]:
    if section["type"] == "group-footer":
        section["pageBreak"] = False
for element in auto["elements"]:
    if element["id"] >= 5:
        element["id"] += 100
json.dump(auto, open(os.path.join(work, "auto-paged.layout.json"), "w"), sort_keys=True)
PY
expect_exit paged-layout-apply 0 "${MAD}" layout apply paged.layout.json \
	--against items.mad --out Paged.mad --json
expect_exit paged-refresh 0 "${MAD}" refresh Paged.mad --json
expect_exit paged-json 0 "${MAD}" export Paged.mad --cached --format json-report \
	--out paged.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "paged.json")))
pages = d["report"]["pages"]
assert len(pages) == 4, len(pages)
keys, totals = [], []
for index, page in enumerate(pages):
    lines_by_section = []
    for section in page["sections"]:
        lines = [line for row in section["rows"] for line in row["lines"]]
        lines_by_section.append((section["type"], section["groupLevel"],
                                 [(l["kind"], l.get("text")) for l in lines]))
    text = [text for _, _, items in lines_by_section for _, text in items if text]
    assert "PAGE HEAD" in text, (index, text)
    assert "PAGE FOOT" in text, (index, text)
    page_keys = [t for k, t in [x for _, _, items in lines_by_section for x in items] if k == "GroupKey"]
    page_aggs = [t for k, t in [x for _, _, items in lines_by_section for x in items] if k == "Aggregate"]
    keys.append(page_keys)
    totals.append(page_aggs)
assert keys[:3] == [["A"], ["B"], ["C"]] and keys[3] == [], keys
assert totals[:3] == [["15.00"], ["50.00"], ["40.00"]], totals
assert totals[3] == ["105.00"], totals
# The footer stays on its group's page; the next group opens the next page.
assert [s["groupLevel"] for s in pages[1]["sections"] if s["type"] == "GroupHeader"] == [0]
PY
if [[ $? -eq 0 ]]; then pass page-break-after-group-footer; else
	fail page-break-after-group-footer "explicit page break output mismatch"
fi

expect_exit auto-paged-apply 0 "${MAD}" layout apply auto-paged.layout.json \
	--against items.mad --out AutoPaged.mad --json
expect_exit auto-paged-refresh 0 "${MAD}" refresh AutoPaged.mad --json
expect_exit auto-paged-json 0 "${MAD}" export AutoPaged.mad --cached --format json-report \
	--out auto-paged.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
d = json.load(open(os.path.join(work, "auto-paged.json")))
pages = d["report"]["pages"]
assert len(pages) >= 2, len(pages)
details, aggregates = [], []
for page in pages:
    lines = []
    for section in page["sections"]:
        for row in section["rows"]:
            for line in row["lines"]:
                lines.append((line["kind"], line.get("text")))
    texts = [text for _, text in lines if text]
    assert "PAGE HEAD" in texts and "PAGE FOOT" in texts, texts
    details.extend(t for k, t in lines if k == "LabelDynamic")
    aggregates.extend(t for k, t in lines if k == "Aggregate")
# Every detail row survives exactly once, in group-key order.
assert details == ["10.00", "5.00", "20.00", "30.00", "40.00"], details
assert aggregates == ["15.00", "50.00", "40.00", "105.00"], aggregates
PY
if [[ $? -eq 0 ]]; then pass automatic-pagination-retains-detail-and-totals; else
	fail automatic-pagination-retains-detail-and-totals "automatic pagination output mismatch"
fi

# --------------------------- 4. composed root and child, nested groups, locales ---
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]

def clear_and_group(layout_path, out_path, group_fields, captions, label_prefix):
    layout = json.load(open(layout_path))
    layout["elements"] = []
    sections = {s["type"]: s["id"] for s in layout["sections"]}
    fields = {f["key"].split(".")[-1]: f["key"] for f in layout["fields"]}
    eid = 1
    # page footer is hidden and holds a caption that must not render.
    hidden_footer = sections["page-footer"]
    for s in layout["sections"]:
        if s["type"] == "page-footer":
            s["visible"] = False
    def add(kind, section, x, y, extra):
        nonlocal eid
        d = {"id": eid, "kind": kind, "section": section,
             "frame": {"x": x, "y": y, "width": 190, "height": 18},
             "style": {"size": 10}}
        d.update(extra)
        eid += 1
        layout["elements"].append(d)
    add("static-label", sections["report-header"], 8, 2,
        {"text": label_prefix + " Report", "style": {"bold": True, "size": 14}})
    group_sections = []
    next_id = max(s["id"] for s in layout["sections"]) + 1
    groups = []
    for i, field in enumerate(group_fields):
        h, f = next_id, next_id + 1
        next_id += 2
        groups.append({"index": i + 1, "field": field, "sections": [h, f],
                       "sort": 0, "weight": i + 1})
        layout["sections"] += [
            {"group": i + 1, "groupField": field, "height": 28, "id": h,
             "pageBreak": False, "type": "group-header", "visible": True},
            {"group": i + 1, "groupField": field, "height": 28, "id": f,
             "pageBreak": False, "type": "group-footer", "visible": True}]
        group_sections.append((i + 1, h, f))
    layout["groups"] = groups
    for index, h, f in group_sections:
        style = {"bold": True, "size": 12, "horizontal": 2} if index == 1 else \
                {"italic": True, "size": 11, "underline": True}
        add("group-key", h, 8, 2, {"group": index, "style": style})
        add("static-label", h, 220, 2, {"text": captions[index - 1],
                                        "style": {"size": 10, "horizontal": 1}})
        add("aggregate", f, 8, 2,
            {"aggregate": {"function": "sum", "field": fields["amount"], "scope": "group", "group": index}})
        add("static-label", f, 220, 2, {"text": label_prefix + " Group " + str(index) + " Total"})
    # detail fields depend on the query's own field keys
    detail = sections["detail"]
    if "region" in fields:
        add("data-field", detail, 8, 2, {"field": fields["region"], "text": "[region]"})
    if "territory" in fields:
        add("data-field", detail, 100, 2, {"field": fields["territory"], "text": "[territory]"})
    if "amount" in fields:
        add("data-field", detail, 220, 2, {"field": fields["amount"], "text": "[amount]"})
    add("aggregate", sections["report-footer"], 8, 2,
        {"aggregate": {"function": "sum", "field": fields["amount"], "scope": "report"}})
    add("static-label", sections["report-footer"], 220, 2,
        {"text": label_prefix + " Total"})
    add("static-label", hidden_footer, 8, 2, {"text": label_prefix + " Hidden Footer"})
    json.dump(layout, open(out_path, "w"), sort_keys=True)

clear_and_group(os.path.join(work, "sales-init.json"),
                os.path.join(work, "sales.layout.json"),
                ["s.region", "s.territory"], ["Sales Region", "Sales Territory"], "Sales")
PY
# The targets layout has no groups; clear_and_group's amount field does not exist
# there (its field is goal), so author its simple detail layout explicitly.
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]
layout = json.load(open(os.path.join(work, "targets-init.json")))
layout["elements"] = []
sections = {s["type"]: s["id"] for s in layout["sections"]}
eid = 1
def add(kind, section, x, y, extra):
    global eid
    d = {"id": eid, "kind": kind, "section": section,
         "frame": {"x": x, "y": y, "width": 180, "height": 18}, "style": {"size": 10}}
    d.update(extra)
    eid += 1
    layout["elements"].append(d)
add("static-label", sections["report-header"], 8, 2, {"text": "Targets Report"})
add("data-field", sections["detail"], 8, 2, {"field": "t.goal", "text": "[goal]"})
add("static-label", sections["detail"], 220, 2, {"text": "Target Goal"})
json.dump(layout, open(os.path.join(work, "targets.layout.json"), "w"), sort_keys=True)
PY

for name in sales targets; do
	expect_exit "${name}-layout-check" 0 "${MAD}" layout check "${name}.layout.json" \
		--against "${name}.mad" --json
	expect_exit "${name}-layout-apply" 0 "${MAD}" layout apply "${name}.layout.json" \
		--against "${name}.mad" --out "${name}-layout.mad" --json
	expect_exit "${name}-layout-refresh" 0 "${MAD}" refresh "${name}-layout.mad" --json
done

expect_exit compose-init 0 "${MAD}" compose init --input sales=sales-layout.mad \
	--input targets=targets-layout.mad --out compose.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "compose.json")
d = json.load(open(p))
d["nodes"] = [{"name": "joined", "left": "sales", "right": "targets", "kind": "left",
    "on": [{"leftKey": "region", "rightKey": "region"}],
    "outputs": [
        {"input": "sales", "key": "region", "as": "region"},
        {"input": "sales", "key": "territory", "as": "territory"},
        {"input": "sales", "key": "amount", "as": "amount"},
        {"input": "targets", "key": "goal", "as": "goal"}]}]
d["root"] = "joined"
json.dump(d, open(p, "w"))
PY
expect_exit compose-check 0 "${MAD}" compose check compose.json --json
expect_exit compose-build 0 "${MAD}" compose build compose.json --out Combined.mad --json
expect_exit compose-refresh 0 "${MAD}" refresh Combined.mad --json
expect_exit compose-describe-root 0 "${MAD}" describe Combined.mad --root --json
ROOT_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["query"]["id"])' "${WORK}/compose-describe-root.out")"
SALES_ID=""
for q in 1 2 3 4 5 6 7 8 9 10; do
	"${MAD}" describe Combined.mad --query "${q}" --json >"${WORK}/desc-${q}.json" 2>/dev/null || continue
	if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d["query"]["name"]=="sales" else 1)' "${WORK}/desc-${q}.json"; then
		SALES_ID="${q}"
		break
	fi
done
if [[ -n "${SALES_ID}" ]]; then pass found-child-sales-query; else fail found-child-sales-query "sales child not found"; fi
expect_exit root-layout-init 0 "${MAD}" layout init Combined.mad --query "${ROOT_ID}" --style table \
	--out root-init.json --json
python3 -I - "${WORK}" <<'PY'
import json, os, sys
work = sys.argv[1]

def build(layout_path, out_path, prefix, captions, hidden_text):
    layout = json.load(open(layout_path))
    layout["elements"] = []
    sections = {s["type"]: s["id"] for s in layout["sections"]}
    for s in layout["sections"]:
        if s["type"] == "page-footer":
            s["visible"] = False
    h1 = max(s["id"] for s in layout["sections"]) + 1
    f1, h2, f2 = h1 + 1, h1 + 2, h1 + 3
    layout["groups"] = [
        {"index": 1, "field": "region", "sections": [h1, f1], "sort": 0, "weight": 1},
        {"index": 2, "field": "territory", "sections": [h2, f2], "sort": 0, "weight": 2}]
    layout["sections"] += [
        {"group": 1, "groupField": "region", "height": 28, "id": h1,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 1, "groupField": "region", "height": 28, "id": f1,
         "pageBreak": False, "type": "group-footer", "visible": True},
        {"group": 2, "groupField": "territory", "height": 28, "id": h2,
         "pageBreak": False, "type": "group-header", "visible": True},
        {"group": 2, "groupField": "territory", "height": 28, "id": f2,
         "pageBreak": False, "type": "group-footer", "visible": True}]
    eid = 1
    def add(kind, section, x, y, extra):
        nonlocal eid
        d = {"id": eid, "kind": kind, "section": section,
             "frame": {"x": x, "y": y, "width": 190, "height": 18},
             "style": {"size": 10}}
        d.update(extra)
        eid += 1
        layout["elements"].append(d)
    add("static-label", sections["report-header"], 8, 2,
        {"text": prefix + " Report", "style": {"bold": True, "size": 14}})
    add("group-key", h1, 8, 2,
        {"group": 1, "style": {"bold": True, "size": 12, "horizontal": 2}})
    add("static-label", h1, 220, 2, {"text": captions[0], "style": {"size": 10, "horizontal": 1}})
    add("group-key", h2, 24, 2,
        {"group": 2, "style": {"italic": True, "size": 11, "underline": True}})
    add("static-label", h2, 220, 2, {"text": captions[1]})
    add("data-field", sections["detail"], 8, 2, {"field": "region", "text": "[region]"})
    add("data-field", sections["detail"], 100, 2, {"field": "territory", "text": "[territory]"})
    add("data-field", sections["detail"], 220, 2, {"field": "amount", "text": "[amount]"})
    add("aggregate", f2, 24, 2,
        {"aggregate": {"function": "sum", "field": "amount", "scope": "group", "group": 2}})
    add("static-label", f2, 220, 2, {"text": prefix + " Territory Total"})
    add("aggregate", f1, 8, 2,
        {"aggregate": {"function": "sum", "field": "amount", "scope": "group", "group": 1}})
    add("static-label", f1, 220, 2, {"text": prefix + " Region Total"})
    add("aggregate", sections["report-footer"], 8, 2,
        {"aggregate": {"function": "sum", "field": "amount", "scope": "report"}})
    add("static-label", sections["report-footer"], 220, 2, {"text": prefix + " Total"})
    add("static-label", sections["page-footer"], 8, 2, {"text": hidden_text})
    json.dump(layout, open(out_path, "w"), sort_keys=True)

build(os.path.join(work, "root-init.json"), os.path.join(work, "root.layout.json"),
      "Root", ["Root Region", "Root Territory"], "Root Hidden Footer")
PY
expect_exit root-layout-check 0 "${MAD}" layout check root.layout.json \
	--against Combined.mad --query "${ROOT_ID}" --json
expect_exit root-layout-apply 0 "${MAD}" layout apply root.layout.json \
	--against Combined.mad --query "${ROOT_ID}" --out Composed.mad --json
expect_exit composed-refresh 0 "${MAD}" refresh Composed.mad --json
expect_exit composed-result-before 0 "${MAD}" result Composed.mad --json
GENERATION_BEFORE="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["generation"])' "${WORK}/composed-result-before.out")"
DIGEST_BEFORE="$(sha256_of "${WORK}/Composed.mad")"

for locale in de-DE fr-FR; do
	expect_exit "labels-extract-${locale}" 0 "${MAD}" labels extract Composed.mad \
		--report-locale "${locale}" --out "${locale}.json" --json
	python3 -I - "${WORK}/${locale}.json" "${locale}" <<'PY'
import json, sys
path, locale = sys.argv[1], sys.argv[2]
d = json.load(open(path))
for i, e in enumerate(d["entries"]):
    e["target"] = f"{locale}|{i}|{e['source']}"
json.dump(d, open(path, "w"))
PY
	expect_exit "labels-check-${locale}" 0 "${MAD}" labels check "${locale}.json" \
		--against Composed.mad --strict --json
	expect_exit "export-root-${locale}-json" 0 "${MAD}" export Composed.mad --cached --root \
		--format json-report --labels "${locale}.json" --report-locale "${locale}" \
		--out "root-${locale}.json" --json
	expect_exit "export-root-${locale}-html" 0 "${MAD}" export Composed.mad --cached --root \
		--format html --labels "${locale}.json" --report-locale "${locale}" \
		--out "root-${locale}.html" --json
	expect_exit "export-child-${locale}-html" 0 "${MAD}" export Composed.mad --cached \
		--query "${SALES_ID}" --format html --labels "${locale}.json" --report-locale "${locale}" \
		--out "child-${locale}.html" --json
	expect_exit "export-root-${locale}-pdf" 0 "${MAD}" export Composed.mad --cached --root \
		--format pdf --labels "${locale}.json" --report-locale "${locale}" \
		--out "root-${locale}.pdf" --json
	expect_exit "export-child-${locale}-pdf" 0 "${MAD}" export Composed.mad --cached \
		--query "${SALES_ID}" --format pdf --labels "${locale}.json" --report-locale "${locale}" \
		--out "child-${locale}.pdf" --json
done
expect_exit composed-result-after 0 "${MAD}" result Composed.mad --json
GENERATION_AFTER="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["generation"])' "${WORK}/composed-result-after.out")"
DIGEST_AFTER="$(sha256_of "${WORK}/Composed.mad")"

python3 -I - "${WORK}" "${GENERATION_BEFORE}" "${GENERATION_AFTER}" \
	"${DIGEST_BEFORE}" "${DIGEST_AFTER}" <<'PY'
import json, os, re, sys
work = sys.argv[1]
generation_before, generation_after = sys.argv[2], sys.argv[3]
digest_before, digest_after = sys.argv[4], sys.argv[5]
assert generation_before == generation_after
assert digest_before == digest_after

def lines_from_json(path):
    d = json.load(open(path))
    result = []
    for page in d["report"]["pages"]:
        for section in page["sections"]:
            entries = []
            for row in section["rows"]:
                for line in row["lines"]:
                    entries.append((line["kind"], line.get("text")))
            result.append((section["type"], section["groupLevel"],
                           section["visible"], entries))
    return result

def lines_from_html(path):
    html = open(path, encoding="utf-8").read()
    return re.findall(r'<div class="line" data-kind="([^"]*)"[^>]*>([^<]*)</div>', html)

# The catalogs include group captions from the composed root and the imported child.
de = json.load(open(os.path.join(work, "de-DE.json")))
sources = {e["source"] for e in de["entries"]}
for required in ("Root Region", "Root Territory", "Root Report", "Root Total",
                 "Sales Region", "Sales Territory", "Sales Report", "Sales Total",
                 "Target Goal"):
    assert required in sources, (required, sources)
assert len(de["entries"]) >= 14, len(de["entries"])

root_de = lines_from_json(os.path.join(work, "root-de-DE.json"))
root_fr = lines_from_json(os.path.join(work, "root-fr-FR.json"))
for label, root in (("de-DE", root_de), ("fr-FR", root_fr)):
    texts = [text for _, _, _, entries in root for _, text in entries]
    kinds = [kind for _, _, _, entries in root for kind, _ in entries]
    keys = [text for kind, text in [(k, t) for _, _, _, es in root for k, t in es] if kind == "GroupKey"]
    aggs = [text for kind, text in [(k, t) for _, _, _, es in root for k, t in es] if kind == "Aggregate"]
    assert keys == ["North", "East", "West", "South", "West"], (label, keys)
    assert aggs == ["40.00", "2.50", "42.50", "1234.50", "1234.50", "1277.00"], (label, aggs)
    # The hidden footer section is present in the report but contributes no lines.
    hidden = [(t, lvl, vis, es) for t, lvl, vis, es in root if t == "PageFooter"]
    assert len(hidden) == 1 and hidden[0][2] is False and hidden[0][3] == [], hidden
    # Captions from the catalog are rendered; the hidden label is not.
    catalog = json.load(open(os.path.join(work, label + ".json")))
    targets = {e["source"]: e["target"] for e in catalog["entries"]}
    static = [t for k, t in [(k, t) for _, _, _, es in root for k, t in es] if k == "LabelStatic"]
    for source in ("Root Report", "Root Region", "Root Territory",
                   "Root Region Total", "Root Territory Total", "Root Total"):
        assert targets[source] in static, (label, source, targets[source], static)
    assert targets["Root Hidden Footer"] not in texts
    html = open(os.path.join(work, "root-" + label + ".html"), encoding="utf-8").read()
    assert targets["Root Hidden Footer"] not in html
    assert "Courier New" not in html
    assert "font-weight:bold" in html and "text-decoration:underline" in html
    assert "text-align:right" in html and "text-align:center" in html

# Data values, group keys and aggregate totals are identical in the two locales.
def non_static(json_path):
    result = []
    for _, _, _, entries in lines_from_json(json_path):
        result.extend((k, t) for k, t in entries if k != "LabelStatic")
    return result
assert non_static(os.path.join(work, "root-de-DE.json")) == \
       non_static(os.path.join(work, "root-fr-FR.json"))

# Child report: same reviewed result, translated captions, same data.
child_de = lines_from_html(os.path.join(work, "child-de-DE.html"))
child_fr = lines_from_html(os.path.join(work, "child-fr-FR.html"))
for label, lines in (("de-DE", child_de), ("fr-FR", child_fr)):
    keys = [t for k, t in lines if k == "GroupKey"]
    aggs = [t for k, t in lines if k == "Aggregate"]
    details = [t for k, t in lines if k == "LabelDynamic"]
    assert keys == ["North", "East", "West", "South", "West"], (label, keys)
    assert details == ["North", "East", "40.00", "North", "West", "2.50",
                       "South", "West", "1234.50", "South", "West", "0.00"], (label, details)
    assert aggs == ["40.00", "2.50", "42.50", "1234.50", "1234.50", "1277.00"], (label, aggs)
    catalog = json.load(open(os.path.join(work, label + ".json")))
    targets = {e["source"]: e["target"] for e in catalog["entries"]}
    static = [t for k, t in lines if k == "LabelStatic"]
    for source in ("Sales Report", "Sales Region", "Sales Territory",
                   "Sales Group 1 Total", "Sales Group 2 Total", "Sales Total"):
        assert targets[source] in static, (label, source, targets[source], static)
assert [(k, t) for k, t in child_de if k != "LabelStatic"] == \
       [(k, t) for k, t in child_fr if k != "LabelStatic"]
PY
if [[ $? -eq 0 ]]; then pass composed-root-child-two-locales-same-result; else
	fail composed-root-child-two-locales-same-result "composed locale rendering mismatch"
fi

if command -v pdftotext >/dev/null 2>&1; then
	for locale in de-DE fr-FR; do
		pdftotext -layout "${WORK}/root-${locale}.pdf" "${WORK}/root-${locale}.pdf.txt"
		pdftotext -layout "${WORK}/child-${locale}.pdf" "${WORK}/child-${locale}.pdf.txt"
	done
	python3 -I - "${WORK}" <<'PY'
import json, os, re, sys
work = sys.argv[1]

def pdf_text(name):
    return re.sub(r"\s+", " ", open(os.path.join(work, name), encoding="utf-8").read())

for locale in ("de-DE", "fr-FR"):
    root_pdf = pdf_text(f"root-{locale}.pdf.txt")
    child_pdf = pdf_text(f"child-{locale}.pdf.txt")
    root = json.load(open(os.path.join(work, f"root-{locale}.json")))
    catalog = json.load(open(os.path.join(work, f"{locale}.json")))
    targets = {e["source"]: e["target"] for e in catalog["entries"]}
    # Every walked root line is on the Apple/Cairo page.
    for page in root["report"]["pages"]:
        for section in page["sections"]:
            for row in section["rows"]:
                for line in row["lines"]:
                    text = (line.get("text") or "").strip()
                    if text:
                        assert text in root_pdf, (locale, text, root_pdf)
    # The child PDF has the same keys, totals and translated caption lines.
    for expected in ("North", "East", "West", "South", "40.00", "2.50", "42.50",
                     "1234.50", "0.00", "1277.00"):
        assert expected in child_pdf, (locale, expected, child_pdf)
    for source in ("Sales Report", "Sales Region", "Sales Territory",
                   "Sales Group 1 Total", "Sales Group 2 Total", "Sales Total"):
        assert targets[source] in child_pdf, (locale, source, targets[source], child_pdf)
    for source in ("Root Report", "Root Region", "Root Territory",
                   "Root Region Total", "Root Territory Total", "Root Total"):
        assert targets[source] in root_pdf, (locale, source, targets[source], root_pdf)
    assert targets["Root Hidden Footer"] not in root_pdf
    assert targets["Sales Hidden Footer"] not in child_pdf
PY
	if [[ $? -eq 0 ]]; then pass composed-root-child-pdf-two-locales; else
		fail composed-root-child-pdf-two-locales "composed PDF text mismatch"
	fi
fi

echo
echo "MADGROUPED ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
