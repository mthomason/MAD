#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-secret-service-tests.sh -- the Linux desktop credential adapter.
#
#  Runs inside a private D-Bus session with a disposable gnome-keyring
#  collection.  It proves add/list/check across processes, metadata redaction,
#  the exact stored bytes through a protected read (rotate), revision
#  conflicts, disable/enable, remove and delete, endpoint and document
#  bindings, changed endpoints, ambiguity, a locked collection, persistence
#  across a keyring restart, unrelated-item survival, and cleanup.  It never
#  touches the user's real keyring: HOME, XDG paths and MAD_CONFIG_HOME are
#  private temporary directories.
#
#  The real-provider section also suspends the disposable gnome-keyring daemon
#  (SIGSTOP) to exercise the provider's bounded deadline for check/rotate/store/
#  delete against an unresponsive real service, then resumes and verifies the
#  daemon is responsive and store state is unchanged.  The fake-service scenarios are
#  labelled "simulated": they drive the real libsecret/GIO error path against a
#  test-owned D-Bus service rather than gnome-keyring.  Real gnome-keyring
#  denial and user-prompt cancellation remain unverified in a headless test.
#
#  Optional live check (real protected lookup through --store user):
#    MAD_SECRET_SERVICE_LIVE_HOST     MySQL host reachable from this process
#    MAD_SECRET_SERVICE_LIVE_PORT     default 3306
#    MAD_SECRET_SERVICE_LIVE_DATABASE default secret_probe
#    MAD_SECRET_SERVICE_LIVE_USER     default root
#    MAD_SECRET_SERVICE_LIVE_PASSWORD password for that synthetic test account
#    MAD_SECRET_SERVICE_LIVE_TABLE    default probe (expects one row, id=1)
#
#  Usage:  dbus-run-session -- CLI/Tests/run-secret-service-tests.sh PATH/TO/mad

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MAD="${1:-${MAD_BIN:-}}"
if [[ -z "${MAD}" || ! -x "${MAD}" ]]; then
	echo "ERROR: pass the built mad binary." >&2
	exit 2
fi
for tool in gnome-keyring-daemon python3; do
	if ! command -v "${tool}" >/dev/null 2>&1; then
		echo "skip: ${tool} is not installed" >&2
		exit 3
	fi
done
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
	echo "ERROR: run under dbus-run-session." >&2
	exit 2
fi

umask 077
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-secret-service.XXXXXX")"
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
cat >"${WORK}/assert_no_secret.py" <<'PY'
import os, sys
secret = sys.stdin.read().strip()
if not secret:
	sys.exit(2)
found = None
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
					found = path
					break
		except OSError:
			continue
	if found:
		break
if found:
	print(found)
	sys.exit(1)
sys.exit(0)
PY
cat >"${WORK}/provision_offline_map.py" <<'PY'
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
if [[ -f "${REPO_ROOT}/CLI/Resources/Messages.json" ]]; then
	export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"
fi

PASS=0
FAIL=0
SKIP=0
KEYRING_PID=""
SUSPENDED_KEYRING_PID=""
HELPER_PID=""
HELPER=""
HELPER_READY="${WORK}/helper-ready"
LAST_OUT=""
LAST_ERR=""

pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }
skip() { SKIP=$((SKIP + 1)); printf 'skip %s: %s\n' "$1" "${2:-}"; }

safe_summary() { # <json-out-file>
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
s = d.get('sources')
if isinstance(s, list) and s and isinstance(s[0], dict):
	parts.append('status=' + str(s[0].get('status')))
	if s[0].get('reason') is not None:
		parts.append('source_reason=' + str(s[0].get('reason')))
print(' '.join(parts))
PY
}

py_assert() { # <name> <json-file> <python-expression-with-d-and-args> [args...]
	local name="$1" file="$2" expr="$3"
	shift 3
	if python3 -I - "$file" "$expr" "$@" <<'PY' 2>/dev/null
import json, re, sys
try:
	d = json.load(open(sys.argv[1]))
except Exception:
	sys.exit(1)
args = sys.argv[3:]
scope = {
	"__builtins__": __builtins__,
	"d": d, "args": args, "re": re,
}
if not eval(sys.argv[2], scope):
	sys.exit(1)
PY
	then pass "$name"; else fail "$name" "$(safe_summary "$file")"; fi
}

run_cmd() { # <name> <expected-status> <command...>
	local name="$1" expected="$2"
	shift 2
	local out="${WORK}/logs/${name}.out" err="${WORK}/logs/${name}.err"
	"$@" >"${out}" 2>"${err}"
	local rc=$?
	LAST_OUT="${out}"
	LAST_ERR="${err}"
	if [[ "${rc}" -eq "${expected}" ]]; then
		pass "${name}"
		return 0
	fi
	fail "${name}" "exit ${rc}, expected ${expected} ($(safe_summary "${out}"))"
	return 1
}

run_stdin() { # <name> <expected-status> <input> <command...>
	local name="$1" expected="$2" input="$3"
	shift 3
	local out="${WORK}/logs/${name}.out" err="${WORK}/logs/${name}.err"
	printf '%s' "${input}" | "$@" >"${out}" 2>"${err}"
	local rc=$?
	LAST_OUT="${out}"
	LAST_ERR="${err}"
	if [[ "${rc}" -eq "${expected}" ]]; then
		pass "${name}"
		return 0
	fi
	fail "${name}" "exit ${rc}, expected ${expected} ($(safe_summary "${out}"))"
	return 1
}

random_hex() {
	python3 -I -c 'import secrets; print(secrets.token_hex(16))'
}

