#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-credential-offline-tests.sh -- SQLite, service-map and one-use
#  credentials with no session bus.  Runs against either a libsecret build
#  (expected reason no_session_bus) or a build compiled without libsecret
#  (expected reason libsecret_absent).  It never starts a desktop keyring.
#
#  Usage:
#    CLI/Tests/run-credential-offline-tests.sh PATH/TO/mad EXPECTED_REASON
#    Expected reason: no_session_bus | libsecret_absent

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MAD="${1:-${MAD_BIN:-}}"
EXPECTED="${2:-}"
if [[ -z "${MAD}" || ! -x "${MAD}" ]]; then
	echo "ERROR: pass the built mad binary." >&2
	exit 2
fi
if [[ "${EXPECTED}" != "no_session_bus" && "${EXPECTED}" != "libsecret_absent" ]]; then
	echo "ERROR: expected reason must be no_session_bus or libsecret_absent." >&2
	exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
	echo "skip: python3 is not installed" >&2
	exit 3
fi

umask 077
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-credential-offline.XXXXXX")"
export HOME="${WORK}/home"
export XDG_DATA_HOME="${WORK}/data"
export XDG_CONFIG_HOME="${WORK}/config"
export XDG_CACHE_HOME="${WORK}/cache"
export XDG_RUNTIME_DIR="${WORK}/runtime"
export TMPDIR="${WORK}/tmp"
export MAD_CONFIG_HOME="${WORK}/mad-config"
mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_CONFIG_HOME}" "${XDG_CACHE_HOME}" \
	"${XDG_RUNTIME_DIR}" "${TMPDIR}" "${MAD_CONFIG_HOME}" "${WORK}/logs" "${WORK}/artifacts"
chmod 700 "${HOME}" "${XDG_RUNTIME_DIR}" "${MAD_CONFIG_HOME}"
if [[ -f "${REPO_ROOT}/CLI/Resources/Messages.json" ]]; then
	export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"
fi
cleanup() {
	trap - EXIT INT TERM
	if [[ -n "${WORK:-}" && -d "${WORK}" ]]; then
		rm -rf "${WORK}"
	fi
}
trap cleanup EXIT INT TERM

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }

safe_summary() {
	python3 -I - "$1" <<'PY' 2>/dev/null || printf '(unreadable output)'
import json, sys
try:
	d = json.load(open(sys.argv[1]))
except Exception:
	print('(non-JSON output)')
	raise SystemExit
if not isinstance(d, dict):
	print('(non-object output)')
	raise SystemExit
parts = []
if 'ok' in d:
	parts.append('ok=' + ('true' if d['ok'] else 'false'))
e = d.get('error')
if isinstance(e, dict):
	parts.append('code=' + str(e.get('code')))
	if e.get('reason') is not None:
		parts.append('reason=' + str(e.get('reason')))
p = d.get('provider')
if isinstance(p, dict):
	parts.append('provider=' + str(p.get('name')) + ' available=' + ('true' if p.get('available') else 'false'))
	if p.get('reason'):
		parts.append('provider_reason=' + str(p.get('reason')))
print(' '.join(parts))
PY
}

py_assert() {
	local name="$1" file="$2" expr="$3"
	shift 3
	if python3 -I - "$file" "$expr" "$@" <<'PY' 2>/dev/null
import json, re, sys
try:
	d = json.load(open(sys.argv[1]))
except Exception:
	sys.exit(1)
args = sys.argv[3:]
scope = {"__builtins__": __builtins__, "d": d, "args": args, "re": re}
if not eval(sys.argv[2], scope):
	sys.exit(1)
PY
	then pass "$name"; else fail "$name" "$(safe_summary "$file")"; fi
}

run_cmd() {
	local name="$1" expected="$2"
	shift 2
	local out="${WORK}/logs/${name}.out" err="${WORK}/logs/${name}.err"
	"$@" >"${out}" 2>"${err}"
	local rc=$?
	LAST_OUT="${out}"
	if [[ "${rc}" -eq "${expected}" ]]; then
		pass "${name}"
		return 0
	fi
	fail "${name}" "exit ${rc}, expected ${expected} ($(safe_summary "${out}"))"
	return 1
}

run_stdin() {
	local name="$1" expected="$2" input="$3"
	shift 3
	local out="${WORK}/logs/${name}.out" err="${WORK}/logs/${name}.err"
	printf '%s' "${input}" | "$@" >"${out}" 2>"${err}"
	local rc=$?
	LAST_OUT="${out}"
	if [[ "${rc}" -eq "${expected}" ]]; then pass "${name}"; return 0; fi
	fail "${name}" "exit ${rc}, expected ${expected} ($(safe_summary "${out}"))"
	return 1
}

