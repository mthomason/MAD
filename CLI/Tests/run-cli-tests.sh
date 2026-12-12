#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-cli-tests.sh -- the Stage 1 command-surface checks.
#
#  Runs the installed/built `mad` as a process: discovery, the offline demo,
#  run/check/plan, source discovery, the row formats, report inspection and the
#  cached-result path.  It never needs a database server and never reads a
#  personal credential.
#
#  Usage:
#    CLI/Tests/run-cli-tests.sh [path-to-mad]
#    MAD_BIN=/path/to/mad CLI/Tests/run-cli-tests.sh

set -u

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly MAD="${1:-${MAD_BIN:-${REPO_ROOT}/Mac/build/mad-cli/mad}}"
export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"
# The checked-in standard sample stores an absolute host path for its SQLite
# source.  A portable runtime image instead sets MAD_TEST_DOC to the London
# fixture, whose source resolves from Application Support.
readonly TEST_DOC="${MAD_TEST_DOC:-${REPO_ROOT}/Samples/Reports/Chinook-Standard.mad}"

if [[ ! -x "${MAD}" ]]; then
	echo "ERROR: ${MAD} is not executable. Build it with ./Mac/build.sh --cli." >&2
	exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-cli-tests.XXXXXX")"
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; shift; for line in "$@"; do printf '     %s\n' "$line"; done; }

# run NAME EXPECTED_STATUS ARGS...
run() {
	local name="$1" expected="$2"
	shift 2
	local out="${WORK}/${name}.out" err="${WORK}/${name}.err"
	"${MAD}" "$@" >"${out}" 2>"${err}"
	local status=$?
	if [[ "${status}" -eq "${expected}" ]]; then
		pass "${name}"
		cp "${out}" "${WORK}/last.out"
		cp "${err}" "${WORK}/last.err"
		return 0
	fi
	fail "${name}" "exit ${status}, expected ${expected}" "$(head -5 "${out}")" "$(head -5 "${err}")"
	return 1
}

contains() {
	local name="$1" file="$2" needle="$3"
	if [[ -f "${file}" ]] && grep -qF -- "${needle}" "${file}"; then pass "${name}"; else fail "${name}" "missing: ${needle} in ${file}"; fi
}

# --- Discovery -------------------------------------------------------------

run version-json 0 version --json
contains version-contract "${WORK}/last.out" '"commandContractVersion":1'
contains version-madql "${WORK}/last.out" '"madqlVersions":[1]'

run help 0 help
contains help-run "${WORK}/last.out" "mad run"
contains help-credentials "${WORK}/last.out" "mad credentials"

run help-run 0 help run
contains help-run-usage "${WORK}/last.out" "mad run"
run help-refresh 0 help refresh
contains help-refresh-source "${WORK}/last.out" "--source"
contains help-refresh-host "${WORK}/last.out" "--host"
run help-run-de 0 help run --locale de
contains help-run-de-text "${WORK}/last.out" "Führt ein MADQL-Programm"

run capabilities-json 0 capabilities --json
contains capabilities-run "${WORK}/last.out" '"path":"run"'
contains capabilities-sqlite "${WORK}/last.out" '"token":"sqlite3"'
contains capabilities-formats "${WORK}/last.out" '"name":"csv"'

run contract-run 0 contract run --json
contains contract-run-name "${WORK}/last.out" '"path":"run"'

run completion-bash 0 completion bash
contains completion-run "${WORK}/last.out" "run"

run formats-list 0 formats list --json
contains formats-csv "${WORK}/last.out" '"name":"csv"'

run locales-list 0 locales list --json
contains locales-ptbr "${WORK}/last.out" "pt-BR"

run doctor 0 doctor --json
contains doctor-ok "${WORK}/last.out" '"id":"build"'

# --- Offline demo and standalone queries -----------------------------------

run demo 0 demo --out "${WORK}/trial"
contains demo-program "${WORK}/last.out" "balance.madql"

run run-demo 0 run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json"
contains run-rows "${WORK}/last.out" "invoice_id"
contains run-null "${WORK}/last.out" "NULL"
contains run-count "${WORK}/last.out" "3 rows"

run run-json 0 run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --json
contains run-json-ok "${WORK}/last.out" '"ok":true'
contains run-json-rowcount "${WORK}/last.out" '"rowCount":3'
contains run-json-decimal "${WORK}/last.out" '"40.00"'

run run-csv 0 run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --format csv --out "${WORK}/balance.csv"
contains run-csv-header "${WORK}/balance.csv" "invoice_id,total,amount"

run run-ndjson 0 run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --format ndjson
contains run-ndjson-schema "${WORK}/last.out" '"type":"schema"'
contains run-ndjson-end "${WORK}/last.out" '"type":"end"'