canonical_path() {
	python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

keyring_pids() {
	python3 -I - <<'PY'
import os
pids = []
for name in os.listdir('/proc'):
	if not name.isdigit():
		continue
	try:
		exe = os.readlink(os.path.join('/proc', name, 'exe'))
	except OSError:
		continue
	if os.path.basename(exe) == 'gnome-keyring-daemon':
		pids.append(name)
print('\n'.join(sorted(pids, key=int)))
PY
}

bus_owner_pid() {
	dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
		org.freedesktop.DBus.GetConnectionUnixProcessID string:org.freedesktop.secrets 2>/dev/null \
		| awk '/uint32/{print $2}'
}

wait_for_secret_owner() { # <expected-pid-or-empty>
	local expected="${1:-}"
	local owner=""
	for _ in $(seq 1 100); do
		owner="$(bus_owner_pid)"
		if [[ -n "${owner}" && ( -z "${expected}" || "${owner}" == "${expected}" ) ]]; then
			printf '%s' "${owner}"
			return 0
		fi
		sleep 0.05
	done
	return 1
}

terminate_keyring_pid() { # <pid>
	local pid="$1"
	kill -CONT "${pid}" 2>/dev/null || true
	kill "${pid}" 2>/dev/null || true
	for _ in $(seq 1 100); do
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.05
	done
	if kill -0 "${pid}" 2>/dev/null; then
		kill -9 "${pid}" 2>/dev/null || true
	fi
	wait "${pid}" 2>/dev/null || true
}

start_keyring() { # <keyring-password>
	local password="$1"
	printf '%s' "${password}" | gnome-keyring-daemon --unlock --foreground --components=secrets \
		>"${WORK}/logs/keyring.out" 2>"${WORK}/logs/keyring.err" &
	KEYRING_PID=$!
	local owner
	if ! owner="$(wait_for_secret_owner "${KEYRING_PID}")"; then
		local failed_pid="${KEYRING_PID}"
		KEYRING_PID=""
		terminate_keyring_pid "${failed_pid}"
		return 1
	fi
	local exe
	exe="$(readlink "/proc/${KEYRING_PID}/exe" 2>/dev/null || true)"
	if [[ "${exe##*/}" != "gnome-keyring-daemon" ]]; then
		local failed_pid="${KEYRING_PID}"
		KEYRING_PID=""
		terminate_keyring_pid "${failed_pid}"
		return 1
	fi
	return 0
}

resume_suspended_keyring() {
	if [[ -z "${SUSPENDED_KEYRING_PID:-}" ]]; then
		return 0
	fi
	local pid="${SUSPENDED_KEYRING_PID}"
	SUSPENDED_KEYRING_PID=""
	if kill -CONT "${pid}" 2>/dev/null; then
		return 0
	fi
	if kill -0 "${pid}" 2>/dev/null; then
		return 1
	fi
	return 0
}

stop_keyring() {
	if [[ -n "${KEYRING_PID:-}" ]]; then
		local pid="${KEYRING_PID}"
		KEYRING_PID=""
		kill -CONT "${pid}" 2>/dev/null || true
		local exe
		exe="$(readlink "/proc/${pid}/exe" 2>/dev/null || true)"
		if [[ "${exe##*/}" == "gnome-keyring-daemon" ]]; then
			terminate_keyring_pid "${pid}"
		else
			wait "${pid}" 2>/dev/null || true
		fi
	fi
}

stop_helper_service() {
	if [[ -n "${HELPER_PID:-}" ]]; then
		local pid="${HELPER_PID}"
		HELPER_PID=""
		local exe
		exe="$(readlink "/proc/${pid}/exe" 2>/dev/null || true)"
		if [[ "${exe##*/}" == "helper" ]]; then
			kill "${pid}" 2>/dev/null || true
			for _ in $(seq 1 100); do
				kill -0 "${pid}" 2>/dev/null || break
				sleep 0.05
			done
			if kill -0 "${pid}" 2>/dev/null; then
				kill -9 "${pid}" 2>/dev/null || true
			fi
		fi
		wait "${pid}" 2>/dev/null || true
	fi
}

start_fake_service() { # <deny|timeout|cancel>
	local mode="$1"
	stop_helper_service
	: >"${HELPER_READY}"
	"${HELPER}" fake-service --mode "${mode}" \
		>"${HELPER_READY}" 2>"${WORK}/logs/fake-${mode}.err" &
	HELPER_PID=$!
	for _ in $(seq 1 100); do
		if grep -q '^READY$' "${HELPER_READY}" 2>/dev/null; then
			local owner
			if owner="$(wait_for_secret_owner "${HELPER_PID}")"; then
				return 0
			fi
			break
		fi
		if ! kill -0 "${HELPER_PID}" 2>/dev/null; then
			HELPER_PID=""
			return 1
		fi
		sleep 0.05
	done
	stop_helper_service
	return 1
}

cleanup() {
	trap - EXIT INT TERM
	resume_suspended_keyring || true
	stop_helper_service
	stop_keyring
	if [[ -n "${WORK:-}" && -d "${WORK}" ]]; then
		rm -rf "${WORK}"
	fi
}
trap cleanup EXIT INT TERM

assert_no_secret() { # <name> <secret> <path...>
	local name="$1" secret="$2"
	shift 2
	local found=""
	if found="$(printf '%s' "${secret}" | python3 -I "${WORK}/assert_no_secret.py" "$@" 2>/dev/null)"; then
		pass "${name}"
	else
		fail "${name}" "synthetic string appeared in an output or artifact${found:+ (${found})}"
	fi
}

write_probe_program() { # <file> <source-name>
	cat >"$1" <<EOF
SELECT t.id AS id
FROM $2."t" AS t;
EOF
}

write_bindings() { # <file> <name> <host> <port> <database> [transport]
	cat >"$1" <<JSON
{"$2":{"driver":"mysql","host":"$3","port":$4,"database":"$5","transport":"${6:-verify-full}"}}
JSON
}

# --- Helper compilation ----------------------------------------------------

HELPER_SRC="${SCRIPT_DIR}/SecretServiceTestHelper.c"
HELPER="${WORK}/helper"
if command -v clang >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1 \
	&& pkg-config --exists libsecret-1 gio-2.0; then
	if clang -std=gnu11 -Wall -Wextra -o "${HELPER}" "${HELPER_SRC}" \
		$(pkg-config --cflags --libs libsecret-1 gio-2.0) \
		>"${WORK}/logs/helper-build.log" 2>&1; then
		pass helper-build
	else
		fail helper-build "$(head -5 "${WORK}/logs/helper-build.log" 2>/dev/null)"
		HELPER=""
	fi
else
	skip helper-build "clang, pkg-config or libsecret-1 development files absent"
	HELPER=""
fi

# --- Disposable environment -------------------------------------------------

BASELINE_KEYRING_PIDS="$(keyring_pids)"
if [[ -z "$(bus_owner_pid)" ]]; then pass test-bus-clean; else fail test-bus-clean "a Secret Service already owned the private bus"; fi
if [[ "${HOME}" == "${WORK}/home" && "${XDG_RUNTIME_DIR}" == "${WORK}/runtime" ]]; then
	pass isolated-home-xdg
else
	fail isolated-home-xdg "environment not isolated"
fi

# --- Without a session bus --------------------------------------------------

unbus() {
	env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID "$@"
}

run_cmd nobus-status 0 unbus "${MAD}" credentials status --json
py_assert nobus-status-reason "${LAST_OUT}" 'd["ok"] and d["provider"]["name"] == "libsecret" and d["provider"]["available"] is False and d["provider"].get("reason") == "no_session_bus"'
run_cmd nobus-doctor 0 unbus "${MAD}" doctor --json
py_assert nobus-doctor-reason "${LAST_OUT}" 'any(c.get("id") == "credentials" and c.get("status") == "warn" and "no_session_bus" in str(c.get("detail")) for c in d["checks"])'
run_cmd nobus-capabilities 0 unbus "${MAD}" capabilities --json
py_assert nobus-capabilities-reason "${LAST_OUT}" 'any(p.get("name") == "libsecret" and p.get("available") is False and p.get("reason") == "no_session_bus" for p in d["credentialProviders"])'

OFFLINE_CONFIG="${WORK}/offline-config"
mkdir -p "${OFFLINE_CONFIG}"

run_cmd nobus-demo 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" demo --out "${WORK}/offline-demo" --json
py_assert nobus-demo-ok "${LAST_OUT}" 'd["ok"] is True'
run_cmd nobus-demo-run 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" run "${WORK}/offline-demo/balance.madql" --bindings "${WORK}/offline-demo/sources.json" --json
py_assert nobus-demo-rows "${LAST_OUT}" 'd["rowCount"] == 3'
run_cmd nobus-demo-csv 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" run "${WORK}/offline-demo/balance.madql" --bindings "${WORK}/offline-demo/sources.json" \
	--format csv --out "${WORK}/artifacts/offline-rows.csv"
if [[ -s "${WORK}/artifacts/offline-rows.csv" ]] && grep -q 'invoice_id,total,amount' "${WORK}/artifacts/offline-rows.csv"; then
	pass nobus-demo-csv-output
else
	fail nobus-demo-csv-output "CSV output missing"
fi

if [[ -f "${REPO_ROOT}/CLI/Fixtures/London.portable.mad" && -f "${REPO_ROOT}/MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset/chinook.sqlite3" ]]; then
	cp "${REPO_ROOT}/MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset/chinook.sqlite3" \
		"${WORK}/chinook.sqlite3"
	cp "${REPO_ROOT}/CLI/Fixtures/London.portable.mad" "${WORK}/offline-london.mad"
	run_cmd nobus-document-refresh 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
		"${MAD}" refresh "${WORK}/offline-london.mad" --json
	py_assert nobus-document-rows "${LAST_OUT}" 'd["ok"] is True and d["attempt"]["rowCount"] == 76'
	run_cmd nobus-document-export 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
		"${MAD}" export "${WORK}/offline-london.mad" --cached --format html --out "${WORK}/artifacts/offline-london.html" --json
	if [[ -s "${WORK}/artifacts/offline-london.html" ]]; then pass nobus-document-export-output; else fail nobus-document-export-output "HTML output missing"; fi
else
	skip nobus-document-refresh "fixture or sample database unavailable"
fi

# Service map without a bus: template, envelope provisioning, check/list.
OFFLINE_BIND="${WORK}/offline-bindings.json"
OFFLINE_MAP="${WORK}/artifacts/offline-map.json"
OFFLINE_SECRETS="${WORK}/offline-secrets"
OFFLINE_SECRET="$(random_hex)"
write_bindings "${OFFLINE_BIND}" offline 127.0.0.1 1 synthetic_probe prefer
mkdir -p "${OFFLINE_SECRETS}"
chmod 700 "${OFFLINE_SECRETS}"
run_cmd nobus-map-template 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" credentials template --bindings "${OFFLINE_BIND}" --out "${OFFLINE_MAP}" --json
py_assert nobus-map-template-ok "${LAST_OUT}" 'd["ok"] is True'
printf '%s' "${OFFLINE_SECRET}" | python3 -I "${WORK}/provision_offline_map.py" \
	"${OFFLINE_MAP}" "${LAST_OUT}" "${OFFLINE_SECRETS}"
if [[ $? -eq 0 ]]; then pass nobus-map-provision; else fail nobus-map-provision "provisioning failed"; fi
run_cmd nobus-map-check 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" credentials check --bindings "${OFFLINE_BIND}" --credential-map "${OFFLINE_MAP}" \
	--credential-dir "${OFFLINE_SECRETS}" --json
py_assert nobus-map-check-bound "${LAST_OUT}" 'd["ok"] and d["sources"][0]["status"] == "bound" and d["sources"][0]["secretState"] == "present"'
run_cmd nobus-map-list 0 env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" credentials list --bindings "${OFFLINE_BIND}" --credential-map "${OFFLINE_MAP}" \
	--credential-dir "${OFFLINE_SECRETS}" --json
py_assert nobus-map-list-bound "${LAST_OUT}" 'd["ok"] and d["sources"][0]["status"] == "bound"'

# One-use input without a bus: the endpoint pin is enforced, a valid pin
# resolves credentials and fails only at the synthetic unreachable connection.
cat >"${WORK}/probe.madql" <<'EOF'
SELECT t.id AS id
FROM db."t" AS t;
EOF
write_bindings "${OFFLINE_BIND}" db 127.0.0.1 1 synthetic_probe prefer
OFFLINE_FPR="$("${MAD}" sources show db --bindings "${OFFLINE_BIND}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
if [[ -n "${OFFLINE_FPR}" ]]; then pass nobus-oneuse-fingerprint; else fail nobus-oneuse-fingerprint "empty"; fi
run_stdin nobus-oneuse-pin-mismatch 4 \
	"{\"user\":\"synthetic\",\"password\":\"${OFFLINE_SECRET}\"}" \
	env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" run "${WORK}/probe.madql" --bindings "${OFFLINE_BIND}" --credentials-stdin \
	--expect-endpoint 0000000000000000000000000000000000000000000000000000000000000000 --json
py_assert nobus-oneuse-pin-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
run_stdin nobus-oneuse-connect-refused 4 \
	"{\"user\":\"synthetic\",\"password\":\"${OFFLINE_SECRET}\"}" \
	env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_STARTER_ADDRESS -u DBUS_STARTER_PID MAD_CONFIG_HOME="${OFFLINE_CONFIG}" \
	"${MAD}" run "${WORK}/probe.madql" --bindings "${OFFLINE_BIND}" --credentials-stdin \
	--expect-endpoint "${OFFLINE_FPR}" --timeout-ms 3000 --json
py_assert nobus-oneuse-connect-code "${LAST_OUT}" 'd["ok"] is False and d["error"]["code"] != "E_CREDENTIAL"'

assert_no_secret offline-no-secret-leak "${OFFLINE_SECRET}" \
	"${WORK}/logs" "${WORK}/artifacts/offline-map.json" "${WORK}/artifacts/offline-rows.csv" \
	"${WORK}/artifacts/offline-london.html" "${OFFLINE_CONFIG}" "${WORK}/tmp"
if [[ ! -d "${XDG_DATA_HOME}/keyrings" && "$(keyring_pids)" == "${BASELINE_KEYRING_PIDS}" ]]; then
	pass nobus-no-keyring-bootstrap
else
	fail nobus-no-keyring-bootstrap "a keyring was created or started without a session bus"
fi

# --- Provider absent on a live bus (must not auto-activate) -----------------

run_cmd absent-status 0 "${MAD}" credentials status --json
py_assert absent-status-provider "${LAST_OUT}" 'd["ok"] and d["provider"]["name"] == "libsecret" and d["provider"]["available"] is False and d["provider"].get("reason") == "provider_absent"'
run_cmd absent-doctor 0 "${MAD}" doctor --json
py_assert absent-doctor-detail "${LAST_OUT}" 'any(c.get("id") == "credentials" and c.get("status") == "warn" and "provider_absent" in str(c.get("detail")) for c in d["checks"])'
run_cmd absent-capabilities 0 "${MAD}" capabilities --json
py_assert absent-capabilities-provider "${LAST_OUT}" 'any(p.get("name") == "libsecret" and p.get("available") is False and p.get("reason") == "provider_absent" for p in d["credentialProviders"])'
if [[ -z "$(bus_owner_pid)" && ! -d "${XDG_DATA_HOME}/keyrings" && "$(keyring_pids)" == "${BASELINE_KEYRING_PIDS}" ]]; then
	pass absent-no-activation
else
	fail absent-no-activation "a normal status/doctor/capabilities probe started a keyring"
fi

# --- Real persistent Secret Service collection ------------------------------

KEYRING_PASSWORD="$(random_hex)"
if start_keyring "${KEYRING_PASSWORD}"; then pass keyring-start; else fail keyring-start "gnome-keyring did not start"; exit 1; fi
if [[ -s "${XDG_DATA_HOME}/keyrings/login.keyring" ]]; then pass keyring-persistent-file; else fail keyring-persistent-file "login.keyring missing"; fi
run_cmd keyring-status 0 "${MAD}" credentials status --json
py_assert keyring-status-available "${LAST_OUT}" 'd["ok"] and d["provider"]["name"] == "libsecret" and d["provider"]["available"] is True and "reason" not in d["provider"]'
run_cmd keyring-doctor 0 "${MAD}" doctor --json
py_assert keyring-doctor-ok "${LAST_OUT}" 'any(c.get("id") == "credentials" and c.get("status") == "ok" and "libsecret available" in str(c.get("detail")) for c in d["checks"])'
run_cmd keyring-capabilities 0 "${MAD}" capabilities --json
py_assert keyring-capabilities-available "${LAST_OUT}" 'any(p.get("name") == "libsecret" and p.get("available") is True for p in d["credentialProviders"])'

# --- Real lifecycle across distinct processes -------------------------------

SYNTH_USER="mad-synthetic-user"
SECRET_OLD="$(random_hex)"
SECRET_NEW="$(random_hex)"
SECRET_AMB="$(random_hex)"
SECRET_FAKE="$(random_hex)"
BIND="${WORK}/bindings.json"
BIND2="${WORK}/bindings2.json"
BIND_OTHER="${WORK}/bindings-other.json"
write_bindings "${BIND}" test 127.0.0.1 1 billing prefer
write_bindings "${BIND2}" test2 127.0.0.1 1 billing prefer
write_bindings "${BIND_OTHER}" other 127.0.0.1 2 billing prefer
write_probe_program "${WORK}/probe-test.madql" test
write_probe_program "${WORK}/probe-test2.madql" test2
write_probe_program "${WORK}/probe-amb.madql" amb
write_probe_program "${WORK}/probe-fake.madql" fake

run_cmd clean-status 0 "${MAD}" credentials status --json
py_assert clean-status-zero "${LAST_OUT}" 'd["store"]["profiles"] == 0 and d["store"]["bindings"] == 0 and d["provider"]["available"] is True'

FINGERPRINT="$("${MAD}" sources show test --bindings "${BIND}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys;print(json.load(sys.stdin)["fingerprint"])')"
if [[ -n "${FINGERPRINT}" ]]; then pass endpoint-fingerprint; else fail endpoint-fingerprint "empty"; fi

run_stdin add-wrong-pin 4 \
	"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_OLD}\"}" \
	"${MAD}" credentials add --bindings "${BIND}" --source test --credentials-stdin \
	--expect-endpoint 0000000000000000000000000000000000000000000000000000000000000000 \
	--label wrong-pin --json
py_assert add-wrong-pin-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
run_cmd add-wrong-pin-status 0 "${MAD}" credentials status --json
py_assert add-wrong-pin-nothing-created "${LAST_OUT}" 'd["store"]["profiles"] == 0 and d["store"]["bindings"] == 0'
if [[ -n "${HELPER}" ]]; then
	"${HELPER}" dump --attr mad_schema=1 >"${WORK}/logs/metadata-before-add.json" 2>"${WORK}/logs/metadata-before-add.err"
	py_assert add-wrong-pin-no-item "${WORK}/logs/metadata-before-add.json" 'len(d["items"]) == 0'
fi

PROFILE_LABEL="synthetic"
run_stdin add 0 \
	"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_OLD}\"}" \
	"${MAD}" credentials add --bindings "${BIND}" --source test --credentials-stdin \
	--expect-endpoint "${FINGERPRINT}" --label "${PROFILE_LABEL}" --json
PROFILE_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["profile"]["id"])' "${LAST_OUT}" 2>/dev/null)"
if [[ -n "${PROFILE_ID}" ]]; then pass add-profile-id; else fail add-profile-id "no profile id"; fi
run_cmd status-after-add 0 "${MAD}" credentials status --json
py_assert status-after-add-counts "${LAST_OUT}" 'd["store"]["profiles"] == 1 and d["store"]["bindings"] == 1'

