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
# Git Bash hands a native Windows program an argument unconverted when its
# POSIX form cannot be resolved -- a regular file where a directory belongs,
# as the blocked-parent test makes.  Give the CLI the Windows form of the
# scratch directory, so every path it receives is the one the shell uses.
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

PASS=0
FAIL=0

hash_of() {
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | cut -d' ' -f1
	else
		sha256sum "$1" | cut -d' ' -f1
	fi
}

pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }

# provision_map BINDINGS MAP SECRETS SOURCE:USER:PASSWORD -- a service map whose
# one profile and envelope are bound to the bindings' endpoint.
provision_map() {
	local bindings="$1" map="$2" secrets="$3"
	shift 3
	mkdir -p "${secrets}"
	"${MAD}" credentials template --bindings "${bindings}" --out "${map}" --json > "${WORK}/provision-receipt.json"
	python3 -I - "${map}" "${WORK}/provision-receipt.json" "${secrets}" "$@" <<'PY'
import json, os, sys
map_path, receipt_path, secrets_dir = sys.argv[1:4]
m = json.load(open(map_path))
r = json.load(open(receipt_path))
for p in m["profiles"]:
    p["enabled"] = True
json.dump(m, open(map_path, "w"), indent="\t")
users = {}
for item in sys.argv[4:]:
    name, user, password = item.split(":", 2)
    users[name] = (user, password)
for entry in r["profiles"]:
    user, password = users[entry["source"]]
    version = [p["versionId"] for p in m["profiles"] if p["id"] == entry["profile"]][0]
    envelope = {"version": 1, "profileId": entry["profile"], "versionId": version,
                "endpointSha256": entry["fingerprint"], "user": user, "password": password}
    with open(os.path.join(secrets_dir, entry["secretRef"]), "w") as handle:
        json.dump(envelope, handle)
    os.chmod(os.path.join(secrets_dir, entry["secretRef"]), 0o600)
PY
}
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; shift; for line in "$@"; do printf '     %s\n' "$line"; done; }