run check-demo 0 check "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json"
contains check-ok "${WORK}/last.out" "ok"

run plan-demo 0 plan "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --json
contains plan-local "${WORK}/last.out" '"local-join"'
contains plan-pending "${WORK}/last.out" '"physical-field"'

run sources-list 0 sources list --bindings "${WORK}/trial/sources.json" --json
contains sources-billing "${WORK}/last.out" '"name":"billing"'
run sources-show 0 sources show billing --bindings "${WORK}/trial/sources.json" --json
contains sources-fingerprint "${WORK}/last.out" '"fingerprint"'
run sources-schema 0 sources schema billing --bindings "${WORK}/trial/sources.json" --json
contains sources-table "${WORK}/last.out" '"name":"Invoice"'

# --- Negative cases --------------------------------------------------------

printf 'MADQL 1; SOURCE s; QUERY q ON s AS SELECT * FROM t; ROOT q;\n' >"${WORK}/bad.madql"
run bad-syntax 6 run "${WORK}/bad.madql" --bindings "${WORK}/trial/sources.json"
contains bad-code "${WORK}/last.err" "E_UNSUPPORTED"

printf 'MADQL 1; SOURCE s; QUERY q ON s AS SELECT t.a AS x FROM t; ROOT q;\n' >"${WORK}/missing.madql"
run missing-binding 6 check "${WORK}/missing.madql"
contains missing-source "${WORK}/last.err" "E_SOURCE"
printf 'SELECT ;\n' >"${WORK}/syntax.madql"
run bad-syntax-check 6 check "${WORK}/syntax.madql" --json
contains bad-syntax-check-code "${WORK}/last.out" '"code":"E_SYNTAX"'

printf 'not a document\n' >"${WORK}/corrupt.mad"
run corrupt-validate 2 validate "${WORK}/corrupt.mad" --json
contains corrupt-validate-code "${WORK}/last.out" '"code":"E_INPUT"'
run corrupt-doctor 2 doctor "${WORK}/corrupt.mad" --json
contains corrupt-doctor-ok "${WORK}/last.out" '"ok":false'

run help-json 1 help --json
contains help-json-code "${WORK}/last.out" '"code":"E_USAGE"'
run version-after-global 0 --json --version
contains version-after-global-commit "${WORK}/last.out" '"sourceCommit"'

run unknown-command 1 frobnicate
run unknown-option 1 run "${WORK}/trial/balance.madql" --nonesuch value
run unknown-command-de 1 --locale de frobnicate
contains unknown-command-de-text "${WORK}/last.err" "Unbekannter Befehl"
run unknown-option-de 1 --locale de help --nonesuch
contains unknown-option-de-text "${WORK}/last.err" "Unbekannte Option"

# --- Report operations -----------------------------------------------------

run inspect-standard 0 inspect "${TEST_DOC}"
contains inspect-format "${WORK}/last.out" "format"

# A copied SQLite document starts with no cache; refresh it, then read the
# published generation offline.
cp "${TEST_DOC}" "${WORK}/chinook.mad"
# The sample's stored SQLite path is absolute on the machine that authored it.
# Put the checked-in database beside the copy too, so a clean CI runner uses the
# document-directory fallback instead of the author's Application Support.
TEST_DB="$(dirname "${TEST_DOC}")/chinook.sqlite3"
if [[ -f "${TEST_DB}" ]]; then cp "${TEST_DB}" "${WORK}/chinook.sqlite3"; fi
run result-before-refresh 4 result "${WORK}/chinook.mad"
run refresh-copy 0 refresh "${WORK}/chinook.mad"

# Endpoint overrides describe one disposable connection.  On a SQLite document
# there is no server to override, and an unknown source name is a reference
# error -- both must be refused before any connection or credential work.
run refresh-sqlite-override 1 refresh "${WORK}/chinook.mad" --host db.example.test --json
contains refresh-sqlite-override-code "${WORK}/last.out" '"code":"E_USAGE"'
run refresh-bad-port 1 refresh "${WORK}/chinook.mad" --port notaport --json
contains refresh-bad-port-code "${WORK}/last.out" '"code":"E_USAGE"'
run refresh-unknown-source 6 refresh "${WORK}/chinook.mad" --source nope --host db.example.test --json
contains refresh-unknown-source-code "${WORK}/last.out" '"code":"E_REFERENCE"'

run result-cached 0 result "${WORK}/chinook.mad" --limit 3 --json
contains result-rowcount "${WORK}/last.out" '"rowCount":'
run export-cached 0 export "${WORK}/chinook.mad" --cached --format csv --out "${WORK}/cached.csv"
contains export-cached-header "${WORK}/cached.csv" "Artist"

# --- Localization ----------------------------------------------------------

run help-de 0 help --locale de
contains help-de-text "${WORK}/last.out" "Beisp"

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]