run_cmd list-second-process 0 "${MAD}" credentials list --bindings "${BIND}" --json
py_assert list-second-process-bound "${LAST_OUT}" 'd["sources"][0]["status"] == "bound" and d["sources"][0]["secretState"] == "present"'
run_cmd check-second-process 0 "${MAD}" credentials check --bindings "${BIND}" --json
py_assert check-second-process-bound "${LAST_OUT}" 'd["ok"] and d["sources"][0]["status"] == "bound"'

if [[ -n "${HELPER}" ]]; then
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-add.json" 2>"${WORK}/logs/metadata-add.err"
	py_assert metadata-one-item "${WORK}/logs/metadata-add.json" 'len(d["items"]) == 1'
	py_assert metadata-generic-label "${WORK}/logs/metadata-add.json" 'd["items"][0]["label"] == "MAD credential"'
	py_assert metadata-allowed-attributes "${WORK}/logs/metadata-add.json" \
		'set(d["items"][0]["attributes"].keys()) <= {"mad_profile","mad_version","mad_schema","xdg:schema"} and d["items"][0]["attributes"]["mad_profile"] == args[0] and re.fullmatch(r"[0-9a-f-]{36}", d["items"][0]["attributes"]["mad_version"]) is not None and d["items"][0]["attributes"]["mad_schema"] == "1" and d["items"][0]["attributes"].get("xdg:schema", "com.everydayapps.mad.credential") == "com.everydayapps.mad.credential"' \
		"${PROFILE_ID}"
	assert_no_secret metadata-secret-absent "${SECRET_OLD}" "${WORK}/logs/metadata-add.json"
	assert_no_secret metadata-user-absent "${SYNTH_USER}" "${WORK}/logs/metadata-add.json"
	assert_no_secret metadata-host-absent "127.0.0.1" "${WORK}/logs/metadata-add.json"
	OLD_VERSION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["items"][0]["attributes"]["mad_version"])' "${WORK}/logs/metadata-add.json")"