unbus() {
	env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID "$@"
}

random_hex() {
	python3 -I -c 'import secrets; print(secrets.token_hex(16))'
}

cat >"${WORK}/assert_no_secret.py" <<'PY'
import os, sys
secret = sys.stdin.read().strip()
if not secret:
	sys.exit(2)
for root in sys.argv[1:]:
	if os.path.isfile(root):
		files = [root]
	elif os.path.isdir(root):
		files = []
		for directory, _, names in os.walk(root):
			for name in names:
				files.append(os.path.join(directory, name))
	else:
		files = []
	for path in files:
		try:
			with open(path, "rb") as handle:
				if secret.encode() in handle.read():
					print(path)
					sys.exit(1)
		except OSError:
			continue
sys.exit(0)
PY
cat >"${WORK}/provision_map.py" <<'PY'
import json, os, sys
map_path, receipt_path, secrets_dir = sys.argv[1:4]
password = sys.stdin.read().strip()
m = json.load(open(map_path))
r = json.load(open(receipt_path))
for p in m["profiles"]:
	p["enabled"] = True
json.dump(m, open(map_path, "w"), indent="\t")
for entry in r["profiles"]:
	version = next(p["versionId"] for p in m["profiles"] if p["id"] == entry["profile"])
	envelope = {
		"version": 1,
		"profileId": entry["profile"],
		"versionId": version,
		"endpointSha256": entry["fingerprint"],
		"user": "synthetic_offline",
		"password": password,
	}
	path = os.path.join(secrets_dir, entry["secretRef"])
	with open(path, "w") as handle:
		json.dump(envelope, handle)
	os.chmod(path, 0o600)
PY

# --- Provider availability without a session bus ---------------------------

run_cmd status 0 unbus "${MAD}" credentials status --json
if [[ "${EXPECTED}" == "libsecret_absent" ]]; then
	EXPECTED_PROVIDER="unavailable"
else
	EXPECTED_PROVIDER="libsecret"
fi
py_assert status-reason "${LAST_OUT}" \
	'd["ok"] and d["provider"]["name"] == args[0] and d["provider"]["available"] is False and d["provider"].get("reason") == args[1]' \
	"${EXPECTED_PROVIDER}" "${EXPECTED}"
run_cmd doctor 0 unbus "${MAD}" doctor --json
py_assert doctor-reason "${LAST_OUT}" \
	'any(c.get("id") == "credentials" and c.get("status") == "warn" and args[0] in str(c.get("detail")) for c in d["checks"])' \
	"${EXPECTED}"
run_cmd capabilities 0 unbus "${MAD}" capabilities --json
py_assert capabilities-reason "${LAST_OUT}" \
	'any(p.get("name") == args[0] and p.get("available") is False and p.get("reason") == args[1] for p in d["credentialProviders"])' \
	"${EXPECTED_PROVIDER}" "${EXPECTED}"

# A binding file with no password-bearing source needs no credential store.
cat >"${WORK}/sqlite-bindings.json" <<'JSON'
{"db":{"driver":"sqlite3","file":"billing.sqlite3"}}
JSON
run_cmd check-no-credentials 0 unbus "${MAD}" credentials check \
	--bindings "${WORK}/sqlite-bindings.json" --json
py_assert check-no-credentials-ok "${LAST_OUT}" 'd["ok"] is True and d["sources"] == []'
run_cmd list-no-credentials 0 unbus "${MAD}" credentials list \
	--bindings "${WORK}/sqlite-bindings.json" --json
py_assert list-no-credentials-ok "${LAST_OUT}" 'd["ok"] is True and d["sources"] == []'

# --- SQLite and offline output ---------------------------------------------

run_cmd demo 0 unbus "${MAD}" demo --out "${WORK}/offline-demo" --json
py_assert demo-ok "${LAST_OUT}" 'd["ok"] is True'
run_cmd demo-run 0 unbus "${MAD}" run "${WORK}/offline-demo/balance.madql" \
	--bindings "${WORK}/offline-demo/sources.json" --json
py_assert demo-rows "${LAST_OUT}" 'd["rowCount"] == 3'
run_cmd demo-csv 0 unbus "${MAD}" run "${WORK}/offline-demo/balance.madql" \
	--bindings "${WORK}/offline-demo/sources.json" --format csv \
	--out "${WORK}/artifacts/offline-rows.csv"
if [[ -s "${WORK}/artifacts/offline-rows.csv" ]] && grep -q 'invoice_id,total,amount' "${WORK}/artifacts/offline-rows.csv"; then
	pass demo-csv-output
else
	fail demo-csv-output "CSV output missing"
fi

# --- Hosted TMPDIR-only environment ---------------------------------------

