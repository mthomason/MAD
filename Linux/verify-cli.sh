#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  verify-cli.sh -- the `mad` runtime image's end-to-end check.
#
#  Runs INSIDE the runtime image, with the repository mounted read-only at
#  /repo (Linux/build.sh --verify does that).  It exercises the verbs the way a
#  caller does -- inspect, schema, query, refresh, export in every format this
#  build offers, and write -- and asserts the pinned digests (docs/developers/cli.md §3,
#  Linux/README.md).  It also checks that the image really is the runtime layer:
#  no compiler, no build tree, and the sample database in place.
#
#  --live additionally refreshes the MySQL, TDS and PostgreSQL fixtures, which
#  needs the three containers documented in CLI/Fixtures/README.md and
#  docs/project/build/DEVELOPER.md.
#
#  Exit code: 0 when every check passes, 1 otherwise.
#

set -u

FIXTURES=/repo/CLI/Fixtures
LONDON="${FIXTURES}/London.portable.mad"
MYSQL_DOC="${FIXTURES}/MySQL.employees.mad"
TDS_DOC="${FIXTURES}/TDS.AdventureWorksLT2022.mad"
POSTGRES_DOC="${FIXTURES}/Postgres.chinook.mad"
SAMPLE_DB="${HOME}/GNUstep/Library/ApplicationSupport/chinook.sqlite3"
WORK="$(mktemp -d)"

PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf 'FAIL %s\n' "$1"; }

check() { # <description> <command...>
	local description="$1"
	shift
	if "$@"; then pass "${description}"; else fail "${description}"; fi
}

check_present() { # <description> <program>
	if command -v "$2" >/dev/null 2>&1; then pass "$1"; else fail "$1"; fi
}

check_absent() { # <description> <program>
	if command -v "$2" >/dev/null 2>&1; then fail "$1"; else pass "$1"; fi
}

digest() { # <file> -> sha256
	sha256sum "$1" | cut -d' ' -f1
}

size() { # <file> -> bytes
	stat -c %s "$1"
}

check_file() { # <name> <path> <bytes> <sha256>
	local name="$1" path="$2" bytes="$3" sha="$4"
	if [[ ! -f "${path}" ]]; then fail "${name} (not written)"; return; fi
	if [[ "$(size "${path}")" != "${bytes}" ]]; then
		fail "${name} (size $(size "${path}"), expected ${bytes})"; return
	fi
	if [[ "$(digest "${path}")" != "${sha}" ]]; then
		fail "${name} (sha256 $(digest "${path}"), expected ${sha})"; return
	fi
	pass "${name} (${bytes} bytes, ${sha:0:8}...)"
}

output() { # <command...> -> stdout+stderr
	"$@" 2>&1
}

export_format() { # <format> <file>
	local status
	mad export "${LONDON}" --format "$1" --out "$2" --deterministic --quiet >/dev/null 2>&1
	status=$?
	if [[ "${status}" -ne 0 ]]; then fail "export $1 (exit ${status})"; return 1; fi
	return 0
}

[[ -f "${LONDON}" ]] || { echo "FAIL fixture missing: ${LONDON}" >&2; exit 1; }

# --- The image's own shape -------------------------------------------------

check_present "mad is on PATH"	mad
check_absent  "no clang in the image"	clang
check_absent  "no cmake in the image"	cmake
check_absent  "no git in the image"	git
check "no build tree in the image"	[ ! -d /src ]
check "sample database installed"	[ -f "${SAMPLE_DB}" ]

# --- the build identity ----------------------------------------------------
# MADBuildInfo.plist must ride beside mad: without it `mad version` answers null
# for the engine version, revision, and source commit, which is a broken release
# artifact even though every other verb still works.
expected_engine="$(awk -F': *' '$1 == "engine_version" { gsub(/"/, "", $2); print $2; exit }' /repo/Versions.yml)"
expected_revision="${MAD_EXPECTED_REVISION:-}"
version_json="$(mad version --json 2>/dev/null)"
if [[ -n "${expected_engine}" ]] && printf '%s' "${version_json}" | python3 -c '
import json, re, sys
info = json.load(sys.stdin)
commit = info.get("sourceCommit") or ""
revision = info.get("engineRevision") or ""
expected_revision = sys.argv[2]
ok = (info.get("engineVersion") == sys.argv[1]
      and re.match(r"^r[0-9]+$", revision)
      and re.match(r"^[0-9a-f]{40}$", commit)
      and (not expected_revision or revision == expected_revision))