else
	OLD_VERSION=""
fi

UNRELATED_ID="$(random_hex)"
if [[ -n "${HELPER}" ]]; then
	"${HELPER}" create-item --attr "test_marker=${UNRELATED_ID}" --label "MAD test unrelated" \
		>"${WORK}/logs/unrelated-create.out" 2>"${WORK}/logs/unrelated-create.err"
	if [[ $? -eq 0 ]]; then pass unrelated-item-created; else fail unrelated-item-created "$(cat "${WORK}/logs/unrelated-create.err")"; fi
	"${HELPER}" dump --attr "test_marker=${UNRELATED_ID}" >"${WORK}/logs/unrelated-before.json"
	py_assert unrelated-item-visible "${WORK}/logs/unrelated-before.json" 'len(d["items"]) == 1'
else
	skip unrelated-item-created "helper unavailable"
fi

run_cmd link-second-binding 0 "${MAD}" credentials link --bindings "${BIND2}" --source test2 \
	--profile "${PROFILE_LABEL}" --json
py_assert link-second-binding-ok "${LAST_OUT}" 'd["ok"] is True and d["profile"]["label"] == args[0]' "${PROFILE_LABEL}"
run_cmd list-second-binding 0 "${MAD}" credentials list --bindings "${BIND2}" --json
py_assert list-second-binding-bound "${LAST_OUT}" 'd["sources"][0]["status"] == "bound"'
if [[ -n "${HELPER}" ]]; then
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-linked.json"
	py_assert link-reuses-secret "${WORK}/logs/metadata-linked.json" 'len(d["items"]) == 1'
fi

run_cmd link-mismatch 4 "${MAD}" credentials link --bindings "${BIND_OTHER}" --source other \
	--profile "${PROFILE_LABEL}" --json
py_assert link-mismatch-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
run_cmd link-mismatch-list 0 "${MAD}" credentials list --bindings "${BIND_OTHER}" --json
py_assert link-mismatch-unbound "${LAST_OUT}" 'd["sources"][0]["status"] == "missing_binding"'

run_cmd uses 0 "${MAD}" credentials uses --profile "${PROFILE_LABEL}" --json
py_assert uses-two-bindings "${LAST_OUT}" 'len(d["bindings"]) == 2 and d["profile"]["enabled"] is True'
REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' "${LAST_OUT}")"

# Changed endpoint on the same bindings path fails closed before secret release.
write_bindings "${BIND}" test 127.0.0.1 2 billing prefer
run_cmd changed-endpoint-list 0 "${MAD}" credentials list --bindings "${BIND}" --json
py_assert changed-endpoint-list-status "${LAST_OUT}" 'd["sources"][0]["status"] == "endpoint_mismatch"'
run_cmd changed-endpoint-check 4 "${MAD}" credentials check --bindings "${BIND}" --json
py_assert changed-endpoint-check-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch" and d["sources"][0]["status"] == "endpoint_mismatch"'
run_cmd changed-endpoint-run 4 "${MAD}" run "${WORK}/probe-test.madql" --bindings "${BIND}" --store user --json
py_assert changed-endpoint-run-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
write_bindings "${BIND}" test 127.0.0.1 1 billing prefer
run_cmd restored-endpoint-list 0 "${MAD}" credentials list --bindings "${BIND}" --json
py_assert restored-endpoint-bound "${LAST_OUT}" 'd["sources"][0]["status"] == "bound"'

# Rotate is a protected read of the old envelope in a new process.
run_stdin rotate 0 "${SECRET_NEW}" \
	"${MAD}" credentials rotate --profile "${PROFILE_LABEL}" --password-stdin --if-revision "${REVISION}" --json
py_assert rotate-ok "${LAST_OUT}" 'd["ok"] and d["previousSecretRemoved"] is True'
NEW_REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' "${LAST_OUT}")"
if [[ -n "${HELPER}" && -n "${OLD_VERSION}" ]]; then
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-rotated.json"
	py_assert rotate-new-version "${WORK}/logs/metadata-rotated.json" 'len(d["items"]) == 1 and d["items"][0]["attributes"]["mad_version"] != args[0]' "${OLD_VERSION}"
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" --attr "mad_version=${OLD_VERSION}" >"${WORK}/logs/metadata-old-version.json"
	py_assert rotate-old-item-gone "${WORK}/logs/metadata-old-version.json" 'len(d["items"]) == 0'
fi
run_stdin rotate-stale 4 "$(random_hex)" \
	"${MAD}" credentials rotate --profile "${PROFILE_LABEL}" --password-stdin --if-revision "${REVISION}" --json
py_assert rotate-stale-reason "${LAST_OUT}" 'd["error"]["reason"] == "revision_conflict"'
run_cmd check-after-rotate 0 "${MAD}" credentials check --bindings "${BIND}" --json
py_assert check-after-rotate-bound "${LAST_OUT}" 'd["sources"][0]["status"] == "bound"'

# Disable and enable affect protected operations before secret release.
REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
	<("${MAD}" credentials uses --profile "${PROFILE_LABEL}" --json))"
run_cmd disable 0 "${MAD}" credentials disable --profile "${PROFILE_LABEL}" --if-revision "${REVISION}" --json
py_assert disable-ok "${LAST_OUT}" 'd["profile"]["enabled"] is False'
run_cmd check-disabled 4 "${MAD}" credentials check --bindings "${BIND}" --json
py_assert check-disabled-status "${LAST_OUT}" 'd["sources"][0]["status"] == "disabled" and d["error"]["reason"] == "disabled"'
run_cmd disabled-protected 4 "${MAD}" run "${WORK}/probe-test.madql" --bindings "${BIND}" --store user --json
py_assert disabled-protected-reason "${LAST_OUT}" 'd["error"]["reason"] == "disabled"'
REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
	<("${MAD}" credentials uses --profile "${PROFILE_LABEL}" --json))"
run_cmd enable 0 "${MAD}" credentials enable --profile "${PROFILE_LABEL}" --if-revision "${REVISION}" --json
py_assert enable-ok "${LAST_OUT}" 'd["profile"]["enabled"] is True'
run_cmd enabled-protected 4 "${MAD}" run "${WORK}/probe-test.madql" --bindings "${BIND}" --store user --json
py_assert enabled-protected-lookup "${LAST_OUT}" 'd["error"]["code"] != "E_CREDENTIAL"'

