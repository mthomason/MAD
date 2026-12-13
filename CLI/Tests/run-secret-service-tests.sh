#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-secret-service-tests.sh -- the Linux desktop credential adapter.
#
#  Runs inside a private D-Bus session with a disposable gnome-keyring
#  collection.  It proves add/list/check across processes, the exact stored
#  bytes through a protected read (rotate), revision conflicts, disable/enable,
#  remove and delete, and cleanup.  It never touches the user's real keyring:
#  XDG_RUNTIME_DIR and MAD_CONFIG_HOME are private temporary directories.
#
#  Usage:  dbus-run-session -- CLI/Tests/run-secret-service-tests.sh PATH/TO/mad

set -u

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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-secret-service.XXXXXX")"
export XDG_RUNTIME_DIR="${WORK}/runtime"
export MAD_CONFIG_HOME="${WORK}/config"
mkdir -p "${XDG_RUNTIME_DIR}" "${MAD_CONFIG_HOME}"
chmod 700 "${XDG_RUNTIME_DIR}" "${MAD_CONFIG_HOME}"
cleanup() {
	if [[ -n "${KEYRING_PID:-}" ]]; then
		kill "${KEYRING_PID}" 2>/dev/null || true
	fi
	rm -rf "${WORK}"
}
trap cleanup EXIT

# Start a disposable keyring with a known throwaway password.  Its output is a
# list of environment assignments the provider needs to find the collection.
KEYRING_ENV="$(printf '%s' "mad-secret-service-test" | gnome-keyring-daemon --unlock --components=secrets 2>/dev/null)"
eval "${KEYRING_ENV}"
KEYRING_PID="$(pgrep -n gnome-keyring-daemon || true)"
sleep 0.3

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

cat >"${WORK}/bindings.json" <<'JSON'
{"test":{"driver":"mysql","host":"cred.example.com","port":3306,"database":"test"}}
JSON
cat >"${WORK}/bindings2.json" <<'JSON'
{"test2":{"driver":"mysql","host":"cred.example.com","port":3306,"database":"test"}}
JSON

status="$("${MAD}" credentials status --json)"
if grep -q '"name":"libsecret"' <<<"${status}"; then pass provider-libsecret; else fail provider-libsecret "$status"; fi
if grep -q '"profiles":0' <<<"${status}"; then pass provider-clean-start; else fail provider-clean-start "$status"; fi

FINGERPRINT="$("${MAD}" sources show test --bindings "${WORK}/bindings.json" --json | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["fingerprint"])')"
if [[ -n "${FINGERPRINT}" ]]; then pass endpoint-fingerprint; else fail endpoint-fingerprint "empty"; fi

if printf '%s' '{"user":"mad-synthetic","password":"s3cret-pass"}' | \
	"${MAD}" credentials add --bindings "${WORK}/bindings.json" --source test \
	--credentials-stdin --expect-endpoint "${FINGERPRINT}" --label synthetic --json >"${WORK}/add.json"; then
	pass add
else
	fail add "$(cat "${WORK}/add.json" 2>/dev/null)"
fi

# A second process sees the binding without unlocking an item.
"${MAD}" credentials list --bindings "${WORK}/bindings.json" --json >"${WORK}/list.json" || true
if grep -q '"status":"bound"' "${WORK}/list.json"; then pass list-second-process; else fail list-second-process "$(cat "${WORK}/list.json")"; fi
"${MAD}" credentials check --bindings "${WORK}/bindings.json" --json >"${WORK}/check.json" || true
if grep -q '"ok":true' "${WORK}/check.json"; then pass check-second-process; else fail check-second-process "$(cat "${WORK}/check.json")"; fi

"${MAD}" credentials link --bindings "${WORK}/bindings2.json" --source test2 \
	--profile synthetic --json >"${WORK}/link.json" || true