sys.exit(0 if ok else 1)
' "${expected_engine}" "${expected_revision}"; then
	pass "version identity (${expected_engine}, ${expected_revision:-any revision})"
else
	fail "version identity (${version_json}; expected ${expected_engine} ${expected_revision:-any revision})"
fi

# --- help, inspect, schema, query -----------------------------------------

output mad help > "${WORK}/help.txt"
check "mad help"		grep -q 'Query databases and build portable reports' "${WORK}/help.txt"
check "help names run"	grep -q 'mad run' "${WORK}/help.txt"
mad formats list > "${WORK}/formats.txt" 2>&1
check "formats names csv"	grep -q 'csv' "${WORK}/formats.txt"
check "formats names pdf"	grep -q 'pdf' "${WORK}/formats.txt"

# --- the source-database overrides -----------------------------------------
# The document stores the connection (host, port, database name); the flags
# override it for a run, which is what lets one checked-in document run against
# a CI service container.  A Sqlite3 document has no server connection, so it
# refuses them rather than silently ignoring the request.

mad help run > "${WORK}/help-run.txt" 2>&1
check "help names --bindings"	grep -q -- '--bindings' "${WORK}/help-run.txt"
check "help names --credential-map"	grep -q -- '--credential-map' "${WORK}/help-run.txt"
check "help names --out"	grep -q -- '--out' "${WORK}/help-run.txt"

output mad refresh "${LONDON}" --port nope > "${WORK}/port-nope.txt"
check "--port rejects a non-number"		[ "$?" -eq 1 ]
check "--port says what it wants"		grep -q 'number from 1 to 65535' "${WORK}/port-nope.txt"

output mad refresh "${LONDON}" --port 70000 > "${WORK}/port-range.txt"
check "--port rejects an out-of-range number"	[ "$?" -eq 1 ]
check "--port range says what it wants"		grep -q 'number from 1 to 65535' "${WORK}/port-range.txt"

output mad refresh "${LONDON}" --host db.example > "${WORK}/host-sqlite.txt"
check "a Sqlite3 document refuses --host"		[ "$?" -eq 1 ]
check "the --host refusal says why"			grep -q 'apply to server sources, not SQLite' "${WORK}/host-sqlite.txt"

output mad refresh "${LONDON}" --database other > "${WORK}/database-sqlite.txt"
check "a Sqlite3 document refuses --database"	[ "$?" -eq 1 ]
check "the --database refusal says why"		grep -q 'apply to server sources, not SQLite' "${WORK}/database-sqlite.txt"

output mad inspect "${LONDON}" > "${WORK}/inspect.txt"
check "inspect: v1 container"		grep -q 'format      v1' "${WORK}/inspect.txt"
check "inspect: four members"		grep -q 'members     4' "${WORK}/inspect.txt"
check "inspect: portable store"		grep -q 'StoreContent/store.sqlite (SQLite' "${WORK}/inspect.txt"
check "inspect: 15 sections, 18 elements" grep -q '15 sections, 18 elements' "${WORK}/inspect.txt"

output mad schema "${LONDON}" > "${WORK}/schema.txt"
check "schema: sqlite3 driver"	grep -q 'schema 1   sqlite3' "${WORK}/schema.txt"
check "schema: eleven tables"	grep -q 'tables     11' "${WORK}/schema.txt"

output mad query "${LONDON}" > "${WORK}/query.txt"
check "query: SELECT"		grep -q '^SELECT' "${WORK}/query.txt"
check "query: FROM"		grep -q 'FROM' "${WORK}/query.txt"

output mad refresh "${LONDON}" > "${WORK}/refresh.txt"
check "refresh: 76 rows"	grep -q 'refreshed 76 rows' "${WORK}/refresh.txt"

# --- export: every format this build offers -------------------------------

export_format text		"${WORK}/out.text"
export_format csv		"${WORK}/out.csv"
export_format json		"${WORK}/out.json"
export_format html		"${WORK}/out.html"
export_format html-flow		"${WORK}/out.flow.html"
export_format json-report	"${WORK}/out.report.json"