# Document binding: path, query identifier and endpoint identity.
DOC_A="${WORK}/doc-a.mad"
DOC_B="${WORK}/doc-b.mad"
DOC_PG="${WORK}/doc-pg.mad"
if [[ -f "${REPO_ROOT}/CLI/Fixtures/MySQL.employees.mad" ]]; then
	cp "${REPO_ROOT}/CLI/Fixtures/MySQL.employees.mad" "${DOC_A}"
	cp "${DOC_A}" "${DOC_B}"
	run_cmd doc-inspect 0 "${MAD}" inspect "${DOC_A}" --json
	DOC_FPR="$(python3 -I -c 'import json,sys; q=json.load(open(sys.argv[1]))["document"]["queries"][0]; print(q["endpointSHA256"])' "${LAST_OUT}")"
	run_cmd doc-list-before 0 "${MAD}" credentials list "${DOC_A}" --json
	DOC_KEY="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sources"][0]["key"])' "${LAST_OUT}")"
	run_stdin doc-add 0 \
		"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_NEW}\"}" \
		"${MAD}" credentials add "${DOC_A}" --source "${DOC_KEY}" --credentials-stdin \
		--expect-endpoint "${DOC_FPR}" --label doc-synthetic --json
	py_assert doc-add-ok "${LAST_OUT}" 'd["ok"] is True'
	run_cmd doc-list-bound 0 "${MAD}" credentials list "${DOC_A}" --json
	py_assert doc-list-bound-status "${LAST_OUT}" 'd["sources"][0]["status"] == "bound"'
	run_cmd doc-check-bound 0 "${MAD}" credentials check "${DOC_A}" --json
	py_assert doc-check-bound-status "${LAST_OUT}" 'd["ok"] and d["sources"][0]["status"] == "bound"'
	run_cmd doc-path-isolation 0 "${MAD}" credentials list "${DOC_B}" --json
	py_assert doc-path-isolation-status "${LAST_OUT}" 'd["sources"][0]["status"] == "missing_binding"'
	run_cmd doc-link-second-path 0 "${MAD}" credentials link "${DOC_B}" --source "${DOC_KEY}" \
		--profile doc-synthetic --json
	py_assert doc-link-second-path-ok "${LAST_OUT}" 'd["ok"] is True'
	run_cmd doc-uses 0 "${MAD}" credentials uses --profile doc-synthetic --json
	py_assert doc-uses-binding "${LAST_OUT}" \
		'len(d["bindings"]) == 2 and all(b["kind"] == "document" and str(b["source"]) == args[0] for b in d["bindings"])' \
		"${DOC_KEY}"
	if [[ -f "${REPO_ROOT}/CLI/Fixtures/Postgres.chinook.mad" ]]; then
		cp "${REPO_ROOT}/CLI/Fixtures/Postgres.chinook.mad" "${DOC_PG}"
		run_cmd doc-mismatch-list 0 "${MAD}" credentials list "${DOC_PG}" --json
		DOC_PG_KEY="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sources"][0]["key"])' "${LAST_OUT}")"
		run_cmd doc-mismatch-link 4 "${MAD}" credentials link "${DOC_PG}" --source "${DOC_PG_KEY}" \
			--profile doc-synthetic --json
		py_assert doc-mismatch-reason "${LAST_OUT}" 'd["error"]["reason"] == "endpoint_mismatch"'
	else
		skip doc-mismatch-link "Postgres fixture unavailable"
	fi
	REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile doc-synthetic --json))"
	run_cmd doc-remove-a 0 "${MAD}" credentials remove "${DOC_A}" --source "${DOC_KEY}" --json
	run_cmd doc-remove-b 0 "${MAD}" credentials remove "${DOC_B}" --source "${DOC_KEY}" --json
	REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd doc-delete 0 "${MAD}" credentials delete --profile doc-synthetic --if-revision "${REVISION}" --json
	py_assert doc-delete-ok "${LAST_OUT}" 'd["deleted"] == "doc-synthetic"'
else
	skip doc-add "MySQL document fixture unavailable"
fi

# Ambiguous matches are explicit, fail closed and are removed by delete.
if [[ -n "${HELPER}" ]]; then
	BIND_AMB="${WORK}/bindings-amb.json"
	write_bindings "${BIND_AMB}" amb 127.0.0.1 1 billing prefer
	run_cmd amb-list-before 0 "${MAD}" credentials list --bindings "${BIND_AMB}" --json
	AMB_FPR="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sources"][0]["fingerprint"])' "${LAST_OUT}")"
	run_stdin amb-add 0 \
		"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_AMB}\"}" \
		"${MAD}" credentials add --bindings "${BIND_AMB}" --source amb --credentials-stdin \
		--expect-endpoint "${AMB_FPR}" --label ambiguous --json
	AMB_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["profile"]["id"])' "${LAST_OUT}")"
	"${HELPER}" dump --attr "mad_profile=${AMB_ID}" >"${WORK}/logs/metadata-amb-one.json"
	AMB_VERSION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["items"][0]["attributes"]["mad_version"])' "${WORK}/logs/metadata-amb-one.json")"
	"${HELPER}" create-item --attr "mad_profile=${AMB_ID}" --attr "mad_version=${AMB_VERSION}" \
		--attr mad_schema=1 --label "MAD credential" >"${WORK}/logs/amb-duplicate.out" 2>"${WORK}/logs/amb-duplicate.err"
	"${HELPER}" dump --attr "mad_profile=${AMB_ID}" >"${WORK}/logs/metadata-amb-two.json"
	py_assert ambiguous-duplicate-created "${WORK}/logs/metadata-amb-two.json" 'len(d["items"]) == 2'
	run_cmd ambiguous-list 0 timeout 10 "${MAD}" credentials list --bindings "${BIND_AMB}" --json
	py_assert ambiguous-list-reason "${LAST_OUT}" 'd["sources"][0]["status"] == "invalid_secret" and d["sources"][0]["reason"] == "ambiguous_item"'
	run_cmd ambiguous-check 4 timeout 10 "${MAD}" credentials check --bindings "${BIND_AMB}" --json
	py_assert ambiguous-check-reason "${LAST_OUT}" 'd["error"]["reason"] == "ambiguous_item" and d["sources"][0]["reason"] == "ambiguous_item"'
	run_cmd ambiguous-protected 4 timeout 10 "${MAD}" run "${WORK}/probe-amb.madql" --bindings "${BIND_AMB}" --store user --json
	py_assert ambiguous-protected-reason "${LAST_OUT}" 'd["error"]["reason"] == "ambiguous_item"'
	AMB_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile ambiguous --json))"
	run_stdin ambiguous-rotate 4 "$(random_hex)" timeout 10 "${MAD}" credentials rotate \
		--profile ambiguous --password-stdin --if-revision "${AMB_REV}" --json
	py_assert ambiguous-rotate-reason "${LAST_OUT}" 'd["error"]["reason"] == "ambiguous_item"'
	run_cmd ambiguous-remove 0 "${MAD}" credentials remove --bindings "${BIND_AMB}" --source amb --json
	AMB_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd ambiguous-delete 0 timeout 10 "${MAD}" credentials delete --profile ambiguous --if-revision "${AMB_REV}" --json
	py_assert ambiguous-delete-ok "${LAST_OUT}" 'd["deleted"] == "ambiguous"'
	"${HELPER}" dump --attr "mad_profile=${AMB_ID}" >"${WORK}/logs/metadata-amb-gone.json"
	py_assert ambiguous-delete-removes-both "${WORK}/logs/metadata-amb-gone.json" 'len(d["items"]) == 0'
else
	skip ambiguous-checks "helper unavailable"
fi

# Locked collection: noninteractive reads report store_locked, never prompt.
COLLECTION="$(gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
	--method org.freedesktop.Secret.Service.ReadAlias default 2>/dev/null \
	| python3 -I -c 'import re,sys; m=re.search(r"objectpath \x27([^\x27]+)", sys.stdin.read()); print(m.group(1) if m else "")')"
if [[ -n "${COLLECTION}" ]] && dbus-send --session --print-reply --dest=org.freedesktop.secrets \
	/org/freedesktop/secrets org.freedesktop.Secret.Service.Lock "array:objpath:${COLLECTION}" >/dev/null 2>&1; then
	sleep 0.2
	LOCKED_VALUE="$(gdbus call --session --dest org.freedesktop.secrets --object-path "${COLLECTION}" \
		--method org.freedesktop.DBus.Properties.Get org.freedesktop.Secret.Collection Locked 2>/dev/null)"
	if grep -q 'true' <<<"${LOCKED_VALUE}"; then pass locked-collection-locked; else fail locked-collection-locked "collection not locked"; fi
	run_cmd locked-status 0 timeout 10 "${MAD}" credentials status --json
	py_assert locked-status-available "${LAST_OUT}" 'd["provider"]["available"] is True'
	run_cmd locked-list 0 timeout 10 "${MAD}" credentials list --bindings "${BIND}" --json
	py_assert locked-list-reason "${LAST_OUT}" 'd["sources"][0]["status"] == "invalid_secret" and d["sources"][0]["reason"] == "store_locked"'
	run_cmd locked-check 4 timeout 10 "${MAD}" credentials check --bindings "${BIND}" --json
	py_assert locked-check-reason "${LAST_OUT}" 'd["error"]["reason"] == "store_locked" and d["sources"][0]["reason"] == "store_locked"'
	run_cmd locked-protected 4 timeout 10 "${MAD}" run "${WORK}/probe-test.madql" --bindings "${BIND}" --store user --json
	py_assert locked-protected-reason "${LAST_OUT}" 'd["error"]["reason"] == "store_locked"'
	REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile "${PROFILE_LABEL}" --json))"
	run_stdin locked-rotate 4 "$(random_hex)" timeout 10 "${MAD}" credentials rotate \
		--profile "${PROFILE_LABEL}" --password-stdin --if-revision "${REVISION}" --json
	py_assert locked-rotate-reason "${LAST_OUT}" 'd["error"]["reason"] == "store_locked"'
	run_cmd locked-remove-test 0 "${MAD}" credentials remove --bindings "${BIND}" --source test --json
	run_cmd locked-remove-test2 0 "${MAD}" credentials remove --bindings "${BIND2}" --source test2 --json
	REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd locked-delete 4 timeout 10 "${MAD}" credentials delete --profile "${PROFILE_LABEL}" --if-revision "${REVISION}" --json
	py_assert locked-delete-reason "${LAST_OUT}" 'd["error"]["reason"] == "store_locked"'
	run_cmd locked-profile-survived 0 "${MAD}" credentials status --json
	py_assert locked-profile-survived-count "${LAST_OUT}" 'd["store"]["profiles"] == 1'
	if [[ -n "${HELPER}" ]]; then
		"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-locked.json"
		py_assert locked-item-survived "${WORK}/logs/metadata-locked.json" 'len(d["items"]) == 1 and d["items"][0]["locked"] is True'
	fi
