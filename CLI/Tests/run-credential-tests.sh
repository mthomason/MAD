#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-credential-tests.sh -- exercise the native credential provider.
#
#  Creates one synthetic profile in an isolated credential-index directory
#  (MAD_CONFIG_HOME), stores its envelope in the OS provider, reads it back
#  through `credentials list` and `credentials check`, then removes the
#  binding, profile and secret.  It never reads or lists a personal item: every
#  operation names the synthetic profile it created.  On a host without a
#  native provider it skips.
#
#  Usage:
#    CLI/Tests/run-credential-tests.sh [path-to-mad]

set -u

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly MAD="${1:-${MAD_BIN:-${REPO_ROOT}/Mac/build/mad-cli/mad}}"

if [[ ! -x "${MAD}" ]]; then
	echo "ERROR: ${MAD} is not executable." >&2
	exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-credential-tests.XXXXXX")"
PROFILE=""
REVISION=""
CLEANED=0

cleanup() {
	if [[ "${CLEANED}" -eq 0 ]]; then
		if [[ -n "${PROFILE}" ]]; then
			MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials remove \
				--bindings "${WORK}/sources.json" --source synth --json >/dev/null 2>&1
			if [[ -f "${WORK}/sources2.json" ]]; then
				MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials remove \
					--bindings "${WORK}/sources2.json" --source synth2 --json >/dev/null 2>&1
			fi
			REVISION="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials status --json 2>/dev/null \
				| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["store"]["revision"])' 2>/dev/null)"
			if [[ -n "${REVISION}" ]]; then
				MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials delete \
					--profile "${PROFILE}" --if-revision "${REVISION}" --json >/dev/null 2>&1
			fi
		fi
	fi
	rm -rf "${WORK}"
}
trap cleanup EXIT

mkdir -p "${WORK}/config"
if command -v cygpath >/dev/null 2>&1; then
	CONFIG_HOME="$(cygpath -w "${WORK}/config")"
else
	CONFIG_HOME="${WORK}/config"
fi

STATUS_JSON="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials status --json 2>/dev/null)"
STATUS_EXIT=$?
if [[ "${STATUS_EXIT}" -ne 0 || -z "${STATUS_JSON}" ]]; then
	# A crash, a permission failure or a malformed response is not the same
	# answer as a build with no native provider; do not turn it into a skip.
	echo "FAIL: credentials status exited ${STATUS_EXIT} without a JSON status" >&2
	exit 1
fi
PROVIDER="$(printf '%s' "${STATUS_JSON}" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["provider"].get("name",""), d["provider"].get("available",False))')"
if [[ $? -ne 0 || -z "${PROVIDER}" ]]; then
	echo "FAIL: the credentials status did not name a provider" >&2
	exit 1
fi
if [[ "${PROVIDER}" == *"False"* || "${PROVIDER}" == "unavailable "* ]]; then
	echo "skip: no native credential provider (${PROVIDER})"
	exit 0
fi

cat >"${WORK}/sources.json" <<'EOF'
{"synth":{"driver":"mysql","host":"synthetic.invalid","port":3306,"database":"billing","transport":"verify-full"}}
EOF
FINGERPRINT="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" sources show synth \
	--bindings "${WORK}/sources.json" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
if [[ -z "${FINGERPRINT}" ]]; then
	echo "ERROR: could not fingerprint the synthetic endpoint" >&2
	exit 1
fi

ADD="$(printf '%s\n' '{"user":"synthetic_reader","password":"synthetic-secret-value"}' \
	| MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials add --bindings "${WORK}/sources.json" \
		--source synth --credentials-stdin --expect-endpoint "${FINGERPRINT}" --label mad-synthetic-test --json 2>/dev/null)"
PROFILE="$(printf '%s' "${ADD}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["profile"]["id"])' 2>/dev/null)"
REVISION="$(printf '%s' "${ADD}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["profile"]["revision"])' 2>/dev/null)"
if [[ -z "${PROFILE}" || -z "${REVISION}" ]]; then
	echo "FAIL: credentials add did not create a profile: ${ADD}" >&2
	exit 1
fi

LIST="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials list \
	--bindings "${WORK}/sources.json" --json 2>/dev/null)"
CHECK="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials check \
	--bindings "${WORK}/sources.json" --json 2>/dev/null)"
if ! printf '%s' "${LIST}" | grep -q '"status":"bound"'; then
	echo "FAIL: credentials list did not report the synthetic binding: ${LIST}" >&2
	exit 1
fi
if ! printf '%s' "${CHECK}" | grep -q '"status":"bound"'; then
	echo "FAIL: credentials check did not report the synthetic binding: ${CHECK}" >&2
	exit 1
fi

# A second source with the same endpoint may link the same profile; a source
# with another endpoint must be refused before it is bound.
cat >"${WORK}/sources2.json" <<'EOF'
{"synth2":{"driver":"mysql","host":"synthetic.invalid","port":3306,"database":"billing","transport":"verify-full"}}
EOF
LINK="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials link \
	--bindings "${WORK}/sources2.json" --source synth2 --profile "${PROFILE}" --json 2>/dev/null)"