check_file "export text"	"${WORK}/out.text"		40441	7dcee96c45951fac0e0057094a6a142c90a88d6d88a1c03278b273f5140c6e49
check_file "export csv"		"${WORK}/out.csv"		12538	773f6215a5447f72d499282d337a5916b11f0f3b06cb4c5aec134db6f493cb21
check_file "export json"	"${WORK}/out.json"		64595	569c6ee25223c51ecffd15923dd897e75c8362d72f4ece72f8dbeee3e9c8cdbc
check_file "export html"	"${WORK}/out.html"		73544	02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03
check_file "export html-flow"	"${WORK}/out.flow.html"		67983	6fb696dc77d8f78b9d5d1fb326ba58c213ea9e8f3d8a55698b6d9beffe6db6ae
check_file "export json-report"	"${WORK}/out.report.json"	130026	7f00e0f20a93ead57cc3440c855202dee2370d28e9eedf39e971a4cf1b2422c6

# The PDF is structurally compared, not byte-pinned: Core Graphics cannot be
# reproduced, so the target is the walk's pages (docs/developers/build/pdf.md).
export_format pdf		"${WORK}/out.pdf"
check "export pdf: a PDF 1.4"		[ "$(head -c 8 "${WORK}/out.pdf")" = "%PDF-1.4" ]
check "export pdf: five pages"		[ "$(grep -a -c '/Type /Page ' "${WORK}/out.pdf")" -eq 5 ]
check "export pdf: US Letter"		grep -a -q '/MediaBox \[ 0 0 612 792 \]' "${WORK}/out.pdf"

# --- write ----------------------------------------------------------------

output mad write "${LONDON}" --out "${WORK}/copy.mad" --reproducible --quiet >/dev/null
check_file "write --reproducible" "${WORK}/copy.mad" 16261	09815b24e91e03b6e526008f7c2700074fed10679771b9e1ee4609e54a1192f5

# --- exit codes (docs/developers/cli.md §3) -------------------------------------------

mad inspect /nonexistent.mad >/dev/null 2>&1
check "bad document exits 2"		[ "$?" -eq 2 ]
mad > "${WORK}/no-command.txt" 2>&1
check "no command shows help"		grep -q 'Query databases and build portable reports' "${WORK}/no-command.txt"
mad export "${LONDON}" --format nope >/dev/null 2>&1
check "unknown format exits 6"		[ "$?" -eq 6 ]
mad write "${LONDON}" >/dev/null 2>&1
check "write without --out exits 1"	[ "$?" -eq 1 ]

# --- the serve protocol (query-scoped per-node report) ----------------------
# CLI/serve-protocol.py spawns `mad serve` and drives the newline-delimited JSON
# protocol: the scoped describe/layout-model/query-model/node-result/export, a
# scoped mutation, and the error answers (unknown query, SQL editing on a composed
# node, a non-root json-report).  It runs here, inside the runtime image, so it is
# the same process shape the Windows client drives.
check "serve protocol"	python3 /repo/CLI/serve-protocol.py

# --- optionally, the live databases ---------------------------------------