else
	fail locked-collection-locked "could not lock the default collection"
fi

# Restart the keyring with the same isolated HOME: the persistent collection
# unlocks again and the profile survives the restart.
stop_keyring
if [[ -z "$(bus_owner_pid)" ]]; then pass keyring-stopped; else fail keyring-stopped "Secret Service still owned after stop"; fi
if start_keyring "${KEYRING_PASSWORD}"; then pass keyring-restart; else fail keyring-restart "gnome-keyring did not restart"; fi
run_cmd restarted-list 0 "${MAD}" credentials list --bindings "${BIND2}" --json
py_assert restarted-list-missing-binding "${LAST_OUT}" 'd["sources"][0]["status"] == "missing_binding"'
if [[ -n "${HELPER}" ]]; then
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-restarted.json"
	py_assert persistent-item-survived "${WORK}/logs/metadata-restarted.json" 'len(d["items"]) == 1 and d["items"][0]["locked"] is False'
fi
run_cmd restart-link 0 "${MAD}" credentials link --bindings "${BIND2}" --source test2 --profile "${PROFILE_LABEL}" --json
run_cmd restart-protected 4 "${MAD}" run "${WORK}/probe-test2.madql" --bindings "${BIND2}" --store user --json
py_assert restart-protected-lookup "${LAST_OUT}" 'd["error"]["code"] != "E_CREDENTIAL"'
run_cmd restart-remove 0 "${MAD}" credentials remove --bindings "${BIND2}" --source test2 --json
REVISION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
	<("${MAD}" credentials status --json))"
run_stdin restart-delete-stale 4 "$(random_hex)" "${MAD}" credentials delete \
	--profile "${PROFILE_LABEL}" --if-revision "$((REVISION - 1))" --json
py_assert restart-delete-stale-reason "${LAST_OUT}" 'd["error"]["reason"] == "revision_conflict"'
run_cmd restart-delete 0 "${MAD}" credentials delete --profile "${PROFILE_LABEL}" --if-revision "${REVISION}" --json
py_assert restart-delete-ok "${LAST_OUT}" 'd["deleted"] == "synthetic"'
run_cmd after-delete-status 0 "${MAD}" credentials status --json
py_assert after-delete-status-zero "${LAST_OUT}" 'd["store"]["profiles"] == 0 and d["store"]["bindings"] == 0'
if [[ -n "${HELPER}" ]]; then
	"${HELPER}" dump --attr "mad_profile=${PROFILE_ID}" >"${WORK}/logs/metadata-deleted.json"
	py_assert delete-removes-secret "${WORK}/logs/metadata-deleted.json" 'len(d["items"]) == 0'
	"${HELPER}" dump --attr "test_marker=${UNRELATED_ID}" >"${WORK}/logs/unrelated-after.json"
	py_assert unrelated-survived "${WORK}/logs/unrelated-after.json" 'len(d["items"]) == 1'
	"${HELPER}" delete-items --attr "test_marker=${UNRELATED_ID}" >/dev/null 2>&1
fi

# --- Simulated D-Bus service states (adapter-level, real GIO/libsecret path) --

if [[ -n "${HELPER}" ]]; then
	BIND_FAKE="${WORK}/bindings-fake.json"
	write_bindings "${BIND_FAKE}" fake 127.0.0.1 1 billing prefer
	run_cmd fake-list-before 0 "${MAD}" credentials list --bindings "${BIND_FAKE}" --json
	FAKE_FPR="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sources"][0]["fingerprint"])' "${LAST_OUT}")"
	run_stdin fake-add 0 \
		"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_FAKE}\"}" \
		"${MAD}" credentials add --bindings "${BIND_FAKE}" --source fake --credentials-stdin \
		--expect-endpoint "${FAKE_FPR}" --label fake-target --json
	FAKE_ID="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["profile"]["id"])' "${LAST_OUT}")"
	stop_keyring
	if [[ -z "$(bus_owner_pid)" ]]; then pass fake-keyring-stopped; else fail fake-keyring-stopped "Secret Service still owned"; fi

	if start_fake_service deny; then
		pass simulated-deny-service-start
		run_cmd simulated-deny-check 4 timeout 10 "${MAD}" credentials check --bindings "${BIND_FAKE}" --json
		py_assert simulated-deny-reason "${LAST_OUT}" 'd["error"]["reason"] == "access_denied" and d["sources"][0]["reason"] == "access_denied"'
		run_cmd simulated-deny-run 4 timeout 10 "${MAD}" run "${WORK}/probe-fake.madql" --bindings "${BIND_FAKE}" --store user --json
		py_assert simulated-deny-run-reason "${LAST_OUT}" 'd["error"]["reason"] == "access_denied"'
		stop_helper_service
	else
		fail simulated-deny-service-start "fake service did not start"
	fi

	if start_fake_service cancel; then
		pass simulated-cancel-service-start
		run_cmd simulated-cancel-check 4 timeout 10 "${MAD}" credentials check --bindings "${BIND_FAKE}" --json
		py_assert simulated-cancel-reason "${LAST_OUT}" 'd["error"]["reason"] == "cancelled"'
		stop_helper_service
	else
		fail simulated-cancel-service-start "fake service did not start"
	fi

	if start_fake_service timeout; then
		pass simulated-timeout-service-start
		run_cmd simulated-timeout-check 4 timeout 10 "${MAD}" credentials check --bindings "${BIND_FAKE}" --json
		py_assert simulated-timeout-reason "${LAST_OUT}" 'd["error"]["reason"] == "timeout"'
		if [[ "$(safe_summary "${LAST_OUT}")" == *"reason=timeout"* ]]; then
			pass simulated-timeout-bounded
		else
			fail simulated-timeout-bounded "reason was not timeout"
		fi
		stop_helper_service
	else
		fail simulated-timeout-service-start "fake service did not start"
	fi

	if start_keyring "${KEYRING_PASSWORD}"; then pass fake-keyring-restart; else fail fake-keyring-restart "gnome-keyring did not restart"; fi
	if [[ -n "${HELPER}" ]]; then
		"${HELPER}" dump --attr "mad_profile=${FAKE_ID}" >"${WORK}/logs/metadata-fake-restart.json"
		py_assert fake-item-persisted "${WORK}/logs/metadata-fake-restart.json" 'len(d["items"]) == 1'
	fi
	run_cmd fake-remove 0 "${MAD}" credentials remove --bindings "${BIND_FAKE}" --source fake --json
	FAKE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd fake-delete 0 "${MAD}" credentials delete --profile fake-target --if-revision "${FAKE_REV}" --json
	"${HELPER}" dump --attr "mad_profile=${FAKE_ID}" >"${WORK}/logs/metadata-fake-gone.json"
	py_assert fake-delete-removes-secret "${WORK}/logs/metadata-fake-gone.json" 'len(d["items"]) == 0'
else
	skip simulated-service-states "helper unavailable"
fi

# --- Optional live protected operation --------------------------------------

if [[ -n "${MAD_SECRET_SERVICE_LIVE_HOST:-}" && -n "${MAD_SECRET_SERVICE_LIVE_PASSWORD:-}" ]]; then
	LIVE_HOST="${MAD_SECRET_SERVICE_LIVE_HOST}"
	LIVE_PORT="${MAD_SECRET_SERVICE_LIVE_PORT:-3306}"
	LIVE_DB="${MAD_SECRET_SERVICE_LIVE_DATABASE:-secret_probe}"
	LIVE_USER="${MAD_SECRET_SERVICE_LIVE_USER:-root}"
	LIVE_PASSWORD="${MAD_SECRET_SERVICE_LIVE_PASSWORD}"
	LIVE_TABLE="${MAD_SECRET_SERVICE_LIVE_TABLE:-probe}"
	LIVE_BIND="${WORK}/live-bindings.json"
	cat >"${LIVE_BIND}" <<JSON
{"live":{"driver":"mysql","host":"${LIVE_HOST}","port":${LIVE_PORT},"database":"${LIVE_DB}","transport":"prefer"}}
JSON
	LIVE_FPR="$("${MAD}" sources show live --bindings "${LIVE_BIND}" --json 2>/dev/null \
		| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
	run_stdin live-add 0 \
		"{\"user\":\"${LIVE_USER}\",\"password\":\"${LIVE_PASSWORD}\"}" \
		"${MAD}" credentials add --bindings "${LIVE_BIND}" --source live --credentials-stdin \
		--expect-endpoint "${LIVE_FPR}" --label live-synthetic --json
	cat >"${WORK}/live-probe.madql" <<EOF