LIST2="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials list \
	--bindings "${WORK}/sources2.json" --json 2>/dev/null)"
if ! printf '%s' "${LIST2}" | grep -q '"status":"bound"'; then
	echo "FAIL: credentials link did not bind the second source: ${LINK} ${LIST2}" >&2
	exit 1
fi
cat >"${WORK}/sources3.json" <<'EOF'
{"synth3":{"driver":"mysql","host":"synthetic.invalid","port":3307,"database":"billing","transport":"verify-full"}}
EOF
if MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials link \
	--bindings "${WORK}/sources3.json" --source synth3 --profile "${PROFILE}" --json \
	>"${WORK}/mismatch.json" 2>/dev/null; then
	echo "FAIL: credentials link accepted another endpoint" >&2
	exit 1
fi
if ! grep -q '"reason":"endpoint_mismatch"' "${WORK}/mismatch.json"; then
	echo "FAIL: credentials link did not name the endpoint mismatch: $(cat "${WORK}/mismatch.json" 2>/dev/null)" >&2
	exit 1
fi

# Rotation is a protected read in a new process: it reads the stored envelope,
# checks the username and stores a new version for every linked source.
REVISION="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials uses --profile "${PROFILE}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["revision"])' 2>/dev/null)"
if [[ -z "${REVISION}" ]]; then
	echo "FAIL: credentials uses did not report a revision" >&2
	exit 1
fi
if ! printf '%s' 'synthetic-secret-value-2' | MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials rotate \
	--profile "${PROFILE}" --password-stdin --if-revision "${REVISION}" --json >"${WORK}/rotate.json" 2>/dev/null; then
	echo "FAIL: credentials rotate could not read and replace the envelope: $(cat "${WORK}/rotate.json" 2>/dev/null)" >&2
	exit 1
fi
if printf '%s' 'synthetic-secret-value-3' | MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials rotate \
	--profile "${PROFILE}" --password-stdin --if-revision "${REVISION}" --json >"${WORK}/rotate-stale.json" 2>/dev/null; then
	echo "FAIL: a stale revision was allowed to rotate the credential" >&2
	exit 1
fi
CHECK="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials check \
	--bindings "${WORK}/sources.json" --json 2>/dev/null)"
if ! printf '%s' "${CHECK}" | grep -q '"status":"bound"'; then
	echo "FAIL: the prior credential did not survive a refused rotation: ${CHECK}" >&2
	exit 1
fi

REVISION="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials uses --profile "${PROFILE}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["revision"])' 2>/dev/null)"
DISABLE="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials disable \
	--profile "${PROFILE}" --if-revision "${REVISION}" --json 2>/dev/null)"
if ! printf '%s' "${DISABLE}" | grep -q '"enabled":false'; then
	echo "FAIL: credentials disable did not disable the profile: ${DISABLE}" >&2
	exit 1
fi
CHECK="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials check \
	--bindings "${WORK}/sources.json" --json 2>/dev/null)"
if ! printf '%s' "${CHECK}" | grep -q '"status":"disabled"'; then
	echo "FAIL: a disabled profile still reads as bound: ${CHECK}" >&2
	exit 1
fi
REVISION="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials uses --profile "${PROFILE}" --json 2>/dev/null \
	| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["revision"])' 2>/dev/null)"
ENABLE="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials enable \
	--profile "${PROFILE}" --if-revision "${REVISION}" --json 2>/dev/null)"
if ! printf '%s' "${ENABLE}" | grep -q '"enabled":true'; then
	echo "FAIL: credentials enable did not re-enable the profile: ${ENABLE}" >&2
	exit 1
fi

REMOVE="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials remove \
	--bindings "${WORK}/sources.json" --source synth --json 2>/dev/null)"
REVISION="$(printf '%s' "${REMOVE}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["revision"])' 2>/dev/null)"
if [[ -z "${REVISION}" ]]; then
	echo "FAIL: credentials remove did not return a revision: ${REMOVE}" >&2
	exit 1
fi
REMOVE2="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials remove \
	--bindings "${WORK}/sources2.json" --source synth2 --json 2>/dev/null)"
REVISION="$(printf '%s' "${REMOVE2}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["revision"])' 2>/dev/null)"
if [[ -z "${REVISION}" ]]; then
	echo "FAIL: credentials remove did not return a revision for the second link: ${REMOVE2}" >&2
	exit 1
fi
DELETE="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials delete \
	--profile "${PROFILE}" --if-revision "${REVISION}" --json 2>/dev/null)"
if ! printf '%s' "${DELETE}" | grep -q '"deleted"'; then
	echo "FAIL: credentials delete did not remove the synthetic profile: ${DELETE}" >&2
	exit 1
fi
CLEANED=1

STATUS="$(MAD_CONFIG_HOME="${CONFIG_HOME}" "${MAD}" credentials status --json 2>/dev/null)"
if ! printf '%s' "${STATUS}" | grep -q '"profiles":0'; then
	echo "FAIL: the isolated credential index still has a profile: ${STATUS}" >&2
	exit 1
fi

echo "ok: ${PROVIDER%% *} stored, protected-read, rotated, disabled, re-enabled, unlinked and deleted one synthetic profile"