if [[ "${1:-}" == "--live" ]]; then
	# The three refresh checks require the test database containers; when this
	# script runs inside the runtime image, `Linux/build.sh --live` attaches it
	# to a user-defined network where the containers answer by name.  Every
	# check overrides the document's stored endpoint and pins the credential to
	# the overridden endpoint's digest, so the fixture's original hostname does
	# not matter and no saved definition is touched.
	LIVE_MYSQL_HOST="${MAD_MYSQL_TEST_HOST:-mad-mysql}"
	LIVE_MYSQL_PORT="${MAD_MYSQL_TEST_PORT:-3306}"
	LIVE_MYSQL_DATABASE="${MAD_MYSQL_TEST_DATABASE:-employees}"
	LIVE_MYSQL_USER="${MAD_MYSQL_TEST_USER:-root}"
	LIVE_MYSQL_PASSWORD="${MAD_MYSQL_TEST_PASSWORD:-root}"
	LIVE_PG_HOST="${MAD_PG_TEST_HOST:-mad-postgres}"
	LIVE_PG_PORT="${MAD_PG_TEST_PORT:-5432}"
	LIVE_PG_DATABASE="${MAD_PG_TEST_DATABASE:-chinook}"
	LIVE_PG_USER="${MAD_PG_TEST_USER:-mad}"
	LIVE_PG_PASSWORD="${MAD_PG_TEST_PASSWORD:-mad_test_pw}"
	LIVE_TDS_HOST="${MAD_TDS_TEST_HOST:-mad-mssql}"
	LIVE_TDS_PORT="${MAD_TDS_TEST_PORT:-1433}"
	LIVE_TDS_DATABASE="${MAD_TDS_TEST_DATABASE:-AdventureWorksLT2022}"
	LIVE_TDS_USER="${MAD_TDS_TEST_USER:-sa}"
	LIVE_TDS_PASSWORD="${MAD_TDS_TEST_PASSWORD:-Root1@Root2}"

	# One-use input is pinned to the exact endpoint the override will use.  The
	# bindings file exists only to print the digest; the document supplies the
	# definition and the overrides.
	fingerprint_for() { # name driver host port database transport
		local name="$1" driver="$2" host="$3" port="$4" database="$5" transport="$6"
		local bindings="${WORK}/bindings-${name}.json"
		printf '{"%s":{"driver":"%s","host":"%s","port":%s,"database":"%s","transport":"%s"}}\n' \
			"${name}" "${driver}" "${host}" "${port}" "${database}" "${transport}" > "${bindings}"
		mad sources show "${name}" --bindings "${bindings}" --json 2>/dev/null \
			| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])'
	}
	refresh_live() { # doc driver host port database transport user password rows file
		local doc="$1" driver="$2" host="$3" port="$4" database="$5" transport="$6"
		local user="$7" password="$8" rows="$9" file="${10}"
		local fpr
		fpr="$(fingerprint_for "live-${driver}" "${driver}" "${host}" "${port}" "${database}" "${transport}")"
		if [[ -z "${fpr}" ]]; then
			: > "${file}"
			printf 'the endpoint fingerprint could not be computed\n' > "${file}"
			return 1
		fi
		printf '{"user":"%s","password":"%s"}\n' "${user}" "${password}" \
			| mad refresh "${doc}" --host "${host}" --port "${port}" --database "${database}" \
				--credentials-stdin --expect-endpoint "${fpr}" --rows "${rows}" \
				--transport "${transport}" > "${file}" 2>&1
	}
	check_live() { # description file pattern
		if grep -q "$3" "$2" 2>/dev/null; then
			pass "$1"
		else
			fail "$1"
			sed 's/^/  /' "$2" 2>/dev/null | head -8
		fi
	}

	refresh_live "${MYSQL_DOC}" mysql "${LIVE_MYSQL_HOST}" "${LIVE_MYSQL_PORT}" \
		"${LIVE_MYSQL_DATABASE}" prefer "${LIVE_MYSQL_USER}" "${LIVE_MYSQL_PASSWORD}" \
		50 "${WORK}/mysql.txt"
	check_live "refresh MySQL: 50 rows" "${WORK}/mysql.txt" 'refreshed 50 rows'
	refresh_live "${TDS_DOC}" sqlserver "${LIVE_TDS_HOST}" "${LIVE_TDS_PORT}" \
		"${LIVE_TDS_DATABASE}" prefer "${LIVE_TDS_USER}" "${LIVE_TDS_PASSWORD}" \
		20 "${WORK}/tds.txt"
	check_live "refresh TDS: 20 rows" "${WORK}/tds.txt" 'refreshed 20 rows'
	refresh_live "${POSTGRES_DOC}" postgres "${LIVE_PG_HOST}" "${LIVE_PG_PORT}" \
		"${LIVE_PG_DATABASE}" prefer "${LIVE_PG_USER}" "${LIVE_PG_PASSWORD}" \
		25 "${WORK}/postgres.txt"
	check_live "refresh Postgres: 25 rows" "${WORK}/postgres.txt" 'refreshed 25 rows'

	# A wrong database and an unreachable host must fail in the connection, not
	# in the parser: the override reached the driver and the endpoint pin held.
	BAD_DB_FPR="$(fingerprint_for mysql-db mysql "${LIVE_MYSQL_HOST}" "${LIVE_MYSQL_PORT}" definitely_not_a_database prefer)"
	printf '{"user":"%s","password":"%s"}\n' "${LIVE_MYSQL_USER}" "${LIVE_MYSQL_PASSWORD}" \
		| mad refresh "${MYSQL_DOC}" --host "${LIVE_MYSQL_HOST}" --port "${LIVE_MYSQL_PORT}" \
			--database definitely_not_a_database \
			--credentials-stdin --expect-endpoint "${BAD_DB_FPR}" --rows 5 \
			--transport prefer > "${WORK}/mysql-database.txt" 2>&1
	check_live "MySQL --database override reaches the connection" \
		"${WORK}/mysql-database.txt" 'E_SOURCE'
	BAD_HOST_FPR="$(fingerprint_for mysql-host mysql 192.0.2.1 "${LIVE_MYSQL_PORT}" "${LIVE_MYSQL_DATABASE}" prefer)"
	printf '{"user":"%s","password":"%s"}\n' "${LIVE_MYSQL_USER}" "${LIVE_MYSQL_PASSWORD}" \
		| mad refresh "${MYSQL_DOC}" --host 192.0.2.1 --port "${LIVE_MYSQL_PORT}" \
			--database "${LIVE_MYSQL_DATABASE}" --credentials-stdin \
			--expect-endpoint "${BAD_HOST_FPR}" --rows 5 --transport prefer \
			> "${WORK}/mysql-host.txt" 2>&1
	check_live "MySQL --host override reaches the connection"	"${WORK}/mysql-host.txt" 'E_SOURCE'

	# The cross-database composition: one `sourceCredentials` entry per source query.
	# It needs the three containers reachable at the sample's 127.0.0.1 and the
	# `composition_demo` tables (Samples/README.md); otherwise it prints SKIP rather
	# than failing the live run.
	COMPOSITION_DOC=/repo/Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad
	if [[ ! -f "${COMPOSITION_DOC}" ]]; then
		echo "SKIP live composition: ${COMPOSITION_DOC} is not in the image"
	elif [[ -z "${MAD_MYSQL_SAMPLE_PASSWORD:-}" || -z "${MAD_PG_SAMPLE_PASSWORD:-}" || -z "${MAD_TDS_SAMPLE_PASSWORD:-}" ]]; then
		echo "SKIP live composition: set MAD_MYSQL_SAMPLE_PASSWORD, MAD_PG_SAMPLE_PASSWORD and MAD_TDS_SAMPLE_PASSWORD"
	else
		if python3 - "${COMPOSITION_DOC}" > "${WORK}/composition.txt" 2>&1 <<'PYEOF'