# run NAME EXPECTED_STATUS ARGS...
run() {
	local name="$1" expected="$2"
	shift 2
	local out="${WORK}/${name}.out" err="${WORK}/${name}.err"
	# A failed run must not leave the previous command's output where the
	# contains checks would read it as this command's.
	rm -f "${WORK}/last.out" "${WORK}/last.err"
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
contains version-contract "${WORK}/last.out" '"commandContractVersion":2'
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
contains capabilities-globals "${WORK}/last.out" '"globalOptions":['
contains capabilities-required "${WORK}/last.out" '"requiredOptions":["bindings"]'
contains capabilities-transport "${WORK}/last.out" '"verify-full"'

run contract-run 0 contract run --json
contains contract-run-name "${WORK}/last.out" '"path":"run"'
contains contract-run-global "${WORK}/last.out" '"json"'
contains contract-run-required "${WORK}/last.out" '"required":["program"'

run completion-bash 0 completion bash
contains completion-run "${WORK}/last.out" "run"
contains completion-nested "${WORK}/last.out" "credentials add"
run help-nested 0 help credentials add
contains help-nested-source "${WORK}/last.out" "--source"

run formats-list 0 formats list --json
contains formats-csv "${WORK}/last.out" '"name":"csv"'

run locales-list 0 locales list --json
contains locales-ptbr "${WORK}/last.out" "pt-BR"

run doctor 0 doctor --json
contains doctor-ok "${WORK}/last.out" '"id":"build"'

# --- Offline demo and standalone queries -----------------------------------

run demo 0 demo --out "${WORK}/trial"
contains demo-program "${WORK}/last.out" "balance.madql"

# Paths with spaces and a program read from standard input are ordinary input.
run demo-spaces 0 demo --out "${WORK}/demo with spaces"
run run-spaces 0 run "${WORK}/demo with spaces/balance.madql" \
	--bindings "${WORK}/demo with spaces/sources.json"
contains run-spaces-rows "${WORK}/last.out" "invoice_id"
cat "${WORK}/trial/balance.madql" | "${MAD}" run - --bindings "${WORK}/trial/sources.json" --json \
	>"${WORK}/stdin.out" 2>"${WORK}/stdin.err"
if [[ $? -eq 0 ]] && grep -q '"rowCount":3' "${WORK}/stdin.out"; then
	pass run-stdin
else
	fail run-stdin "$(cat "${WORK}/stdin.err")"
fi

# An ordinary program file is complete without standard input: a closed
# descriptor and a redirected one must both leave the operation unchanged.
"${MAD}" run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --json \
	0<&- >"${WORK}/closed-stdin.out" 2>"${WORK}/closed-stdin.err"
if [[ $? -eq 0 ]] && grep -q '"rowCount":3' "${WORK}/closed-stdin.out"; then
	pass run-closed-stdin
else
	fail run-closed-stdin "$(cat "${WORK}/closed-stdin.err")"
fi
"${MAD}" run "${WORK}/trial/balance.madql" --bindings "${WORK}/trial/sources.json" --json \
	</dev/null >"${WORK}/redirected-stdin.out" 2>"${WORK}/redirected-stdin.err"
if [[ $? -eq 0 ]] && grep -q '"rowCount":3' "${WORK}/redirected-stdin.out"; then
	pass run-redirected-stdin
else
	fail run-redirected-stdin "$(cat "${WORK}/redirected-stdin.err")"
fi

# A non-ASCII directory name is an ordinary path component.
run demo-unicode 0 demo --out "${WORK}/données 演示"
run run-unicode 0 run "${WORK}/données 演示/balance.madql" \
	--bindings "${WORK}/données 演示/sources.json"
contains run-unicode-rows "${WORK}/last.out" "invoice_id"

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

# Offset needs a stable order in every output format, not just JSON/CSV.
printf 'SELECT Invoice.InvoiceId AS id FROM billing.Invoice AS Invoice;\n' \
	>"${WORK}/unordered.madql"
run offset-unordered-table 6 run "${WORK}/unordered.madql" --bindings "${WORK}/trial/sources.json" \
	--offset 1 --format table
contains offset-unordered-table-code "${WORK}/last.err" "E_UNSUPPORTED"

run sources-list 0 sources list --bindings "${WORK}/trial/sources.json" --json
contains sources-billing "${WORK}/last.out" '"name":"billing"'
run sources-show 0 sources show billing --bindings "${WORK}/trial/sources.json" --json
contains sources-fingerprint "${WORK}/last.out" '"fingerprint"'
run sources-schema 0 sources schema billing --bindings "${WORK}/trial/sources.json" --json
contains sources-table "${WORK}/last.out" '"name":"Invoice"'

# A network source that does not name a policy gets the secure default, not a
# silent downgrade.
printf '{"secure":{"driver":"mysql","host":"db.example.test","port":3306,"database":"billing"}}' \
	>"${WORK}/secure.json"
run sources-show-default-transport 0 sources show secure --bindings "${WORK}/secure.json" --json
contains sources-show-default-verify-full "${WORK}/last.out" '"transportMode":"verify-full"'

# --- Negative cases --------------------------------------------------------

# Star expansion requires catalog metadata; offline check refuses it while a
# live run binds the catalog from its bound sources.
printf 'SELECT * FROM billing.Invoice;\n' >"${WORK}/bad.madql"
run bad-syntax 6 check "${WORK}/bad.madql" --bindings "${WORK}/trial/sources.json"
contains bad-code "${WORK}/last.err" "E_UNSUPPORTED"

printf 'SELECT t.a AS x FROM s.t AS t;\n' >"${WORK}/missing.madql"
run missing-binding 6 check "${WORK}/missing.madql"
contains missing-source "${WORK}/last.err" "E_BINDING"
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
DOC_HASH_BEFORE="$(hash_of "${WORK}/chinook.mad")"
run refresh-copy 0 refresh "${WORK}/chinook.mad"
# A short 8.3 Windows path uppercases the extension (.MAD); the document
# extension is the same file type regardless of case.
cp "${TEST_DOC}" "${WORK}/UPPER.MAD"
run refresh-uppercase-extension 0 refresh "${WORK}/UPPER.MAD"
run result-uppercase-extension 0 result "${WORK}/UPPER.MAD" --limit 1 --json
contains result-uppercase-extension-rows "${WORK}/last.out" '"rowCount":'
PUBLISHED_ROWS="$("${MAD}" result "${WORK}/chinook.mad" --limit 1 --json 2>/dev/null \
	| sed -n 's/.*"rowCount":\([0-9]*\).*/\1/p' | head -1)"
run refresh-rows 0 refresh "${WORK}/chinook.mad" --rows 3 --json
contains refresh-rows-count "${WORK}/last.out" '"rowCount":3'
contains refresh-rows-published "${WORK}/last.out" '"published":false'
AFTER_ROWS="$("${MAD}" result "${WORK}/chinook.mad" --limit 1 --json 2>/dev/null \
	| sed -n 's/.*"rowCount":\([0-9]*\).*/\1/p' | head -1)"
if [[ -n "${PUBLISHED_ROWS}" && "${AFTER_ROWS}" == "${PUBLISHED_ROWS}" ]]; then
	pass refresh-rows-does-not-publish
else
	fail refresh-rows-does-not-publish "published rows ${PUBLISHED_ROWS} became ${AFTER_ROWS}"
fi
# A preview's own generation is private; `available` reports the shared
# publication another process can still read.
GEN_FULL="$("${MAD}" result "${WORK}/chinook.mad" --limit 1 --json 2>/dev/null \
	| sed -n 's/.*"generation":"\([^"]*\)".*/\1/p' | head -1)"
AVAILABLE_ROWS="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); a=d.get("available") or {}; print(a.get("generation",""))' "${WORK}/refresh-rows.out")"
if [[ -n "${GEN_FULL}" && "${AVAILABLE_ROWS}" == "${GEN_FULL}" ]]; then
	pass refresh-rows-available-published
else
	fail refresh-rows-available-published "available ${AVAILABLE_ROWS:-none}, published ${GEN_FULL:-none}"
fi
# A failed preview refresh still reports the previous publication.
MAD_CLI_TEST_FAIL_REFRESH=1 "${MAD}" refresh "${WORK}/chinook.mad" --rows 2 --json \
	>"${WORK}/rows-failure.out" 2>"${WORK}/rows-failure.err"
ROWS_FAILURE_STATUS=$?
FAILURE_AVAILABLE="$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); a=d.get("available") or {}; print(a.get("generation",""))' "${WORK}/rows-failure.out" 2>/dev/null)"
if [[ "${ROWS_FAILURE_STATUS}" -ne 0 && -n "${GEN_FULL}" && "${FAILURE_AVAILABLE}" == "${GEN_FULL}" ]]; then
	pass refresh-rows-failure-available
else
	fail refresh-rows-failure-available "exit ${ROWS_FAILURE_STATUS}: $(head -2 "${WORK}/rows-failure.out")"
fi
# The removed legacy credential option is an unknown option, and its value is
# never echoed by the diagnostic.
run legacy-credentials 1 refresh "${WORK}/chinook.mad" --credentials user:s3cret --json
contains legacy-credentials-code "${WORK}/last.out" '"code":"E_USAGE"'
if grep -q 's3cret' "${WORK}/last.out" "${WORK}/last.err"; then
	fail legacy-credentials-secret "the removed password reached the output"
else
	pass legacy-credentials-secret
fi
run serve-json 1 serve --json
contains serve-json-code "${WORK}/last.out" '"code":"E_USAGE"'
if [[ "$(hash_of "${WORK}/chinook.mad")" == "${DOC_HASH_BEFORE}" ]]; then
	pass refresh-leaves-document-unchanged
else
	fail refresh-leaves-document-unchanged "refresh wrote the document"
fi

# A client cannot weaken a saved binding by rewording the bindings it runs
# with: the map was provisioned for verify-full plus a CA, and the endpoint
# identity covers the transport mode and the CA content.  Both weakened copies
# are refused before the credential is released or a connection is attempted
# (192.0.2.1 is TEST-NET-1 and answers nothing).
printf 'MAD trust anchor\n' > "${WORK}/policy-ca.pem"
printf 'MAD other anchor\n' > "${WORK}/policy-ca-other.pem"
cat > "${WORK}/policy-bindings.json" <<EOF
{"db":{"driver":"mysql","host":"192.0.2.1","port":3306,"database":"employees","transport":"verify-full","serverName":"db.example.com","ca":"${WORK}/policy-ca.pem"}}
EOF
provision_map "${WORK}/policy-bindings.json" "${WORK}/policy-map.json" \
	"${WORK}/policy-secrets" "db:testuser:testpass"
cp "${WORK}/policy-bindings.json" "${WORK}/policy-authorized.json"
sed 's/"verify-full"/"prefer"/' "${WORK}/policy-authorized.json" > "${WORK}/policy-weakened.json"
sed 's#policy-ca.pem#policy-ca-other.pem#' "${WORK}/policy-authorized.json" > "${WORK}/policy-ca-swap.json"
cat > "${WORK}/policy.madql" <<'EOF'
SELECT employees.emp_no AS id
FROM db.employees AS employees
WHERE employees.emp_no = 1;
EOF
# The binding names this bindings file.  Editing its policy in place must not
# satisfy the binding.
cp "${WORK}/policy-weakened.json" "${WORK}/policy-bindings.json"
run policy-transport-weak 4 run "${WORK}/policy.madql" \
	--bindings "${WORK}/policy-bindings.json" --credential-map "${WORK}/policy-map.json" \
	--credential-dir "${WORK}/policy-secrets" --json
contains policy-transport-weak-reason "${WORK}/last.out" '"reason":"endpoint_mismatch"'
cp "${WORK}/policy-ca-swap.json" "${WORK}/policy-bindings.json"
run policy-ca-swap 4 run "${WORK}/policy.madql" \
	--bindings "${WORK}/policy-bindings.json" --credential-map "${WORK}/policy-map.json" \
	--credential-dir "${WORK}/policy-secrets" --json
contains policy-ca-swap-reason "${WORK}/last.out" '"reason":"endpoint_mismatch"'
if grep -qE 'testpass|testuser' "${WORK}/policy-transport-weak.out" "${WORK}/policy-ca-swap.out"; then
	fail policy-secret-not-echoed "a credential reached the output"
else
	pass policy-secret-not-echoed
fi

# A read-only document still refreshes: the working store and the session cache
# are writable even when the source archive is not.
cp "${WORK}/chinook.mad" "${WORK}/readonly.mad"
chmod 0444 "${WORK}/readonly.mad"
run refresh-read-only 0 refresh "${WORK}/readonly.mad"
chmod 0644 "${WORK}/readonly.mad"

# A failed refresh leaves the document exactly as it was, including its bytes.
mkdir -p "${WORK}/failing"
cp "${WORK}/chinook.mad" "${WORK}/failing/fail.mad"
cp "${WORK}/chinook.sqlite3" "${WORK}/failing/" 2>/dev/null || true
FAIL_HASH_BEFORE="$(hash_of "${WORK}/failing/fail.mad")"
if MAD_CLI_TEST_FAIL_RECEIPT=1 "${MAD}" refresh "${WORK}/failing/fail.mad" --json \
	>"${WORK}/failing/out.json" 2>"${WORK}/failing/err"; then
	fail refresh-failure 0 "the injected failure refreshed successfully"
	cp "${WORK}/failing/out.json" "${WORK}/last.out"
else
	cp "${WORK}/failing/out.json" "${WORK}/last.out"
	pass refresh-failure
fi
contains refresh-failure-code "${WORK}/last.out" '"code":"E_GENERATION"'
if [[ "$(hash_of "${WORK}/failing/fail.mad")" == "${FAIL_HASH_BEFORE}" ]]; then
	pass failed-refresh-leaves-document-unchanged
else
	fail failed-refresh-leaves-document-unchanged "failed refresh wrote the document"
fi

run transport-bad-mode 1 refresh "${WORK}/chinook.mad" --transport opportunistic --json
contains transport-bad-mode-code "${WORK}/last.out" '"code":"E_USAGE"'
run transport-sqlite 1 refresh "${WORK}/chinook.mad" --transport prefer --json
contains transport-sqlite-code "${WORK}/last.out" '"code":"E_USAGE"'
run transport-cached 1 export "${WORK}/chinook.mad" --cached --format csv \
	--out "${WORK}/transport.csv" --transport prefer --json
contains transport-cached-code "${WORK}/last.out" '"code":"E_USAGE"'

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
run result-empty-generation 1 result "${WORK}/chinook.mad" --generation "" --json
contains result-empty-generation-code "${WORK}/last.out" '"code":"E_USAGE"'
run export-cached 0 export "${WORK}/chinook.mad" --cached --format csv --out "${WORK}/cached.csv"
contains export-cached-header "${WORK}/cached.csv" "Artist"

# --- Bounded cached reads and streaming exports ----------------------------

# A successful result overwrite replaces atomically and leaves no staging file.
printf 'to replace\n' >"${WORK}/result-overwrite.json"
run result-overwrite 0 result "${WORK}/chinook.mad" --limit 1 --format json --out "${WORK}/result-overwrite.json"
if grep -q '"columns"' "${WORK}/result-overwrite.json" && ! grep -q 'to replace' "${WORK}/result-overwrite.json"; then
	pass result-overwrite-replaced
else
	fail result-overwrite-replaced "the destination was not replaced"
fi
if [[ -z "$(find "${WORK}" -maxdepth 1 -name '.mad-export-*' -print -quit)" ]]; then
	pass result-overwrite-no-staging
else
	fail result-overwrite-no-staging "a result staging file was left behind"
fi
# Paged CSV is the exact slice of the full CSV, in order.
"${MAD}" result "${WORK}/chinook.mad" --format csv >"${WORK}/result-full.csv" 2>"${WORK}/result-full.err"
"${MAD}" result "${WORK}/chinook.mad" --format csv --offset 2 --limit 4 >"${WORK}/result-page.csv" 2>"${WORK}/result-page.err"
if python3 -I - "${WORK}/result-full.csv" "${WORK}/result-page.csv" <<'PYCHECK'
import sys
full = open(sys.argv[1], 'rb').read().split(b'\r\n')
page = open(sys.argv[2], 'rb').read().split(b'\r\n')
expected = full[:1] + full[3:7] + [b'']
assert page == expected, (page[:2], expected[:2])
PYCHECK
then pass result-page-csv-slice; else fail result-page-csv-slice "paged CSV differs from the full slice"; fi
"${MAD}" result "${WORK}/chinook.mad" --format json >"${WORK}/result-full.json" 2>"${WORK}/result-full-json.err"
"${MAD}" result "${WORK}/chinook.mad" --format json --offset 1 --limit 2 >"${WORK}/result-page.json" 2>"${WORK}/result-page-json.err"
if python3 -I - "${WORK}/result-full.json" "${WORK}/result-page.json" <<'PYJSON'
import json, sys
full = json.load(open(sys.argv[1]))
page = json.load(open(sys.argv[2]))
assert page["columns"] == full["columns"]
assert page["rows"] == full["rows"][1:3]
assert page["rowCount"] == full["rowCount"]
assert page["returned"] == 2
assert page["truncated"] is True
PYJSON
then pass result-page-json-slice; else fail result-page-json-slice "paged JSON differs from the full slice"; fi

# --- Publication integrity -------------------------------------------------

# The receipt is the commit point.  Every check below either proves a reader
# sees one complete generation or proves a failed publication left the prior
# one untouched.
generation_of() {
	"${MAD}" result "$1" --json 2>/dev/null | grep -o '"generation":"[^"]*"' | head -1 | cut -d'"' -f4
}

cache_map_of() {
	local json path
	json="$("${MAD}" inspect "$1" --json 2>/dev/null)"
	path="$(printf '%s' "${json}" | sed -n 's#.*"cache":{[^}]*"path":"\([^"]*\)".*#\1#p')"
	printf '%s' "${path}" | sed 's#\\/#/#g'
}

cache_dir_of() {
	local path
	path="$(cache_map_of "$1")"
	[[ -n "${path}" ]] && dirname "${path}"
}

# --summary reads only publication metadata and columns.  The row database of a
# separate refreshed copy is replaced with a valid SQLite file lacking the row
# table: the receipt checks still pass, the schema/count still load, metadata
# still summarizes, and any read of the rows fails explicitly.
mkdir -p "${WORK}/summary-only"
cp "${WORK}/chinook.mad" "${WORK}/summary-only/summary-only.mad"
cp "${WORK}/chinook.sqlite3" "${WORK}/summary-only/chinook.sqlite3" 2>/dev/null || true
run summary-only-refresh 0 refresh "${WORK}/summary-only/summary-only.mad" --json
SUMMARY_CACHE_DIR="$(cache_dir_of "${WORK}/summary-only/summary-only.mad")"
SUMMARY_GEN="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["generation"])' "${SUMMARY_CACHE_DIR}/generation.json")"
SUMMARY_ROW="${SUMMARY_CACHE_DIR}/${SUMMARY_GEN}.maddb"
mv "${SUMMARY_ROW}" "${SUMMARY_ROW}.orig"
python3 -I - "${SUMMARY_ROW}" <<'PYBROKEN'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE unrelated(x integer)")
db.execute("INSERT INTO unrelated VALUES (1)")
db.commit()
db.close()
PYBROKEN
run summary-only-metadata 0 result "${WORK}/summary-only/summary-only.mad" --summary --json
contains summary-only-rowcount "${WORK}/last.out" '"rowCount":'
contains summary-only-columns "${WORK}/last.out" '"columns":['
run summary-only-reads-rows 5 result "${WORK}/summary-only/summary-only.mad" --limit 1 --json
contains summary-only-read-error "${WORK}/last.out" '"code":"E_OUTPUT"'
mv "${SUMMARY_ROW}.orig" "${SUMMARY_ROW}"

GEN_BEFORE="$(generation_of "${WORK}/chinook.mad")"
if [[ -n "${GEN_BEFORE}" ]]; then pass gen-before; else fail gen-before "no generation on result"; fi
CACHE_DIR="$(cache_dir_of "${WORK}/chinook.mad")"
RECEIPT="${CACHE_DIR}/generation.json"
if [[ -f "${RECEIPT}" ]]; then pass receipt-exists; else fail receipt-exists "missing ${RECEIPT}"; fi
if grep -q '"version":1' "${RECEIPT}" 2>/dev/null; then pass receipt-version; else fail receipt-version "missing version 1"; fi
if grep -q "\"generation\":\"${GEN_BEFORE}\"" "${RECEIPT}" 2>/dev/null; then pass receipt-generation; else fail receipt-generation "receipt generation differs"; fi
if grep -Eq '"definitionSha256":"[0-9a-f]{64}"' "${RECEIPT}" 2>/dev/null; then pass receipt-fingerprint; else fail receipt-fingerprint "missing definition hash"; fi
if grep -q '"nodes":{' "${RECEIPT}" 2>/dev/null; then pass receipt-nodes; else fail receipt-nodes "missing node table"; fi

cp "${RECEIPT}" "${WORK}/receipt.json"
printf 'not a receipt\n' >"${RECEIPT}"
run receipt-corrupt 4 result "${WORK}/chinook.mad" --json
contains receipt-corrupt-code "${WORK}/last.out" '"code":"E_GENERATION"'
run receipt-corrupt-inspect 0 inspect "${WORK}/chinook.mad" --json
if python3 -I - "${WORK}/last.out" <<'PYINSPECT'
import json, sys
data = json.load(open(sys.argv[1]))
assert data.get("ok") is True
cache = data.get("cache", {})
assert cache.get("available") is False, cache
assert cache.get("detail"), cache
PYINSPECT
then
	pass receipt-corrupt-inspect-unavailable
else
	fail receipt-corrupt-inspect-unavailable "inspect presented a damaged modern cache as available"
fi
cp "${WORK}/receipt.json" "${RECEIPT}"

MARKER="${CACHE_DIR}/publication-format.json"
if [[ -f "${MARKER}" ]] && grep -q '"state":"committed"' "${MARKER}"; then
	pass marker-committed
else
	fail marker-committed "the refresh wrote no committed format marker"
fi

# A receipt written before the marker existed is still a valid publication.
mv "${MARKER}" "${WORK}/marker.legacy"
run receipt-without-marker 0 result "${WORK}/chinook.mad" --limit 1 --json
contains receipt-without-marker-ok "${WORK}/last.out" '"ok":true'
mv "${WORK}/marker.legacy" "${MARKER}"

mv "${RECEIPT}" "${WORK}/receipt.away"
# A modern cache whose mandatory receipt is missing must fail closed.  It must
# never be read as a release-era latest-only cache.
run receipt-missing 4 result "${WORK}/chinook.mad" --limit 1 --json
contains receipt-missing-code "${WORK}/last.out" '"code":"E_GENERATION"'
mv "${WORK}/receipt.away" "${RECEIPT}"

# A genuine release-era cache has no receipt, no marker and no retained
# generation map.  Its stable root map remains readable.
STABLE_MAP="$(cache_map_of "${WORK}/chinook.mad")"
mv "${RECEIPT}" "${WORK}/receipt.modern"
mkdir -p "${WORK}/retained"
for map in "${CACHE_DIR}"/*.mdcache; do
	[[ -e "${map}" ]] || continue
	[[ "${map}" == "${STABLE_MAP}" ]] && continue
	mv "${map}" "${WORK}/retained/"
done
if [[ -z "${STABLE_MAP}" || ! -f "${STABLE_MAP}" ]]; then fail legacy-cache-fixture "no stable map found"; fi
cp "${STABLE_MAP}" "${WORK}/stable.orig"
mv "${MARKER}" "${WORK}/marker.away" 2>/dev/null || true
run legacy-cache-read 0 result "${WORK}/chinook.mad" --limit 1 --json
contains legacy-cache-read-ok "${WORK}/last.out" '"ok":true'

# An interrupted upgrade of that cache keeps the prior legacy publication:
# the pending marker names the stable map it started from.
STABLE_HASH="$(hash_of "${STABLE_MAP}")"
printf '{"version":1,"format":"mad-generation","state":"pending","previousFormat":"legacy","previousStableSha256":"%s"}\n' \
	"${STABLE_HASH}" >"${MARKER}"
run legacy-upgrade-pending 0 result "${WORK}/chinook.mad" --limit 1 --json
contains legacy-upgrade-pending-ok "${WORK}/last.out" '"ok":true'
printf '\001' >>"${STABLE_MAP}"
run legacy-upgrade-switched 4 result "${WORK}/chinook.mad" --limit 1 --json
contains legacy-upgrade-switched-code "${WORK}/last.out" '"code":"E_GENERATION"'
rm -f "${MARKER}"
cp "${WORK}/stable.orig" "${STABLE_MAP}"

# A failed upgrade restores the legacy cache exactly.
if MAD_CLI_TEST_FAIL_RECEIPT=1 "${MAD}" refresh "${WORK}/chinook.mad" --json >"${WORK}/upgrade.out" 2>&1; then
	fail legacy-upgrade-rollback "faulted upgrade succeeded"
else
	pass legacy-upgrade-rollback
fi
if [[ ! -f "${MARKER}" ]]; then pass legacy-upgrade-marker-restored; else fail legacy-upgrade-marker-restored "a marker survived a failed upgrade"; fi
run legacy-upgrade-readable 0 result "${WORK}/chinook.mad" --limit 1 --json
contains legacy-upgrade-readable-ok "${WORK}/last.out" '"ok":true'

# An interrupted first publication leaves no stable map and no receipt: fail
# closed rather than reporting an absence of data as a success.
mv "${STABLE_MAP}" "${WORK}/stable.away"
printf '{"version":1,"format":"mad-generation","state":"pending","previousFormat":"none","previousStableSha256":null}\n' \
	>"${MARKER}"
run interrupted-first-publication 4 result "${WORK}/chinook.mad" --limit 1 --json
contains interrupted-first-publication-code "${WORK}/last.out" '"code":"E_GENERATION"'
rm -f "${MARKER}"
mv "${WORK}/stable.away" "${STABLE_MAP}"

# Restore the modern publication for the checks that follow.
mv "${WORK}/marker.away" "${MARKER}"
mv "${WORK}/receipt.modern" "${RECEIPT}"
for map in "${WORK}"/retained/*.mdcache; do
	[[ -e "${map}" ]] || continue
	mv "${map}" "${CACHE_DIR}/"
done
rmdir "${WORK}/retained"

ROW_NAME="$(grep -o '"[^"]*\.maddb"' "${RECEIPT}" | head -1 | tr -d '"')"
if [[ -n "${ROW_NAME}" && -f "${CACHE_DIR}/${ROW_NAME}" ]]; then
	mv "${CACHE_DIR}/${ROW_NAME}" "${WORK}/row.maddb"
	run receipt-row-missing 4 result "${WORK}/chinook.mad" --json
	contains receipt-row-missing-code "${WORK}/last.out" '"code":"E_GENERATION"'
	mv "${WORK}/row.maddb" "${CACHE_DIR}/${ROW_NAME}"
else
	fail receipt-row-missing "the receipt named no readable row file"
fi

sed 's/"version":1/"version":2/' "${WORK}/receipt.json" >"${RECEIPT}"
run receipt-version-unsupported 4 result "${WORK}/chinook.mad" --json
contains receipt-version-unsupported-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/receipt.json" "${RECEIPT}"

sed 's/"definitionSha256":"[0-9a-f]*"/"definitionSha256":"not-a-digest"/' \
	"${WORK}/receipt.json" >"${RECEIPT}"
run receipt-bad-fingerprint 4 result "${WORK}/chinook.mad" --json
contains receipt-bad-fingerprint-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/receipt.json" "${RECEIPT}"

printf '{"version":1,"nodes":[],"columns":[],"sources":[]}\n' >"${RECEIPT}"
run receipt-bad-nodes 4 result "${WORK}/chinook.mad" --json
contains receipt-bad-nodes-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/receipt.json" "${RECEIPT}"

MAP_NAME="$(grep -o '"[^"]*\.mdcache"' "${RECEIPT}" | head -1 | tr -d '"')"
if [[ -n "${MAP_NAME}" && -f "${CACHE_DIR}/${MAP_NAME}" ]]; then
	mv "${CACHE_DIR}/${MAP_NAME}" "${WORK}/map.mdcache"
	run receipt-map-missing 4 result "${WORK}/chinook.mad" --json
	contains receipt-map-missing-code "${WORK}/last.out" '"code":"E_GENERATION"'
	mv "${WORK}/map.mdcache" "${CACHE_DIR}/${MAP_NAME}"
else
	fail receipt-map-missing "the receipt named no readable column map"
fi

# The receipt's column names, order, types and row count must match the retained
# map, not merely its column count.  A same-count tampered map or a missing column
# definition is a corrupt publication, never a verified summary or data read.
cp "${CACHE_DIR}/${MAP_NAME}" "${WORK}/map.good.mdcache"
cp "${RECEIPT}" "${WORK}/receipt.good-map.json"
python3 -I - "${CACHE_DIR}/${MAP_NAME}" <<'PYMAPCOLS'
import plistlib, sys
path = sys.argv[1]
data = plistlib.load(open(path, "rb"))
old_keys = list(data.get("columnKeys", []))
new_keys = ["cTampered%d" % index for index in range(len(old_keys))]
columns = {}
for old_key, new_key in zip(old_keys, new_keys):
    column = dict(data["columns"][old_key])
    column["identifier"] = "tampered:" + str(column.get("identifier", ""))
    columns[new_key] = column
data["columnKeys"] = new_keys
data["columns"] = columns
open(path, "wb").write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
PYMAPCOLS
run receipt-map-column-mismatch 4 result "${WORK}/chinook.mad" --summary --json
contains receipt-map-column-mismatch-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/map.good.mdcache" "${CACHE_DIR}/${MAP_NAME}"
python3 -I - "${CACHE_DIR}/${MAP_NAME}" <<'PYMAPMISSING'
import plistlib, sys
path = sys.argv[1]
data = plistlib.load(open(path, "rb"))
del data["columns"][data["columnKeys"][0]]
open(path, "wb").write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
PYMAPMISSING
run receipt-map-column-missing 4 result "${WORK}/chinook.mad" --summary --json
contains receipt-map-column-missing-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/map.good.mdcache" "${CACHE_DIR}/${MAP_NAME}"
python3 -I - "${CACHE_DIR}/${MAP_NAME}" <<'PYMAPTYPE'
import plistlib, sys
path = sys.argv[1]
data = plistlib.load(open(path, "rb"))
first = data["columnKeys"][0]
data["columns"][first]["type"] = 11 if data["columns"][first].get("type") != 11 else 8
open(path, "wb").write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
PYMAPTYPE
run receipt-map-column-type 4 result "${WORK}/chinook.mad" --summary --json
contains receipt-map-column-type-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/map.good.mdcache" "${CACHE_DIR}/${MAP_NAME}"
python3 -I - "${CACHE_DIR}/${MAP_NAME}" <<'PYMAPROWS'
import plistlib, sys
path = sys.argv[1]
data = plistlib.load(open(path, "rb"))
data["rowCounter"] = int(data.get("rowCounter", 0)) + 1
open(path, "wb").write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
PYMAPROWS
run receipt-map-rowcount 4 result "${WORK}/chinook.mad" --summary --json
contains receipt-map-rowcount-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/map.good.mdcache" "${CACHE_DIR}/${MAP_NAME}"
cp "${WORK}/receipt.good-map.json" "${RECEIPT}"
run receipt-map-restored 0 result "${WORK}/chinook.mad" --summary --json
contains receipt-map-restored-ok "${WORK}/last.out" '"ok":true'

# A failure after the engine wrote rows must roll back to the prior generation,
# not merely report an error while leaving the new rows visible.
if MAD_CLI_TEST_FAIL_RECEIPT=1 "${MAD}" refresh "${WORK}/chinook.mad" --json >"${WORK}/fault.out" 2>"${WORK}/fault.err"; then
	fail receipt-rollback-exit "faulted refresh succeeded"
else
	pass receipt-rollback-exit
fi
contains receipt-rollback-code "${WORK}/fault.out" '"code":"E_GENERATION"'
if [[ "$(generation_of "${WORK}/chinook.mad")" == "${GEN_BEFORE}" ]]; then
	pass receipt-rollback-generation
else
	fail receipt-rollback-generation "reader did not return the previous generation"
fi
if MAD_CLI_TEST_FAIL_RETAINED_MAP=1 "${MAD}" refresh "${WORK}/chinook.mad" --json >"${WORK}/fault2.out" 2>"${WORK}/fault2.err"; then
	fail retained-map-rollback-exit "faulted refresh succeeded"
else
	pass retained-map-rollback-exit
fi
contains retained-map-rollback-code "${WORK}/fault2.out" '"code":"E_GENERATION"'
if [[ "$(generation_of "${WORK}/chinook.mad")" == "${GEN_BEFORE}" ]]; then
	pass retained-map-rollback-generation
else
	fail retained-map-rollback-generation "reader did not return the previous generation"
fi

# A pin on the current generation reads exactly that token.  Once a later
# publication removes its receipt entry, the pin fails closed; it must never
# substitute the newer rows.
run refresh-again 0 refresh "${WORK}/chinook.mad"
GEN_PINNED="$(generation_of "${WORK}/chinook.mad")"
run result-pinned 0 result "${WORK}/chinook.mad" --generation "${GEN_PINNED}" --limit 1 --json
contains result-pinned-generation "${WORK}/last.out" "\"generation\":\"${GEN_PINNED}\""
run refresh-again-2 0 refresh "${WORK}/chinook.mad"
run result-pinned-stale 4 result "${WORK}/chinook.mad" --generation "${GEN_PINNED}" --limit 1 --json
contains result-pinned-stale-code "${WORK}/last.out" '"code":"E_GENERATION"'
# An unavailable generation request preserves an existing destination, leaves the
# cache and the report definition untouched, and never refreshes the report.
printf 'keep result destination\n' >"${WORK}/pinned-result-dest.json"
printf 'keep export destination\n' >"${WORK}/pinned-export-dest.csv"
PINNED_TARGET_BEFORE="$(generation_of "${WORK}/chinook.mad")"
PINNED_FILES_BEFORE="$(find "${CACHE_DIR}" -maxdepth 1 -type f -exec basename {} \; | sort | tr '\n' '?')"
run result-pinned-unavailable-dest 4 result "${WORK}/chinook.mad" --generation "${GEN_PINNED}" --out "${WORK}/pinned-result-dest.json" --json
contains result-pinned-unavailable-dest-code "${WORK}/last.out" '"code":"E_GENERATION"'
run export-pinned-unavailable-dest 4 export "${WORK}/chinook.mad" --format csv --generation "${GEN_PINNED}" --out "${WORK}/pinned-export-dest.csv" --json
contains export-pinned-unavailable-dest-code "${WORK}/last.out" '"code":"E_GENERATION"'
PINNED_FILES_AFTER="$(find "${CACHE_DIR}" -maxdepth 1 -type f -exec basename {} \; | sort | tr '\n' '?')"
if [[ "$(cat "${WORK}/pinned-result-dest.json")" == "keep result destination" && \
	"$(cat "${WORK}/pinned-export-dest.csv")" == "keep export destination" && \
	"$(generation_of "${WORK}/chinook.mad")" == "${PINNED_TARGET_BEFORE}" && \
	"${PINNED_FILES_BEFORE}" == "${PINNED_FILES_AFTER}" ]]; then
	pass pinned-unavailable-preserves-state
else
	fail pinned-unavailable-preserves-state "a failed generation request changed a destination, the cache or the generation"
fi

# Repeated publications prune generations that have left the receipt and its
# one-publication grace, so the cache does not accumulate one row database per
# refresh.  The current generation remains readable.
for i in 1 2 3; do
	run "generation-retention-refresh-${i}" 0 refresh "${WORK}/chinook.mad"
done
GENERATION_ROWS="$(find "${CACHE_DIR}" -maxdepth 1 -type f -name '*.maddb' | wc -l | tr -d ' ')"
if [[ "${GENERATION_ROWS}" -ge 1 && "${GENERATION_ROWS}" -le 2 ]]; then
	pass generations-bounded
else
	fail generations-bounded "expected at most two generation row files, found ${GENERATION_ROWS}"
fi
TELEMETRY_FILES="$(find "${CACHE_DIR}" -maxdepth 1 -type f -name '*.telemetry.json' | wc -l | tr -d ' ')"
if [[ "${TELEMETRY_FILES}" -le 2 ]]; then
	pass telemetry-bounded
else
	fail telemetry-bounded "expected at most two telemetry sidecars, found ${TELEMETRY_FILES}"
fi
# Pruning owns only cache generation files.  A foreign file that merely shares
# a suffix and a directory with a generation-shaped name are left alone.
FOREIGN_FILE="${CACHE_DIR}/foreign-notes.maddb"
FOREIGN_DIR="${CACHE_DIR}/123e4567-e89b-12d3-a456-426614174000.maddb"
printf 'keep\n' >"${FOREIGN_FILE}"
mkdir -p "${FOREIGN_DIR}"
run generation-prune-preserves-foreign-refresh 0 refresh "${WORK}/chinook.mad"
if [[ -f "${FOREIGN_FILE}" && -d "${FOREIGN_DIR}" ]]; then
	pass generation-prune-preserves-foreign
else
	fail generation-prune-preserves-foreign "generation pruning removed a foreign file or directory"
fi
rm -f "${FOREIGN_FILE}"
rmdir "${FOREIGN_DIR}"
# A killed staged write can leave SQLite's -journal/-wal/-shm companions beside a
# generation that later stops being referenced.  They belong to that generation
# token and are pruned with it; a foreign journal is left alone.
ORPHAN_TOKEN="$(python3 -I -c 'import uuid; print(str(uuid.uuid4()).upper())')"
for suffix in .maddb-journal .maddb-wal .maddb-shm; do
	printf 'orphan\n' >"${CACHE_DIR}/${ORPHAN_TOKEN}${suffix}"
done
printf 'foreign\n' >"${CACHE_DIR}/foreign-notes.maddb-journal"
run generation-prune-orphan-sidecars-refresh 0 refresh "${WORK}/chinook.mad"
if [[ ! -e "${CACHE_DIR}/${ORPHAN_TOKEN}.maddb-journal" && \
	! -e "${CACHE_DIR}/${ORPHAN_TOKEN}.maddb-wal" && \
	! -e "${CACHE_DIR}/${ORPHAN_TOKEN}.maddb-shm" && \
	-f "${CACHE_DIR}/foreign-notes.maddb-journal" ]]; then
	pass generation-prune-orphan-sidecars
else
	fail generation-prune-orphan-sidecars "orphaned SQLite generation companions were not pruned cleanly"
fi
rm -f "${CACHE_DIR}/foreign-notes.maddb-journal"
run retained-current-readable 0 result "${WORK}/chinook.mad" --limit 1 --json
contains retained-current-ok "${WORK}/last.out" '"ok":true'

# Two publishers serialize on the cache lock; whichever wins, the receipt and
# the rows a reader sees must name the same complete generation.
"${MAD}" refresh "${WORK}/chinook.mad" --json >"${WORK}/writer1.out" 2>"${WORK}/writer1.err" & W1=$!
"${MAD}" refresh "${WORK}/chinook.mad" --json >"${WORK}/writer2.out" 2>"${WORK}/writer2.err" & W2=$!
wait "${W1}"; S1=$?
wait "${W2}"; S2=$?
if [[ "${S1}" -eq 0 && "${S2}" -eq 0 ]]; then pass concurrent-writers; else fail concurrent-writers "exits ${S1} and ${S2}"; fi
GEN_AFTER="$(generation_of "${WORK}/chinook.mad")"
if [[ -n "${GEN_AFTER}" ]] && grep -q "\"generation\":\"${GEN_AFTER}\"" "${RECEIPT}"; then
	pass concurrent-receipt-agrees
else
	fail concurrent-receipt-agrees "result generation does not match the receipt"
fi

# A reader racing a publisher either sees one complete generation or fails
# closed; it never reports another generation's row count.  The expected count
# comes from the fixture, which differs between the developer and runtime images.
EXPECTED_ROWS="$("${MAD}" result "${WORK}/chinook.mad" --limit 1 --json 2>/dev/null \
	| sed -n 's/.*"rowCount":\([0-9]*\).*/\1/p' | head -1)"
( for i in 1 2 3; do "${MAD}" refresh "${WORK}/chinook.mad" >/dev/null 2>&1; done ) & PUBLISHER=$!
MIXED=0
for i in 1 2 3 4 5 6 7 8; do
	"${MAD}" result "${WORK}/chinook.mad" --limit 1 --json >"${WORK}/race.out" 2>/dev/null
	status=$?
	if [[ "${status}" -eq 0 ]]; then
		[[ -n "${EXPECTED_ROWS}" ]] && grep -q "\"rowCount\":${EXPECTED_ROWS}" "${WORK}/race.out" || MIXED=1
	else
		grep -q '"code":"E_GENERATION"' "${WORK}/race.out" || MIXED=1
	fi
done
wait "${PUBLISHER}"
if [[ "${MIXED}" -eq 0 ]]; then pass concurrent-reader; else fail concurrent-reader "a racing reader mixed generations"; fi

# Composition nodes get their own retained generations in the same receipt.
cp "${REPO_ROOT}/Samples/Reports/Chinook-Composition.mad" "${WORK}/composition.mad"
if [[ -f "${REPO_ROOT}/Samples/Reports/chinook.sqlite3" ]]; then
	cp "${REPO_ROOT}/Samples/Reports/chinook.sqlite3" "${WORK}/chinook.sqlite3"
fi
# A malformed node value is a receipt failure, not an Objective-C exception.
cp "${RECEIPT}" "${WORK}/receipt-good-nodes.json"
sed 's/"nodes":{/"nodes":{"2":"oops",/' "${RECEIPT}" > "${WORK}/receipt-bad-node.json"
cp "${WORK}/receipt-bad-node.json" "${RECEIPT}"
run receipt-bad-node 4 result "${WORK}/chinook.mad" --json
contains receipt-bad-node-code "${WORK}/last.out" '"code":"E_GENERATION"'
cp "${WORK}/receipt-good-nodes.json" "${RECEIPT}"

run refresh-composition 0 refresh "${WORK}/composition.mad"
COMPOSE_CACHE="$(cache_dir_of "${WORK}/composition.mad")"
COMPOSE_RECEIPT="${COMPOSE_CACHE}/generation.json"
COMPOSE_NODE_TOKEN="$("${MAD}" result "${WORK}/composition.mad" --query 2 --limit 1 --json 2>/dev/null \
	| sed -n 's/.*"generation":"\([^"]*\)".*/\1/p' | head -1)"
if [[ -n "${COMPOSE_NODE_TOKEN}" ]]; then
	run result-node-max-age 0 result "${WORK}/composition.mad" --query 2 \
		--generation "${COMPOSE_NODE_TOKEN}" --max-age-seconds 600 --json
else
	fail result-node-max-age "no node generation in the receipt"
fi
if grep -q '"2":{' "${COMPOSE_RECEIPT}" 2>/dev/null && grep -q '"3":{' "${COMPOSE_RECEIPT}" 2>/dev/null; then
	pass composition-receipt-nodes
else
	fail composition-receipt-nodes "receipt is missing a child generation"
fi
run result-composition-node 0 result "${WORK}/composition.mad" --query 2 --limit 1 --json
contains result-composition-node-generation "${WORK}/last.out" '"generation":"'

# A composed modern cache is held to the same receipt rule: losing its receipt
# or corrupting its format marker must fail closed, never expose a node map.
COMPOSITION_CACHE="$(cache_dir_of "${WORK}/composition.mad")"
COMPOSITION_RECEIPT="${COMPOSITION_CACHE}/generation.json"
COMPOSITION_MARKER="${COMPOSITION_CACHE}/publication-format.json"
mv "${COMPOSITION_RECEIPT}" "${WORK}/composition-receipt.away"
run composition-receipt-missing 4 result "${WORK}/composition.mad" --query 2 --json
contains composition-receipt-missing-code "${WORK}/last.out" '"code":"E_GENERATION"'
mv "${COMPOSITION_MARKER}" "${WORK}/composition-marker.away"
printf 'not a marker\n' >"${COMPOSITION_MARKER}"
run composition-marker-corrupt 4 result "${WORK}/composition.mad" --query 2 --json
contains composition-marker-corrupt-code "${WORK}/last.out" '"code":"E_GENERATION"'
mv "${WORK}/composition-marker.away" "${COMPOSITION_MARKER}"
mv "${WORK}/composition-receipt.away" "${COMPOSITION_RECEIPT}"

# A promotion of a composed preview publishes the root and each node; the same
# session's node reads must then use the promoted node generations rather than
# the saved publication's old ones or nothing at all.
if python3 -I - "${MAD}" "${WORK}/composition.mad" >"${WORK}/composed-promotion.out" 2>&1 <<'PYCOMPOSEDPROMO'
import json, os, subprocess, sys

mad, document = sys.argv[1], sys.argv[2]

class Client:
    def __init__(self):
        self.proc = subprocess.Popen([mad, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, bufsize=1)
        self.next_id = 0
    def request(self, method, params=None):
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": self.next_id, "method": method, "params": params or {}}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        assert line, self.proc.stderr.read()
        return json.loads(line)
    def close(self):
        try:
            self.request("shutdown")
            self.proc.wait(timeout=10)
        except Exception:
            self.proc.kill()

client = Client()
handle = client.request("open", {"path": document})["result"]["handle"]
layout = client.request("layout-model", {"handle": handle})["result"]
detail = next(section["id"] for section in layout["sections"] if section.get("title") == "Report Detail")
height = next(section["height"] for section in layout["sections"] if section.get("title") == "Report Detail")
edited = client.request("set-section", {"handle": handle, "section": detail, "height": height + 10})
assert edited.get("ok") is True, edited
preview = client.request("refresh", {"handle": handle})
assert preview.get("ok") is True and preview["result"]["published"] is False, preview
root_preview = preview["result"]["generation"]
saved = client.request("write", {"handle": handle, "out": document})
assert saved.get("ok") is True and saved["result"].get("promoted") is True, saved
info = client.request("document-info", {"handle": handle})["result"]
assert info.get("sessionResult") is False and info.get("resultStale") is False, info
root_result = client.request("node-result", {"handle": handle})
assert root_result.get("ok") is True and root_result["result"]["generation"] == root_preview, root_result
node_results = {}
for query_id in (2, 3):
    reply = client.request("node-result", {"handle": handle, "query": query_id})
    assert reply.get("ok") is True, reply
    node_results[query_id] = reply["result"]
client.close()
cache = os.path.dirname(json.loads(subprocess.run([mad, "inspect", document, "--json"], capture_output=True, text=True).stdout)["cache"]["path"])
receipt = json.load(open(os.path.join(cache, "generation.json")))
assert receipt["generation"] == root_preview, receipt
for query_id, result in node_results.items():
    entry = receipt["nodes"][str(query_id)]
    assert result["generation"] == entry["generation"], (query_id, result["generation"], entry["generation"])
    assert result["rowCount"] == entry["rowCount"], (query_id, result["rowCount"], entry["rowCount"])
    fresh = subprocess.run([mad, "result", document, "--query", str(query_id), "--limit", "1", "--json"],
                           capture_output=True, text=True)
    assert fresh.returncode == 0 and json.loads(fresh.stdout)["rowCount"] == entry["rowCount"], fresh.stdout
print("composed promotion checks passed")
PYCOMPOSEDPROMO
then
	pass promotion-composed-nodes
else
	fail promotion-composed-nodes "$(tail -5 "${WORK}/composed-promotion.out")"
fi

# Promoting a complete session preview on Save publishes the new generation
# through the same stable map, receipt and marker transaction as a refresh.
# The saved session must then read that promoted generation, not its previous
# cached rows; the stable map and receipt must agree.  A failed promotion keeps
# the previous publication and leaves the preview readable.
if python3 -I - "${MAD}" "${WORK}/promotion" >"${WORK}/promotion.out" 2>&1 <<'PYPROMOTION'
import json, os, plistlib, sqlite3, subprocess, sys

mad, work = sys.argv[1], sys.argv[2]
os.makedirs(work, exist_ok=True)
db = os.path.join(work, "sales.sqlite3")
connection = sqlite3.connect(db)
connection.executescript("""
    CREATE TABLE sales(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC(10,2));
    INSERT INTO sales VALUES (1, 'Café', 40.00), (2, NULL, 60.00), (3, '日本', 1234.50);
""")
connection.commit()
connection.close()
bindings = os.path.join(work, "bindings.json")
json.dump({"sales": {"driver": "sqlite3", "file": db}}, open(bindings, "w"))
program = os.path.join(work, "sales.madql")
open(program, "w").write(
    "MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
    "  SELECT s.id, s.label, s.amount FROM sales AS s ORDER BY s.id ASC;\n"
    "ROOT sales;\n")
schema = os.path.join(work, "schema.json")
document = os.path.join(work, "sales.mad")

def run(*args):
    return subprocess.run([mad] + list(args), capture_output=True, text=True)

def must(*args):
    result = run(*args)
    assert result.returncode == 0, (args, result.returncode, result.stdout, result.stderr)
    return result

must("sources", "capture", "--bindings", bindings, "--source", "sales", "--out", schema, "--json")
must("madql", "save", program, "--bindings", bindings, "--snapshot", schema, "--out", document, "--json")
must("refresh", document, "--json")
info = json.loads(must("inspect", document, "--json").stdout)
cache = os.path.dirname(info["cache"]["path"])
stable = info["cache"]["path"]

class Client:
    def __init__(self, env=None):
        self.proc = subprocess.Popen([mad, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, bufsize=1, env=env)
        self.next_id = 0
    def request(self, method, params=None):
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"id": self.next_id, "method": method, "params": params or {}}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        assert line, self.proc.stderr.read()
        return json.loads(line)
    def close(self):
        try:
            self.request("shutdown")
            self.proc.wait(timeout=10)
        except Exception:
            self.proc.kill()

client = Client()
handle = client.request("open", {"path": document})["result"]["handle"]
query_model = client.request("query-model", {"handle": handle})["result"]
fields = query_model["tables"][0]["fields"]
id_field = next(field["id"] for field in fields if field["name"] == "id")
added = client.request("add-predicate", {"handle": handle, "leftField": id_field, "operator": 0, "value": "1"})
assert added.get("ok") is True, added
preview = client.request("refresh", {"handle": handle})
assert preview.get("ok") is True and preview["result"]["published"] is False, preview
assert preview["result"]["rowCount"] == 1, preview
promoted_generation = preview["result"]["generation"]
before_preview = client.request("node-result", {"handle": handle})
assert before_preview.get("ok") is True and before_preview["result"]["rowCount"] == 1, before_preview
saved = client.request("write", {"handle": handle, "out": document})
assert saved.get("ok") is True and saved["result"].get("promoted") is True, saved
promoted_info = client.request("document-info", {"handle": handle})["result"]
assert promoted_info.get("sessionResult") is False and promoted_info.get("resultStale") is False, promoted_info
after_promote = client.request("node-result", {"handle": handle})
assert after_promote.get("ok") is True, after_promote
assert after_promote["result"]["generation"] == promoted_generation, after_promote
assert after_promote["result"]["rowCount"] == 1, after_promote
exported = client.request("export", {"handle": handle, "format": "csv"})
assert exported.get("ok") is True and len(exported["result"]["data"].splitlines()) == 2, exported
client.close()

receipt = json.load(open(os.path.join(cache, "generation.json")))
assert receipt["generation"] == promoted_generation and receipt["rowCount"] == 1, receipt
stable_map = plistlib.load(open(stable, "rb"))
assert stable_map.get("urlFastCache") == promoted_generation + ".maddb", stable_map
independent = must("result", document, "--limit", "5", "--format", "csv").stdout
assert len(independent.splitlines()) == 2, independent
inspected = json.loads(must("inspect", document, "--json").stdout)
assert inspected["cache"].get("available") is True and inspected["cache"].get("generation") == promoted_generation, inspected

receipt_snapshot = open(os.path.join(cache, "generation.json"), "rb").read()
stable_snapshot = open(stable, "rb").read()
environment = dict(os.environ)
environment["MAD_CLI_TEST_FAIL_RECEIPT"] = "1"
failing = Client(env=environment)
handle = failing.request("open", {"path": document})["result"]["handle"]
layout = failing.request("layout-model", {"handle": handle})["result"]
detail = next(section["id"] for section in layout["sections"] if section.get("title") == "Report Detail")
current_height = next(section["height"] for section in layout["sections"] if section.get("title") == "Report Detail")
layout_changed = failing.request("set-section", {"handle": handle, "section": detail,
                                                 "height": current_height + 10})
assert layout_changed.get("ok") is True, layout_changed
preview2 = failing.request("refresh", {"handle": handle})
assert preview2.get("ok") is True and preview2["result"]["published"] is False, preview2
failed_generation = preview2["result"]["generation"]
failed_save = failing.request("write", {"handle": handle, "out": document})
assert failed_save.get("ok") is True and failed_save["result"].get("promoted") is False, failed_save
assert "promotionError" in failed_save["result"], failed_save
failed_info = failing.request("document-info", {"handle": handle})["result"]
assert failed_info.get("sessionResult") is True and failed_info.get("resultStale") is False, failed_info
preview_read = failing.request("node-result", {"handle": handle})
assert preview_read.get("ok") is True and preview_read["result"]["generation"] == failed_generation, preview_read
failing.close()
assert open(os.path.join(cache, "generation.json"), "rb").read() == receipt_snapshot
assert open(stable, "rb").read() == stable_snapshot
assert not any(name.startswith(failed_generation) for name in os.listdir(cache))
print("promotion checks passed")
PYPROMOTION
then
	pass promotion-stable-map-and-session
	pass promotion-failure-preserves-publication
else
	fail promotion-stable-map-and-session "$(tail -5 "${WORK}/promotion.out")"
fi

# Export preflight happens before the live refresh.  A bad destination must
# leave the existing generation untouched.
GEN_BEFORE_EXPORT="$(generation_of "${WORK}/chinook.mad")"
# A row result written to the document path would destroy the source; the same
# destination guard the exporters use must run before the write.
cp "${WORK}/chinook.mad" "${WORK}/chinook-intact.mad"
# The credential-mode exclusion is part of the command contract even when the
# static validate path never connects.
run validate-credential-conflict 1 validate "${WORK}/chinook.mad" --store user --prompt --json
contains validate-credential-conflict-code "${WORK}/last.out" '"code":"E_USAGE"'

run result-same-path 1 result "${WORK}/chinook.mad" --out "${WORK}/chinook.mad" --json
contains result-same-path-code "${WORK}/last.out" '"code":"E_USAGE"'
if cmp -s "${WORK}/chinook.mad" "${WORK}/chinook-intact.mad"; then
	pass result-same-path-intact
else
	fail result-same-path-intact "the document was overwritten"
fi

run export-same-path 1 export "${WORK}/chinook.mad" --format csv --out "${WORK}/chinook.mad" --json
contains export-same-path-code "${WORK}/last.out" '"code":"E_USAGE"'
# The same refusal holds without --json: one dispatcher, one set of semantics.
cp "${WORK}/chinook.mad" "${WORK}/legacy-export.mad"
run export-same-path-legacy 1 export "${WORK}/legacy-export.mad" --format csv --out "${WORK}/legacy-export.mad"
if cmp -s "${WORK}/legacy-export.mad" "${WORK}/chinook.mad"; then pass export-same-path-legacy-intact; else fail export-same-path-legacy-intact "the document changed"; fi
: >"${WORK}/not-a-directory"
run export-blocked-parent 5 export "${WORK}/chinook.mad" --format csv \
	--out "${WORK}/not-a-directory/rows.csv" --json
contains export-blocked-parent-code "${WORK}/last.out" '"code":"E_OUTPUT"'
if [[ "$(generation_of "${WORK}/chinook.mad")" == "${GEN_BEFORE_EXPORT}" ]]; then
	pass export-preflight-generation
else
	fail export-preflight-generation "a failed preflight changed the generation"
fi

# A destination that is a directory is refused before the live refresh.
mkdir -p "${WORK}/an-output-directory"
run export-directory-destination 5 export "${WORK}/chinook.mad" --format csv \
	--out "${WORK}/an-output-directory" --json
contains export-directory-destination-code "${WORK}/last.out" '"code":"E_OUTPUT"'
if [[ "$(generation_of "${WORK}/chinook.mad")" == "${GEN_BEFORE_EXPORT}" ]]; then
	pass export-directory-destination-generation
else
	fail export-directory-destination-generation "a directory destination changed the generation"
fi

# A path component that cannot be created is refused before the live refresh
# commits a generation, and no destination directory is created.
LONG_COMPONENT="$(printf '%0.sa' {1..300})"
run export-long-component 5 export "${WORK}/chinook.mad" --format csv \
	--out "${WORK}/export-long/${LONG_COMPONENT}/rows.csv" --json
contains export-long-component-code "${WORK}/last.out" '"code":"E_OUTPUT"'
if [[ "$(generation_of "${WORK}/chinook.mad")" == "${GEN_BEFORE_EXPORT}" ]]; then
	pass export-long-component-generation
else
	fail export-long-component-generation "an uncreatable destination changed the generation"
fi
if [[ ! -e "${WORK}/export-long" ]]; then
	pass export-long-component-no-directory
else
	fail export-long-component-no-directory "a refused export created the destination directory"
fi

# A render failure after a successful live refresh reports the committed
# generation rather than pretending the refresh failed too.  The exporter is
# made to fail at its own seam, after the refresh has committed.
if MAD_CLI_TEST_FAIL_EXPORT=1 "${MAD}" export "${WORK}/chinook.mad" --format csv \
	--out "${WORK}/render-failure.csv" --json >"${WORK}/last.out" 2>"${WORK}/last.err"; then
	fail export-render-failure "the injected render failure succeeded"
	status=0
else
	status=$?
fi
if [[ "${status}" -eq 5 ]]; then
	pass export-render-failure
else
	fail export-render-failure "exit ${status}, expected 5"
fi
contains export-render-failure-code "${WORK}/last.out" '"code":"E_OUTPUT"'
contains export-render-failure-generation "${WORK}/last.out" '"committedGeneration"'
if [[ ! -e "${WORK}/render-failure.csv" ]]; then
	pass export-render-failure-no-file
else
	fail export-render-failure-no-file "the failed export wrote a file"
fi

# A failed export to an existing destination leaves its bytes and any sibling
# files untouched, and removes the staging file it created.
printf 'previous export bytes\n' >"${WORK}/render-existing.csv"
if MAD_CLI_TEST_FAIL_EXPORT=1 "${MAD}" export "${WORK}/chinook.mad" --format csv \
	--out "${WORK}/render-existing.csv" --json >"${WORK}/last.out" 2>"${WORK}/last.err"; then
	fail export-render-existing "the injected render failure succeeded"
else
	status=$?
fi
if [[ "${status}" -eq 5 ]] && [[ "$(cat "${WORK}/render-existing.csv")" == "previous export bytes" ]]; then
	pass export-render-existing-preserved
else
	fail export-render-existing-preserved "existing destination changed or wrong exit ${status}"
fi
if [[ -z "$(find "${WORK}" -maxdepth 1 -name '.mad-export-*' -print -quit)" ]]; then
	pass export-render-existing-no-staging
else
	fail export-render-existing-no-staging "a staging file was left behind"
fi

# A successful export to an existing destination replaces it atomically and
# leaves no staging file behind.
printf 'destination to replace\n' >"${WORK}/overwrite.csv"
run export-overwrite 0 export "${WORK}/chinook.mad" --format csv --out "${WORK}/overwrite.csv" --json
if [[ -s "${WORK}/overwrite.csv" ]] && ! grep -q 'destination to replace' "${WORK}/overwrite.csv"; then
	pass export-overwrite-replaced
else
	fail export-overwrite-replaced "the destination was not replaced"
fi
if [[ -z "$(find "${WORK}" -maxdepth 1 -name '.mad-export-*' -print -quit)" ]]; then
	pass export-overwrite-no-staging
else
	fail export-overwrite-no-staging "a staging file was left behind"
fi

# A symbolic link to the document is the document: writing through either
# spelling must be refused before anything is replaced.
LINK_TARGET_HASH="$(hash_of "${WORK}/chinook.mad")"
if ln -s "${WORK}/chinook.mad" "${WORK}/chinook-link.mad" 2>/dev/null && [[ -L "${WORK}/chinook-link.mad" ]]; then
	run export-symlink-input-1 1 export "${WORK}/chinook-link.mad" --format csv --out "${WORK}/chinook.mad" --json
	contains export-symlink-input-code-1 "${WORK}/last.out" '"code":"E_USAGE"'
	run export-symlink-input-2 1 export "${WORK}/chinook.mad" --format csv --cached --out "${WORK}/chinook-link.mad" --json
	contains export-symlink-input-code-2 "${WORK}/last.out" '"code":"E_USAGE"'
	run export-symlink-input-3 1 result "${WORK}/chinook.mad" --limit 1 --out "${WORK}/chinook-link.mad" --json
	contains export-symlink-input-code-3 "${WORK}/last.out" '"code":"E_USAGE"'
	if [[ "$(hash_of "${WORK}/chinook.mad")" == "${LINK_TARGET_HASH}" && -L "${WORK}/chinook-link.mad" ]]; then
		pass export-symlink-preserves-document
	else
		fail export-symlink-preserves-document "a symlink alias overwrote the document or its link"
	fi
else
	printf 'skip symlink alias creation is unavailable\n'
fi

# --- Transport capability refusals ----------------------------------------
# These happen before the driver opens a socket, so they are real tests on a
# host with no database servers.
mkdir -p "${WORK}/transport"
cat > "${WORK}/transport/refusal.madql" <<'EOF'
SELECT t.id AS id
FROM db."t" AS t;
EOF
transport_refusal() {
	local name="$1" driver="$2" host="$3" port="$4" code="$5"
	cat > "${WORK}/transport/${name}.json" <<EOF
{"db":{"driver":"${driver}","host":"${host}","port":${port},"database":"x","transport":"verify-full"}}
EOF
	local fingerprint
	fingerprint="$("${MAD}" sources show db --bindings "${WORK}/transport/${name}.json" --json 2>/dev/null \
		| sed -n 's/.*"fingerprint":"\([^"]*\)".*/\1/p' | head -1)"
	if [[ -z "${fingerprint}" ]]; then
		fail "${name}" "no endpoint fingerprint"
		return
	fi
	if printf '{"user":"synthetic","password":"synthetic"}' | \
		"${MAD}" run "${WORK}/transport/refusal.madql" --bindings "${WORK}/transport/${name}.json" \
			--credentials-stdin --expect-endpoint "${fingerprint}" --json \
			>"${WORK}/transport/${name}.out" 2>"${WORK}/transport/${name}.err"; then
		fail "${name}" "the unsupported policy was accepted"
	elif [[ "$?" -eq 6 ]] && grep -q "\"code\":\"${code}\"" "${WORK}/transport/${name}.out"; then
		pass "${name}"
	else
		fail "${name}" "expected exit 6 and ${code}" "$(head -c 300 "${WORK}/transport/${name}.out")"
	fi
}
transport_refusal sqlserver-verify-full sqlserver 192.0.2.1 1433 E_UNSUPPORTED
transport_refusal mysql-loopback-verify-full mysql 127.0.0.1 3306 E_UNSUPPORTED

# --- Localization ----------------------------------------------------------

run help-de 0 help --locale de
contains help-de-text "${WORK}/last.out" "Beisp"
run help-refresh-de 0 help refresh --locale de
contains help-refresh-de-transport "${WORK}/last.out" "TLS-Richtlinie"

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]