"${MAD}" credentials list --bindings "${WORK}/bindings2.json" --json >"${WORK}/list2.json" || true
if grep -q '"status":"bound"' "${WORK}/list2.json"; then pass link-second-binding; else fail link-second-binding "$(cat "${WORK}/link.json" "${WORK}/list2.json" 2>/dev/null)"; fi

REVISION="$("${MAD}" credentials uses --profile synthetic --json | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["revision"])')"
if [[ -n "${REVISION}" ]]; then pass uses-revision; else fail uses-revision "no revision"; fi

# Rotate reads the old envelope through the provider (exact bytes), checks the
# username, and stores a new version for every link.
if printf '%s' 's3cret-pass-2' | "${MAD}" credentials rotate --profile synthetic \
	--password-stdin --if-revision "${REVISION}" --json >"${WORK}/rotate.json"; then
	pass rotate-reads-envelope
else
	fail rotate-reads-envelope "$(cat "${WORK}/rotate.json" 2>/dev/null)"
fi

# The old revision is now stale.
if printf '%s' 's3cret-pass-3' | "${MAD}" credentials rotate --profile synthetic \
	--password-stdin --if-revision "${REVISION}" --json >"${WORK}/rotate-stale.json"; then
	fail rotate-stale "stale revision succeeded"
else
	pass rotate-stale
fi

NEW_REVISION="$("${MAD}" credentials uses --profile synthetic --json | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["revision"])')"
"${MAD}" credentials disable --profile synthetic --if-revision "${NEW_REVISION}" --json >"${WORK}/disable.json" || true
if grep -q '"enabled":false' "${WORK}/disable.json"; then pass disable; else fail disable "$(cat "${WORK}/disable.json")"; fi
"${MAD}" credentials check --bindings "${WORK}/bindings.json" --json >"${WORK}/check-disabled.json" || true
if grep -q '"status":"disabled"' "${WORK}/check-disabled.json"; then pass check-disabled; else fail check-disabled "$(cat "${WORK}/check-disabled.json")"; fi
NEW_REVISION="$("${MAD}" credentials uses --profile synthetic --json | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["revision"])')"
"${MAD}" credentials enable --profile synthetic --if-revision "${NEW_REVISION}" --json >"${WORK}/enable.json" || true
if grep -q '"enabled":true' "${WORK}/enable.json"; then pass enable; else fail enable "$(cat "${WORK}/enable.json")"; fi

"${MAD}" credentials remove --bindings "${WORK}/bindings.json" --source test --json >"${WORK}/remove.json" || true
"${MAD}" credentials remove --bindings "${WORK}/bindings2.json" --source test2 --json >"${WORK}/remove2.json" || true
"${MAD}" credentials list --bindings "${WORK}/bindings.json" --json >"${WORK}/list-removed.json" || true
if grep -q '"status":"missing_binding"' "${WORK}/list-removed.json"; then
	pass remove-unbinds
else
	fail remove-unbinds "$(cat "${WORK}/remove.json" "${WORK}/list-removed.json" 2>/dev/null)"
fi
NEW_REVISION="$("${MAD}" credentials uses --profile synthetic --json | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["revision"])')"
"${MAD}" credentials delete --profile synthetic --if-revision "${NEW_REVISION}" --json >"${WORK}/delete.json" || true
if grep -q '"profiles":0' <("${MAD}" credentials status --json); then pass delete-removes-profile; else fail delete-removes-profile "profile remained"; fi
if grep -q '"deleted":"synthetic"' "${WORK}/delete.json"; then pass delete-removes-secret; else fail delete-removes-secret "$(cat "${WORK}/delete.json" 2>/dev/null)"; fi

# Absent service: the same binary, no bus, reports the stable reason instead
# of a plaintext fallback.
NO_BUS="$(env -u DBUS_SESSION_BUS_ADDRESS "${MAD}" credentials status --json)"
if grep -q '"available":false' <<<"${NO_BUS}"; then pass no-session-bus; else fail no-session-bus "$NO_BUS"; fi

echo
echo "MADSECRET ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