import json, os, subprocess, sys

document = sys.argv[1]
proc = subprocess.Popen(["mad", "serve"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                        text=True, bufsize=1)
next_id = 0

def call(method, params=None):
    global next_id
    next_id += 1
    proc.stdin.write(json.dumps({"id": next_id, "method": method,
                                 "params": params or {}}) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    if not line:
        raise RuntimeError("mad serve exited early")
    return json.loads(line)

def finish(code):
    try:
        call("shutdown")
    except Exception:
        pass
    try:
        proc.stdin.close()
        proc.wait(timeout=30)
    except Exception:
        pass
    sys.exit(code)

opened = call("open", {"path": document})
if not opened.get("ok"):
    print("MADLIVE SKIP composition: open failed: %s" %
          opened.get("error", {}).get("message", ""))
    finish(0)

handle = opened["result"]["handle"]
info = call("document-info", {"handle": handle})
sources = {}
usernames = {}
for query in info.get("result", {}).get("queries", []):
    if not query.get("isRoot") and not query.get("isComposing"):
        sources[query.get("name")] = query.get("id")
        usernames[query.get("name")] = (query.get("connection") or {}).get("usernameHint", "")
needed = ["MySQL", "PostgreSQL", "SQL Server"]
if any(not sources.get(name) for name in needed):
    print("MADLIVE SKIP composition: the document does not name all three sources")
    finish(0)

passwords = {
    "MySQL": os.environ.get("MAD_MYSQL_SAMPLE_PASSWORD", ""),
    "PostgreSQL": os.environ.get("MAD_PG_SAMPLE_PASSWORD", ""),
    "SQL Server": os.environ.get("MAD_TDS_SAMPLE_PASSWORD", ""),
}
if any(not passwords[name] for name in needed):
    print("MADLIVE SKIP composition: the sample passwords are not set")
    finish(0)

credentials = {
    str(sources[name]): "%s:%s" % (usernames.get(name) or "user", passwords[name])
    for name in needed
}
refreshed = call("refresh", {"handle": handle, "sourceCredentials": credentials})
if not refreshed.get("ok"):
    message = refreshed.get("error", {}).get("message", "")
    skip_words = ("connect", "refused", "reachable", "no such table", "does not exist",
                  "requires credentials", "timeout")
    if any(word.lower() in message.lower() for word in skip_words):
        print("MADLIVE SKIP composition: %s" % message)
        finish(0)
    print("MADLIVE FAIL composition refresh: %s" % message)
    finish(1)

rows = refreshed.get("result", {}).get("rowCount", 0)
if rows != 5:
    print("MADLIVE FAIL composition refresh: %d rows, expected 5" % rows)
    finish(1)

exported = call("export", {"handle": handle, "format": "json"})
if not exported.get("ok"):
    print("MADLIVE FAIL composition export: %s" %
          exported.get("error", {}).get("message", ""))
    finish(1)
payload = json.loads(exported.get("result", {}).get("data", "{}"))
if len(payload.get("rows", [])) != 5:
    print("MADLIVE FAIL composition export: %d rows, expected 5" %
          len(payload.get("rows", [])))
    finish(1)

print("MADLIVE PASS composition refresh and export: 5 joined rows")
finish(0)
PYEOF
		then
			cat "${WORK}/composition.txt"
			pass "live composition refresh (cross-database sample)"
		else
			cat "${WORK}/composition.txt"
			fail "live composition refresh (cross-database sample)"
		fi
	fi
fi

# --- Stage 1 command surface ------------------------------------------------

# The process-level checks live beside the CLI: discovery, the offline demo,
# run/check/plan, sources, row formats, report inspection and cached reads.
# This runs in the installed runtime image with no database server and no
# personal credential store.  London is the portable document because its
# Sqlite3 source resolves from Application Support.
if [[ -f /repo/CLI/Tests/run-cli-tests.sh ]]; then
	if MAD_TEST_DOC="${LONDON}" MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-cli-tests.sh /usr/local/bin/mad > "${WORK}/stage1.txt" 2>&1; then
		pass "Stage 1 command surface"
	else
		cat "${WORK}/stage1.txt"
		fail "Stage 1 command surface"
	fi
else
	fail "Stage 1 command surface (test script missing)"
fi

# --- Stage 3A MADQL candidate-2 select path --------------------------------

if [[ -f /repo/CLI/Tests/run-madql-select-tests.sh ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-madql-select-tests.sh /usr/local/bin/mad > "${WORK}/madql-select.txt" 2>&1; then
		pass "MADQL select path"
	else
		cat "${WORK}/madql-select.txt"
		fail "MADQL select path"
	fi
else
	fail "MADQL select path (test script missing)"
fi

# --- Stage 3C MADQL document lifecycle -------------------------------------

if [[ -f /repo/CLI/Tests/run-madql-document-tests.sh ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-madql-document-tests.sh /usr/local/bin/mad > "${WORK}/madql-document.txt" 2>&1; then
		pass "MADQL document lifecycle"
	else
		cat "${WORK}/madql-document.txt"
		fail "MADQL document lifecycle"
	fi
else
	fail "MADQL document lifecycle (test script missing)"
fi

# --- Stage 3C modern payroll families --------------------------------------

if [[ -f /repo/CLI/Tests/run-modern-payroll-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-modern-payroll-tests.py --mad /usr/local/bin/mad > "${WORK}/modern-payroll.txt" 2>&1; then
		pass "Modern payroll families"
	else
		cat "${WORK}/modern-payroll.txt"
		fail "Modern payroll families"
	fi
else
	fail "Modern payroll families (test script missing)"
fi

# --- Stage 2 authoring surface ---------------------------------------------

# create, MADQL save/emit/apply, layout, labels, sources migration, compose and
# diff, all offline against a generated SQLite fixture.  It needs only python3
# and its own temporary directory, like the Stage 1 suite.
if [[ -f /repo/CLI/Tests/run-authoring-tests.sh ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-authoring-tests.sh /usr/local/bin/mad > "${WORK}/stage2.txt" 2>&1; then
		pass "Stage 2 authoring surface"
	else
		cat "${WORK}/stage2.txt"
		fail "Stage 2 authoring surface"
	fi
else
	fail "Stage 2 authoring surface (test script missing)"
fi

# --- Stage 2 grouped rendering --------------------------------------------

# A real group-key element, nested groups and NULL boundaries, page breaks,
# automatic pagination, styles and two locales on one reviewed composed
# result.  Only python3 is required; PDF text checks skip where pdftotext is
# absent.
if [[ -f /repo/CLI/Tests/run-grouped-rendering-tests.sh ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-grouped-rendering-tests.sh /usr/local/bin/mad > "${WORK}/grouped.txt" 2>&1; then
		pass "Stage 2 grouped rendering"
	else
		cat "${WORK}/grouped.txt"
		fail "Stage 2 grouped rendering"
	fi
else
	fail "Stage 2 grouped rendering (test script missing)"
fi

# --- Stage 2 first editable report ----------------------------------------

# Capture a deterministic SQLite catalog, disconnect, and check/save/inspect/
# validate/edit/preview Sales.mad with a zero source-open and secret-acquisition
# trace.  The same script emits the Windows handoff fixture.
if [[ -f /repo/CLI/Tests/run-sales-first-report-tests.sh ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		bash /repo/CLI/Tests/run-sales-first-report-tests.sh /usr/local/bin/mad > "${WORK}/sales.txt" 2>&1; then
		pass "Stage 2 first editable report"
	else
		cat "${WORK}/sales.txt"
		fail "Stage 2 first editable report"
	fi
else
	fail "Stage 2 first editable report (test script missing)"
fi

# --- Stage 3E.2B element, cancellation and concurrency ---------------------

if [[ -f /repo/CLI/Tests/run-elements-3e2b-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-elements-3e2b-tests.py --mad /usr/local/bin/mad > "${WORK}/elements-3e2b.txt" 2>&1; then
		pass "Stage 3E.2B elements"
	else
		cat "${WORK}/elements-3e2b.txt"
		fail "Stage 3E.2B elements"
	fi
else
	fail "Stage 3E.2B elements (test script missing)"
fi

if [[ -f /repo/CLI/Tests/run-export-interrupt-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-export-interrupt-tests.py --mad /usr/local/bin/mad > "${WORK}/export-interrupt.txt" 2>&1; then
		pass "Stage 3E.2B export cancellation"
	else
		cat "${WORK}/export-interrupt.txt"
		fail "Stage 3E.2B export cancellation"
	fi
else
	fail "Stage 3E.2B export cancellation (test script missing)"
fi

if [[ -f /repo/CLI/Tests/run-concurrent-export-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-concurrent-export-tests.py --mad /usr/local/bin/mad > "${WORK}/concurrent-export.txt" 2>&1; then
		pass "Stage 3E.2B concurrent export"
	else
		cat "${WORK}/concurrent-export.txt"
		fail "Stage 3E.2B concurrent export"
	fi
else
	fail "Stage 3E.2B concurrent export (test script missing)"
fi

if [[ -f /repo/CLI/Tests/run-signal-production-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-signal-production-tests.py --mad /usr/local/bin/mad > "${WORK}/signal-production.txt" 2>&1; then
		pass "Stage 3E.2B signal production"
	else
		cat "${WORK}/signal-production.txt"
		fail "Stage 3E.2B signal production"
	fi
else
	fail "Stage 3E.2B signal production (test script missing)"
fi

if [[ -f /repo/CLI/Tests/run-scratch-failure-tests.py ]]; then
	if MAD_CLI_MESSAGES=/usr/local/share/mad/messages/Messages.json \
		python3 -I /repo/CLI/Tests/run-scratch-failure-tests.py --mad /usr/local/bin/mad > "${WORK}/scratch-failure.txt" 2>&1; then
		pass "Stage 3E.2B scratch failure"
	else
		cat "${WORK}/scratch-failure.txt"
		fail "Stage 3E.2B scratch failure"
	fi
else
	fail "Stage 3E.2B scratch failure (test script missing)"
fi

# --- summary --------------------------------------------------------------

rm -rf "${WORK}"
printf '\nMADVERIFY %d passed, %d failed\n' "${PASSED}" "${FAILED}"
[[ "${FAILED}" -eq 0 ]]