SELECT q.id AS id
FROM live."${LIVE_TABLE}" AS q;
EOF
	run_cmd live-protected-run 0 timeout 20 "${MAD}" run "${WORK}/live-probe.madql" \
		--bindings "${LIVE_BIND}" --store user --json
	py_assert live-protected-row "${LAST_OUT}" 'd["ok"] and d["rowCount"] == 1'
	LIVE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile live-synthetic --json))"
	LIVE_WRONG="$(random_hex)"
	run_stdin live-rotate-wrong 0 "${LIVE_WRONG}" "${MAD}" credentials rotate \
		--profile live-synthetic --password-stdin --if-revision "${LIVE_REV}" --json
	run_cmd live-wrong-fails 4 timeout 20 "${MAD}" run "${WORK}/live-probe.madql" \
		--bindings "${LIVE_BIND}" --store user --json
	py_assert live-wrong-fails-source "${LAST_OUT}" 'd["ok"] is False and d["error"]["code"] != "E_CREDENTIAL"'
	LIVE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile live-synthetic --json))"
	run_stdin live-rotate-restore 0 "${LIVE_PASSWORD}" "${MAD}" credentials rotate \
		--profile live-synthetic --password-stdin --if-revision "${LIVE_REV}" --json
	run_cmd live-restored-run 0 timeout 20 "${MAD}" run "${WORK}/live-probe.madql" \
		--bindings "${LIVE_BIND}" --store user --json
	py_assert live-restored-row "${LAST_OUT}" 'd["ok"] and d["rowCount"] == 1'
	LIVE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile live-synthetic --json))"
	run_cmd live-disable 0 "${MAD}" credentials disable --profile live-synthetic --if-revision "${LIVE_REV}" --json
	run_cmd live-disabled-run 4 timeout 20 "${MAD}" run "${WORK}/live-probe.madql" \
		--bindings "${LIVE_BIND}" --store user --json
	py_assert live-disabled-reason "${LAST_OUT}" 'd["error"]["reason"] == "disabled"'
	LIVE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' \
		<("${MAD}" credentials uses --profile live-synthetic --json))"
	run_cmd live-enable 0 "${MAD}" credentials enable --profile live-synthetic --if-revision "${LIVE_REV}" --json
	run_cmd live-enabled-run 0 timeout 20 "${MAD}" run "${WORK}/live-probe.madql" \
		--bindings "${LIVE_BIND}" --store user --json
	py_assert live-enabled-row "${LAST_OUT}" 'd["ok"] and d["rowCount"] == 1'

	# Document binding and a live document refresh through the Secret Service.
	# madql save/apply still reads the legacy editing-profile text until the
	# portable document graph gains exact MADQL relational storage.
	cat >"${WORK}/live-doc.madql" <<EOF
MADQL 1;
SOURCE live;
QUERY q ON live AS
  SELECT q.id AS id FROM "${LIVE_TABLE}" AS q;
ROOT q;
EOF
	LIVE_DOC="${WORK}/live-doc.mad"
	run_cmd live-doc-save 0 timeout 20 "${MAD}" madql save "${WORK}/live-doc.madql" \
		--bindings "${LIVE_BIND}" --store user --out "${LIVE_DOC}" --json
	run_cmd live-doc-inspect 0 "${MAD}" inspect "${LIVE_DOC}" --json
	run_cmd live-doc-list-before 0 "${MAD}" credentials list "${LIVE_DOC}" --json
	LIVE_DOC_KEY="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sources"][0]["key"])' "${LAST_OUT}")"
	run_stdin live-doc-add 0 \
		"{\"user\":\"${LIVE_USER}\",\"password\":\"${LIVE_PASSWORD}\"}" \
		"${MAD}" credentials add "${LIVE_DOC}" --source "${LIVE_DOC_KEY}" --credentials-stdin \
		--expect-endpoint "${LIVE_FPR}" --transport prefer --label live-doc-synthetic --json
	run_cmd live-doc-refresh 0 timeout 20 "${MAD}" refresh "${LIVE_DOC}" --store user --transport prefer --json
	py_assert live-doc-refresh-rows "${LAST_OUT}" 'd["ok"] and d["attempt"]["rowCount"] == 1'
	run_cmd live-doc-copy 0 cp "${LIVE_DOC}" "${WORK}/live-doc-copy.mad"
	run_cmd live-doc-copy-list 0 "${MAD}" credentials list "${WORK}/live-doc-copy.mad" --json
	py_assert live-doc-copy-unbound "${LAST_OUT}" 'd["sources"][0]["status"] == "missing_binding"'
	run_cmd live-doc-uses 0 "${MAD}" credentials uses --profile live-doc-synthetic --json
	py_assert live-doc-uses-kind "${LAST_OUT}" 'd["bindings"][0]["kind"] == "document"'
	run_cmd live-doc-remove 0 "${MAD}" credentials remove "${LIVE_DOC}" --source "${LIVE_DOC_KEY}" --json
	LIVE_DOC_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd live-doc-delete 0 "${MAD}" credentials delete --profile live-doc-synthetic --if-revision "${LIVE_DOC_REV}" --json

	# Serve request isolation: inline credentials are request-scoped, never
	# reused by a later request and never written into documents or artifacts.
	LIVE_SERVE_PY="${WORK}/serve-isolation.py"
	cat >"${LIVE_SERVE_PY}" <<'PY'