# The hosted Secret Service environment exports an isolated TMPDIR with TMP and
# TEMP unset, while GNUstep's NSTemporaryDirectory() ignores TMPDIR on Linux.
# The executor workspace must still be created under the TMPDIR location policy
# root that private storage validates.
TMPDIR_ONLY="${WORK}/tmpdir-only"
mkdir -p "${TMPDIR_ONLY}"
chmod 700 "${TMPDIR_ONLY}"
run_cmd demo-run-tmpdir-only 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID \
	-u TMP -u TEMP TMPDIR="${TMPDIR_ONLY}" MAD_CONFIG_HOME="${MAD_CONFIG_HOME}" \
	"${MAD}" run "${WORK}/offline-demo/balance.madql" --bindings "${WORK}/offline-demo/sources.json" --json
py_assert demo-run-tmpdir-only-rows "${LAST_OUT}" 'd["rowCount"] == 3'

# --- Service map -----------------------------------------------------------

MAP_BIND="${WORK}/bindings.json"
MAP="${WORK}/artifacts/map.json"
SECRETS="${WORK}/secrets"
SECRET="$(random_hex)"
cat >"${MAP_BIND}" <<'JSON'
{"offline":{"driver":"mysql","host":"127.0.0.1","port":1,"database":"synthetic_probe","transport":"prefer"}}
JSON
mkdir -p "${SECRETS}"
chmod 700 "${SECRETS}"
run_cmd map-template 0 unbus "${MAD}" credentials template \
	--bindings "${MAP_BIND}" --out "${MAP}" --json
py_assert map-template-ok "${LAST_OUT}" 'd["ok"] is True'
printf '%s' "${SECRET}" | python3 -I "${WORK}/provision_map.py" \
	"${MAP}" "${LAST_OUT}" "${SECRETS}"
if [[ $? -eq 0 ]]; then pass map-provision; else fail map-provision "provisioning failed"; fi
run_cmd map-check 0 unbus "${MAD}" credentials check --bindings "${MAP_BIND}" \
	--credential-map "${MAP}" --credential-dir "${SECRETS}" --json
py_assert map-check-bound "${LAST_OUT}" \
	'd["ok"] and d["sources"][0]["status"] == "bound" and d["sources"][0]["secretState"] == "present"'
run_cmd map-list 0 unbus "${MAD}" credentials list --bindings "${MAP_BIND}" \
	--credential-map "${MAP}" --credential-dir "${SECRETS}" --json
py_assert map-list-bound "${LAST_OUT}" 'd["ok"] and d["sources"][0]["status"] == "bound"'

# --- One-use input ---------------------------------------------------------

cat >"${WORK}/probe.madql" <<'EOF'
SELECT t.id AS id
FROM db."t" AS t;
EOF
cat >"${MAP_BIND}" <<'JSON'
{"db":{"driver":"mysql","host":"127.0.0.1","port":1,"database":"synthetic_probe","transport":"prefer"}}
JSON
FPR="$(unbus "${MAD}" sources show db --bindings "${MAP_BIND}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
if [[ -n "${FPR}" ]]; then pass oneuse-fingerprint; else fail oneuse-fingerprint "empty"; fi
run_stdin oneuse-pin-mismatch 4 \
	"{\"user\":\"synthetic\",\"password\":\"${SECRET}\"}" \
	unbus "${MAD}" run "${WORK}/probe.madql" --bindings "${MAP_BIND}" \
	--credentials-stdin --expect-endpoint 0000000000000000000000000000000000000000000000000000000000000000 --json
py_assert oneuse-pin-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
run_stdin oneuse-connect 4 \
	"{\"user\":\"synthetic\",\"password\":\"${SECRET}\"}" \
	unbus "${MAD}" run "${WORK}/probe.madql" --bindings "${MAP_BIND}" \
	--credentials-stdin --expect-endpoint "${FPR}" --timeout-ms 3000 --json
py_assert oneuse-connect-code "${LAST_OUT}" 'd["ok"] is False and d["error"]["code"] != "E_CREDENTIAL"'

if printf '%s' "${SECRET}" | python3 -I "${WORK}/assert_no_secret.py" \
	"${WORK}/logs" "${WORK}/artifacts/map.json" "${WORK}/artifacts/offline-rows.csv" \
	"${MAD_CONFIG_HOME}" "${WORK}/tmp" >/dev/null 2>&1; then
	pass no-secret-leak
else
	fail no-secret-leak "a synthetic secret appeared in an output or artifact"
fi
if [[ ! -d "${XDG_DATA_HOME}/keyrings" ]]; then
	pass no-keyring-created
else
	fail no-keyring-created "a keyring directory was created without a session bus"
fi

echo
echo "MADOFFLINE ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