import json, os, subprocess, sys
mad = sys.argv[1]
document = sys.argv[2]
bad = sys.argv[3]
user = os.environ["MAD_SECRET_SERVICE_LIVE_USERNAME"]
password = os.environ["MAD_SECRET_SERVICE_LIVE_PASSWORD"]
proc = subprocess.Popen([mad, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True, bufsize=1)
counter = [0]
def request(method, params):
    counter[0] += 1
    rid = counter[0]
    proc.stdin.write(json.dumps({"id": rid, "method": method, "params": params}) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    if not line:
        raise RuntimeError("serve closed stdout")
    return json.loads(line)
try:
    opened = request("open", {"path": document})
    if not opened.get("ok"):
        raise RuntimeError("serve open failed: " + str(opened.get("error", {}).get("code")))
    handle = opened["result"]["handle"]
    wrong = request("refresh", {"handle": handle, "credentials": user + ":" + bad, "transport": "prefer"})
    assert not wrong.get("ok"), "wrong credentials succeeded"
    missing = request("refresh", {"handle": handle, "transport": "prefer"})
    assert not missing.get("ok"), "missing credentials reused an earlier request"
    correct = request("refresh", {"handle": handle, "credentials": user + ":" + password, "transport": "prefer"})
    assert correct.get("ok"), "correct credentials failed"
    assert correct["result"].get("rowCount") == 1, "wrong row count"
    again = request("refresh", {"handle": handle, "transport": "prefer"})
    assert not again.get("ok"), "credentials were retained after the request"
    shutdown = request("shutdown", {})
    assert shutdown.get("ok"), "shutdown failed"
    for response in (wrong, missing, correct, again):
        encoded = json.dumps(response)
        assert password not in encoded and bad not in encoded, "serve response echoed a secret"
    print("SERVE isolation checks passed")
finally:
    try:
        proc.stdin.close()
    except Exception:
        pass
    try:
        proc.wait(timeout=5)
    except Exception:
        proc.kill()
    stderr = proc.stderr.read()
    if password in stderr or bad in stderr:
        print("secret in serve stderr", file=sys.stderr)
        sys.exit(1)
PY
	LIVE_BAD="$(random_hex)"
	MAD_SECRET_SERVICE_LIVE_USERNAME="${LIVE_USER}" MAD_SECRET_SERVICE_LIVE_PASSWORD="${LIVE_PASSWORD}" \
		python3 -I "${LIVE_SERVE_PY}" "${MAD}" "${LIVE_DOC}" "${LIVE_BAD}" \
		>"${WORK}/logs/live-serve.out" 2>"${WORK}/logs/live-serve.err"
	if [[ $? -eq 0 ]] && grep -q 'SERVE isolation checks passed' "${WORK}/logs/live-serve.out"; then
		pass live-serve-request-isolation
	else
		fail live-serve-request-isolation "$(head -2 "${WORK}/logs/live-serve.err" 2>/dev/null)"
	fi
	LIVE_CACHE_DIR="${HOME}/GNUstep/Library/Caches"
	if [[ -d "${LIVE_CACHE_DIR}" ]]; then
		assert_no_secret live-no-secret-leak "${LIVE_PASSWORD}" \
			"${WORK}/logs" "${WORK}/artifacts" "${LIVE_DOC}" "${WORK}/live-doc-copy.mad" \
			"${MAD_CONFIG_HOME}" "${WORK}/tmp" "${LIVE_CACHE_DIR}" "${WORK}/tmp"
	else
		assert_no_secret live-no-secret-leak "${LIVE_PASSWORD}" \
			"${WORK}/logs" "${WORK}/artifacts" "${LIVE_DOC}" "${WORK}/live-doc-copy.mad" \
			"${MAD_CONFIG_HOME}" "${WORK}/tmp"
	fi
	# Clean up the live profile while the keyring is available.
	run_cmd live-remove 0 "${MAD}" credentials remove --bindings "${LIVE_BIND}" --source live --json
	LIVE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' \
		<("${MAD}" credentials status --json))"
	run_cmd live-delete 0 "${MAD}" credentials delete --profile live-synthetic --if-revision "${LIVE_REV}" --json
else
	skip live-protected-operation "MAD_SECRET_SERVICE_LIVE_HOST/PASSWORD not set"
fi

# --- Real provider deadline: disposable gnome-keyring suspended -------------

BIND_TIMEOUT="${WORK}/bindings-timeout.json"
write_bindings "${BIND_TIMEOUT}" timeout 127.0.0.1 1 billing prefer
TIMEOUT_FPR="$("${MAD}" sources show timeout --bindings "${BIND_TIMEOUT}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys;print(json.load(sys.stdin)["fingerprint"])')"
BIND_TIMEOUT_STORE="${WORK}/bindings-timeout-store.json"
write_bindings "${BIND_TIMEOUT_STORE}" timeout2 127.0.0.1 1 billing prefer
TIMEOUT_STORE_FPR="$("${MAD}" sources show timeout2 --bindings "${BIND_TIMEOUT_STORE}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys;print(json.load(sys.stdin)["fingerprint"])')"
SECRET_TIMEOUT="$(random_hex)"
SECRET_TIMEOUT_STORE="$(random_hex)"
PROFILE_TIMEOUT="timeout-synthetic"
PROFILE_TIMEOUT_STORE="timeout-unsaved"
run_stdin timeout-profile-add 0 \
	"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_TIMEOUT}\"}" \
	"${MAD}" credentials add --bindings "${BIND_TIMEOUT}" --source timeout --credentials-stdin \
	--expect-endpoint "${TIMEOUT_FPR}" --label "${PROFILE_TIMEOUT}" --json
py_assert timeout-profile-added "${LAST_OUT}" 'd["ok"] is True and d["profile"]["label"] == args[0]' "${PROFILE_TIMEOUT}"
run_cmd timeout-status-before 0 timeout 10 "${MAD}" credentials status --json
TIMEOUT_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' "${LAST_OUT}")"
TIMEOUT_PID="${KEYRING_PID:-}"
if [[ -n "${TIMEOUT_PID}" ]] && kill -0 "${TIMEOUT_PID}" 2>/dev/null && \
	[[ "$(readlink "/proc/${TIMEOUT_PID}/exe" 2>/dev/null)" == */gnome-keyring-daemon ]]; then
	SUSPENDED_KEYRING_PID="${TIMEOUT_PID}"
	if kill -STOP "${TIMEOUT_PID}" 2>/dev/null; then
		pass real-provider-timeout-stop
		TIMEOUT_START_MS="$(python3 -I -c 'import time; print(int(time.time()*1000))')"
		run_cmd real-provider-timeout-check 4 timeout 12 "${MAD}" credentials check --bindings "${BIND_TIMEOUT}" --json
		TIMEOUT_END_MS="$(python3 -I -c 'import time; print(int(time.time()*1000))')"
		py_assert real-provider-timeout-reason "${LAST_OUT}" 'd["error"]["reason"] == "timeout" and d["sources"][0]["reason"] == "timeout"'
		TIMEOUT_MS=$((TIMEOUT_END_MS - TIMEOUT_START_MS))
		if [[ ${TIMEOUT_MS} -ge 3000 && ${TIMEOUT_MS} -le 7500 ]]; then
			pass real-provider-timeout-bounded
		else
			fail real-provider-timeout-bounded "deadline took ${TIMEOUT_MS}ms (expected 3000..7500ms)"
		fi
		TIMEOUT_ROTATED="$(random_hex)"
		run_stdin real-provider-timeout-rotate 4 "${TIMEOUT_ROTATED}" timeout 12 \
			"${MAD}" credentials rotate --profile "${PROFILE_TIMEOUT}" --password-stdin \
			--if-revision "${TIMEOUT_REV}" --json
		py_assert real-provider-timeout-rotate-reason "${LAST_OUT}" 'd["error"]["reason"] == "timeout"'
		run_stdin real-provider-timeout-store 4 \
			"{\"user\":\"${SYNTH_USER}\",\"password\":\"${SECRET_TIMEOUT_STORE}\"}" \
			timeout 12 "${MAD}" credentials add --bindings "${BIND_TIMEOUT_STORE}" --source timeout2 \
			--credentials-stdin --expect-endpoint "${TIMEOUT_STORE_FPR}" \
			--label "${PROFILE_TIMEOUT_STORE}" --json
		py_assert real-provider-timeout-store-reason "${LAST_OUT}" 'd["error"]["reason"] == "timeout"'
		if kill -CONT "${TIMEOUT_PID}" 2>/dev/null; then
			SUSPENDED_KEYRING_PID=""
			pass real-provider-timeout-resume
		else
			fail real-provider-timeout-resume "could not resume the disposable gnome-keyring daemon"
		fi
		run_cmd real-provider-timeout-resumed-check 0 timeout 10 "${MAD}" credentials check --bindings "${BIND_TIMEOUT}" --json
		py_assert real-provider-timeout-resumed-check-bound "${LAST_OUT}" 'd["ok"] is True and d["sources"][0]["status"] == "bound"'
		run_cmd real-provider-timeout-resumed-status 0 timeout 10 "${MAD}" credentials status --json
		py_assert real-provider-timeout-resumed-available "${LAST_OUT}" 'd["provider"]["available"] is True'
		py_assert real-provider-timeout-store-unchanged "${LAST_OUT}" 'd["store"]["revision"] == int(args[0])' "${TIMEOUT_REV}"
		assert_no_secret real-provider-timeout-secret-absent "${SECRET_TIMEOUT}" \
			"${WORK}/logs" "${WORK}/artifacts" "${MAD_CONFIG_HOME}" "${WORK}/tmp"
		assert_no_secret real-provider-timeout-rotate-secret-absent "${TIMEOUT_ROTATED}" \
			"${WORK}/logs" "${WORK}/artifacts" "${MAD_CONFIG_HOME}" "${WORK}/tmp"
		assert_no_secret real-provider-timeout-store-secret-absent "${SECRET_TIMEOUT_STORE}" \
			"${WORK}/logs" "${WORK}/artifacts" "${MAD_CONFIG_HOME}" "${WORK}/tmp"
		run_cmd timeout-remove 0 "${MAD}" credentials remove --bindings "${BIND_TIMEOUT}" --source timeout --json
		run_cmd timeout-delete-status 0 "${MAD}" credentials status --json
		TIMEOUT_DELETE_REV="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["store"]["revision"])' "${LAST_OUT}")"
		SUSPENDED_KEYRING_PID="${TIMEOUT_PID}"
		if kill -STOP "${TIMEOUT_PID}" 2>/dev/null; then
			pass real-provider-timeout-delete-stop
			run_cmd real-provider-timeout-delete 4 timeout 12 "${MAD}" credentials delete \
				--profile "${PROFILE_TIMEOUT}" --if-revision "${TIMEOUT_DELETE_REV}" --json
			py_assert real-provider-timeout-delete-reason "${LAST_OUT}" 'd["error"]["reason"] == "timeout"'
			if kill -CONT "${TIMEOUT_PID}" 2>/dev/null; then
				SUSPENDED_KEYRING_PID=""
				pass real-provider-timeout-delete-resume
			else
				fail real-provider-timeout-delete-resume "could not resume the disposable gnome-keyring daemon"
			fi
			run_cmd timeout-delete 0 timeout 10 "${MAD}" credentials delete \
				--profile "${PROFILE_TIMEOUT}" --if-revision "${TIMEOUT_DELETE_REV}" --json
			py_assert timeout-delete-ok "${LAST_OUT}" 'd["deleted"] == args[0]' "${PROFILE_TIMEOUT}"
		else
			SUSPENDED_KEYRING_PID=""
			fail real-provider-timeout-delete-stop "could not SIGSTOP the disposable gnome-keyring daemon"
		fi
	else
		SUSPENDED_KEYRING_PID=""
		fail real-provider-timeout-stop "could not SIGSTOP the disposable gnome-keyring daemon"
	fi
else
	skip real-provider-timeout "no verified disposable gnome-keyring daemon is running"
fi

# --- Teardown and leak check ------------------------------------------------

stop_helper_service
stop_keyring
if [[ -z "$(bus_owner_pid)" ]]; then pass teardown-keyring-owner-gone; else fail teardown-keyring-owner-gone "Secret Service still owned"; fi
if [[ "$(keyring_pids)" == "${BASELINE_KEYRING_PIDS}" ]]; then pass teardown-no-stray-keyring; else fail teardown-no-stray-keyring "a gnome-keyring process remains"; fi
rm -rf "${WORK}"
trap - EXIT INT TERM
if [[ ! -e "${WORK}" ]]; then pass teardown-workdir-removed; else fail teardown-workdir-removed "temporary directory remains"; fi

echo
echo "MADSECRET ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
