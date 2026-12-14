#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-live-tests.sh -- the standalone MADQL checks against real servers.
#
#  Needs the TestDatabase containers (or equivalent servers) on the documented
#  ports.  Every section skips, rather than fails, when its server is absent.
#  Provisioning uses a service credential map and envelope directory, so no
#  personal credential store is read.
#
#  Usage: CLI/Tests/run-live-tests.sh [path-to-mad]

set -u

# Git Bash rewrites arguments that look like POSIX paths; the host paths here
# are already Windows-form (cygpath) and the container paths must reach the
# container verbatim, so conversion is off on MSYS.  Other shells ignore it.
export MSYS_NO_PATHCONV=1

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly MAD="${1:-${MAD_BIN:-${REPO_ROOT}/Mac/build/mad-cli/mad}}"
export MAD_CLI_MESSAGES="${MAD_CLI_MESSAGES:-${REPO_ROOT}/CLI/Resources/Messages.json}"

MYSQL_HOST="${MAD_MYSQL_TEST_HOST:-127.0.0.1}"
MYSQL_PORT="${MAD_MYSQL_TEST_PORT:-13306}"
MYSQL_USER="${MAD_MYSQL_TEST_USER:-root}"
MYSQL_PASSWORD="${MAD_MYSQL_TEST_PASSWORD:-root}"
PG_HOST="${MAD_PG_TEST_HOST:-127.0.0.1}"
PG_PORT="${MAD_PG_TEST_PORT:-5432}"
PG_USER="${MAD_PG_TEST_USER:-mad}"
PG_PASSWORD="${MAD_PG_TEST_PASSWORD:-mad_test_pw}"
PG_DATABASE="${MAD_PG_TEST_DATABASE:-chinook}"
TDS_HOST="${MAD_TDS_TEST_HOST:-127.0.0.1}"
TDS_PORT="${MAD_TDS_TEST_PORT:-1433}"
TDS_USER="${MAD_TDS_TEST_USER:-sa}"
TDS_PASSWORD="${MAD_TDS_TEST_PASSWORD:-Root1@Root2}"

# A disposable server uses the image the standard container was created from
# when that container exists: a digest-pinned reference resolves locally, while
# a plain tag makes Docker contact a registry -- and a network logon cannot
# open the Windows credential helper.
MYSQL_IMAGE="${MAD_MYSQL_TEST_IMAGE:-}"
PG_IMAGE="${MAD_PG_TEST_IMAGE:-}"
if command -v docker >/dev/null 2>&1; then
	if [[ -z "${MYSQL_IMAGE}" ]]; then
		MYSQL_IMAGE="$(docker inspect mad-mysql --format '{{.Config.Image}}' 2>/dev/null)"
	fi
	if [[ -z "${PG_IMAGE}" ]]; then
		PG_IMAGE="$(docker inspect mad-postgres --format '{{.Config.Image}}' 2>/dev/null)"
	fi
fi
MYSQL_IMAGE="${MYSQL_IMAGE:-mysql:8.4}"
PG_IMAGE="${PG_IMAGE:-postgres:17-bookworm}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-live-tests.XXXXXX")"
# Git Bash hands a native Windows program MSYS paths it cannot resolve; give the
# CLI, Python and Docker the Windows form of the scratch directory.
if command -v cygpath >/dev/null 2>&1; then
	WORK="$(cygpath -m "${WORK}")"
fi
LIVE_EXTRA_CONTAINERS=""
MYSQL_MODE_ORIG=""
MYSQL_REQUIRE_TLS_SET=""
cleanup() {
	if [[ -n "${MYSQL_MODE_ORIG}" ]] && command -v docker >/dev/null 2>&1; then
		docker exec mad-mysql mysql -uroot -proot -e \
			"SET GLOBAL sql_mode='${MYSQL_MODE_ORIG}'" >/dev/null 2>&1 || true
	fi
	if [[ -n "${MYSQL_REQUIRE_TLS_SET}" ]] && command -v docker >/dev/null 2>&1; then
		docker exec mad-mysql mysql -uroot -proot -e \
			"SET GLOBAL require_secure_transport=OFF" >/dev/null 2>&1 || true
	fi
	for container in ${LIVE_EXTRA_CONTAINERS}; do
		docker rm -f "${container}" >/dev/null 2>&1 || true
	done
	rm -rf "${WORK}"
}
trap cleanup EXIT
PASS=0; FAIL=0; SKIP=0
hash_of() {
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | cut -d' ' -f1
	else
		sha256sum "$1" | cut -d' ' -f1
	fi
}

pass() { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf 'FAIL %s\n' "$1"; shift; for l in "$@"; do printf '     %s\n' "$l"; done; }
skip() { SKIP=$((SKIP+1)); printf 'skip %s\n' "$1"; }

reachable() {
	# netcat is absent from Git Bash; bash's own /dev/tcp answers there.
	if command -v nc >/dev/null 2>&1; then
		nc -z "$1" "$2" >/dev/null 2>&1
	else
		(echo > "/dev/tcp/$1/$2") >/dev/null 2>&1
	fi
}

# provision BINDINGS MAP SECRETS SOURCE:USER:PASSWORD ...
provision() {
	local bindings="$1" map="$2" secrets="$3"
	shift 3
	mkdir -p "${secrets}"
	"${MAD}" credentials template --bindings "${bindings}" --out "${map}" --json > "${WORK}/receipt.json"
	python3 -I - "$map" "$WORK/receipt.json" "$secrets" "$@" <<'PY'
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
    path = os.path.join(secrets_dir, entry["secretRef"])
    with open(path, "w") as handle:
        json.dump(envelope, handle)
    os.chmod(path, 0o600)
PY
}

# provision_pg_tls CAFILE -- enable a self-signed certificate on the
# mad-postgres container (idempotent) and write the certificate to CAFILE.
# Answers 1 when the container or Docker is unavailable.
provision_pg_tls() {
	local cafile="$1"
	command -v docker >/dev/null 2>&1 || return 1
	docker exec mad-postgres true >/dev/null 2>&1 || return 1
	docker exec -u root mad-postgres sh -c '
		if [ ! -f /var/lib/postgresql/data/mad-test-server.crt ]; then
			openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
				-keyout /var/lib/postgresql/data/mad-test-server.key \
				-out /var/lib/postgresql/data/mad-test-server.crt \
				-subj "/CN=localhost" \
				-addext "subjectAltName=DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1 || exit 1
			chown postgres:postgres /var/lib/postgresql/data/mad-test-server.key \
				/var/lib/postgresql/data/mad-test-server.crt
			chmod 600 /var/lib/postgresql/data/mad-test-server.key
		fi
	' || return 1
	local ssl
	ssl="$(docker exec mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" -tAc 'show ssl;' 2>/dev/null)"
	if [[ "${ssl}" != "on" ]]; then
		docker exec -u postgres mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" \
			-tAc "ALTER SYSTEM SET ssl=on" >/dev/null 2>&1 || return 1
		docker exec -u postgres mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" \
			-tAc "ALTER SYSTEM SET ssl_cert_file='mad-test-server.crt'" >/dev/null 2>&1 || return 1
		docker exec -u postgres mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" \
			-tAc "ALTER SYSTEM SET ssl_key_file='mad-test-server.key'" >/dev/null 2>&1 || return 1
		docker exec -u postgres mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" \
			-tAc "SELECT pg_reload_conf()" >/dev/null 2>&1 || return 1
		sleep 1
		ssl="$(docker exec mad-postgres psql -U "${PG_USER}" -d "${PG_DATABASE}" -tAc 'show ssl;' 2>/dev/null)"
		[[ "${ssl}" == "on" ]] || return 1
	fi
	# The double slash keeps MSYS (Git Bash) from rewriting the container path.
	docker exec mad-postgres cat //var/lib/postgresql/data/mad-test-server.crt >"${cafile}" || return 1
	[[ -s "${cafile}" ]]
}

# start_postgres <name> <port> <certdir-or-empty> -- a disposable server for the
# transport cases that the main container cannot express.  Answers 1 when it
# cannot start.
start_postgres() {
	local name="$1" port="$2" certdir="${3:-}"
	command -v docker >/dev/null 2>&1 || return 1
	docker rm -f "${name}" >/dev/null 2>&1 || true
	if [[ -n "${certdir}" ]]; then
		docker run -d --name "${name}" \
			-e POSTGRES_PASSWORD=mad_test_pw -e POSTGRES_DB=chinook \
			-p "127.0.0.1:${port}:5432" -v "${certdir}:/certs:ro" \
			--tmpfs /run/mad-tls:rw,noexec,nosuid,nodev,mode=0755 \
			--entrypoint /bin/sh "${PG_IMAGE}" -ec '
				# Docker Desktop may expose a Windows bind-mounted key as 0644.
				# Keep /certs read-only and stage a private Linux copy instead.
				umask 077
				cp /certs/server.key /run/mad-tls/server.key
				chmod 0600 /run/mad-tls/server.key
				chown postgres:postgres /run/mad-tls/server.key
				exec docker-entrypoint.sh postgres -c ssl=on \
					-c ssl_cert_file=/certs/server.crt \
					-c ssl_key_file=/run/mad-tls/server.key
			' >/dev/null 2>&1 || return 1
	else
		docker run -d --name "${name}" \
			-e POSTGRES_PASSWORD=mad_test_pw -e POSTGRES_DB=chinook \
			-p "127.0.0.1:${port}:5432" "${PG_IMAGE}" >/dev/null 2>&1 || return 1
	fi
	local i
	for i in $(seq 1 30); do
		docker exec "${name}" psql -U postgres -d chinook -tAc 'select 1' >/dev/null 2>&1 && return 0
		sleep 2
	done
	return 1
}

echo "mad live standalone checks"

# --- MySQL ----------------------------------------------------------------
if reachable "${MYSQL_HOST}" "${MYSQL_PORT}"; then
	mkdir -p "${WORK}/mysql"
	cat > "${WORK}/mysql/sources.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"prefer"}}
EOF
	provision "${WORK}/mysql/sources.json" "${WORK}/mysql/map.json" "${WORK}/mysql/secrets" \
		"employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
	cat > "${WORK}/mysql/q.madql" <<'EOF'
MADQL 1;
SOURCE employees;
QUERY one ON employees AS
  SELECT employees.emp_no AS id, employees.first_name AS name
  FROM employees WHERE employees.emp_no = 10001;
ROOT one;
EOF
	if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql/sources.json" \
		--credential-map "${WORK}/mysql/map.json" --credential-dir "${WORK}/mysql/secrets" --json \
		>"${WORK}/mysql/out.json" 2>"${WORK}/mysql/err"; then
		python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1 and d["rows"][0][0]==10001' "${WORK}/mysql/out.json" \
			&& pass "MySQL standalone row" || fail "MySQL standalone row"
	else
		fail "MySQL standalone row" "$(cat "${WORK}/mysql/err")"
	fi

	# --- managed transport ----------------------------------------------------
	# The server's auto-generated CA is the trust anchor.  verify-ca checks the
	# chain; the loopback target is why verify-full is (correctly) refused.
	MYSQL_CA="${MAD_MYSQL_TEST_CA:-}"
	if [[ -z "${MYSQL_CA}" ]] && command -v docker >/dev/null 2>&1; then
		MYSQL_CA="${WORK}/mysql/ca.pem"
		docker exec mad-mysql cat //var/lib/mysql/ca.pem >"${MYSQL_CA}" 2>/dev/null \
			|| { rm -f "${MYSQL_CA}"; MYSQL_CA=""; }
	fi
	if [[ -n "${MYSQL_CA}" && -s "${MYSQL_CA}" ]]; then
		mkdir -p "${WORK}/mysql-verified"
		cp "${MYSQL_CA}" "${WORK}/mysql-verified/ca.pem"
		cat > "${WORK}/mysql-verified/sources.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"verify-ca","ca":"${WORK}/mysql-verified/ca.pem"}}
EOF
		provision "${WORK}/mysql-verified/sources.json" "${WORK}/mysql-verified/map.json" \
			"${WORK}/mysql-verified/secrets" "employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
		if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql-verified/sources.json" \
			--credential-map "${WORK}/mysql-verified/map.json" \
			--credential-dir "${WORK}/mysql-verified/secrets" --json \
			>"${WORK}/mysql-verified/out.json" 2>"${WORK}/mysql-verified/err"; then
			python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1' "${WORK}/mysql-verified/out.json" \
				&& pass "MySQL verified transport (verify-ca)" || fail "MySQL verified transport (verify-ca)"
		else
			fail "MySQL verified transport (verify-ca)" "$(cat "${WORK}/mysql-verified/err")"
		fi

		# The one-use pin covers the trust anchor too: the same CA authenticates,
		# and another digest is refused before a connection is opened.
		MYSQL_VERIFIED_FPR="$("${MAD}" sources show employees \
			--bindings "${WORK}/mysql-verified/sources.json" --json 2>/dev/null \
			| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
		printf '{"user":"%s","password":"%s"}\n' "${MYSQL_USER}" "${MYSQL_PASSWORD}" \
			| "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql-verified/sources.json" \
				--credentials-stdin --expect-endpoint "${MYSQL_VERIFIED_FPR}" --json \
				>"${WORK}/mysql-verified/pin.json" 2>"${WORK}/mysql-verified/pin.err"
		if [[ $? -eq 0 ]] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1' "${WORK}/mysql-verified/pin.json"; then
			pass "MySQL one-use pin covers the CA"
		else
			fail "MySQL one-use pin covers the CA" "$(cat "${WORK}/mysql-verified/pin.err")"
		fi
		WRONG_PIN="$(printf '0%.0s' $(seq 1 64))"
		if printf '{"user":"%s","password":"%s"}\n' "${MYSQL_USER}" "${MYSQL_PASSWORD}" \
			| "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql-verified/sources.json" \
				--credentials-stdin --expect-endpoint "${WRONG_PIN}" --json \
				>"${WORK}/mysql-verified/wrongpin.json" 2>/dev/null; then
			fail "a wrong CA pin is refused"
		elif grep -q '"reason":"endpoint_mismatch"' "${WORK}/mysql-verified/wrongpin.json"; then
			pass "a wrong CA pin is refused"
		else
			fail "a wrong CA pin is refused" "$(cat "${WORK}/mysql-verified/wrongpin.json")"
		fi

		cat > "${WORK}/mysql-verified/require.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"require"}}
EOF
		provision "${WORK}/mysql-verified/require.json" "${WORK}/mysql-verified/require-map.json" \
			"${WORK}/mysql-verified/require-secrets" "employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
		if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql-verified/require.json" \
			--credential-map "${WORK}/mysql-verified/require-map.json" \
			--credential-dir "${WORK}/mysql-verified/require-secrets" --json \
			>"${WORK}/mysql-verified/require-out.json" 2>"${WORK}/mysql-verified/require-err"; then
			pass "MySQL required encryption"
		else
			fail "MySQL required encryption" "$(cat "${WORK}/mysql-verified/require-err")"
		fi

		# The trust anchor is part of the identity by content, not by path.
		cp "${WORK}/mysql-verified/ca.pem" "${WORK}/mysql-verified/ca-copy.pem"
		cat > "${WORK}/mysql-verified/copy.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"verify-ca","ca":"${WORK}/mysql-verified/ca-copy.pem"}}
EOF
		FPR_CA="$("${MAD}" sources show employees --bindings "${WORK}/mysql-verified/sources.json" --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
		FPR_COPY="$("${MAD}" sources show employees --bindings "${WORK}/mysql-verified/copy.json" --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
		if [[ -n "${FPR_CA}" && "${FPR_CA}" == "${FPR_COPY}" ]]; then
			pass "MySQL CA identity follows content, not path"
		else
			fail "MySQL CA identity follows content, not path"
		fi

		openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
			-keyout "${WORK}/mysql-verified/wrong-key.pem" \
			-out "${WORK}/mysql-verified/wrong-ca.pem" -subj "/CN=untrusted" >/dev/null 2>&1
		cat > "${WORK}/mysql-verified/untrusted.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"verify-ca","ca":"${WORK}/mysql-verified/wrong-ca.pem"}}
EOF
		provision "${WORK}/mysql-verified/untrusted.json" "${WORK}/mysql-verified/untrusted-map.json" \
			"${WORK}/mysql-verified/untrusted-secrets" "employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
		if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql-verified/untrusted.json" \
			--credential-map "${WORK}/mysql-verified/untrusted-map.json" \
			--credential-dir "${WORK}/mysql-verified/untrusted-secrets" --json \
			>"${WORK}/mysql-verified/untrusted-out.json" 2>"${WORK}/mysql-verified/untrusted-err"; then
			fail "MySQL untrusted CA is rejected"
		elif grep -q '"reason":"transport"' "${WORK}/mysql-verified/untrusted-out.json"; then
			pass "MySQL untrusted CA is rejected"
		else
			fail "MySQL untrusted CA is rejected" "$(cat "${WORK}/mysql-verified/untrusted-out.json")"
		fi
		FPR_WRONG="$("${MAD}" sources show employees --bindings "${WORK}/mysql-verified/untrusted.json" --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
		if [[ -n "${FPR_WRONG}" && "${FPR_WRONG}" != "${FPR_CA}" ]]; then
			pass "a different CA has a different endpoint identity"
		else
			fail "a different CA has a different endpoint identity"
		fi

	else
		skip "MySQL verified transport (no CA; set MAD_MYSQL_TEST_CA or run the mad-mysql container)"
	fi

	# Session-aware literals: one source, two leaves.  The second leaf's SQL is
	# built before either leaf runs; under NO_BACKSLASH_ESCAPES only the leaf's
	# own session can escape its backslash.  The mode must actually be in force,
	# or both spellings would agree and prove nothing.
	if command -v docker >/dev/null 2>&1 && [[ "${MYSQL_USER}" == "root" && "${MYSQL_PASSWORD}" == "root" ]] && \
		docker exec mad-mysql mysql -uroot -proot employees -e \
			"DROP TABLE IF EXISTS mad_escape; CREATE TABLE mad_escape (id INT, label VARCHAR(64)); INSERT INTO mad_escape VALUES (1,'O''Brien'),(1,'C:\\\\temp'),(1,'plain');" >/dev/null 2>&1; then
		MYSQL_MODE_ORIG="$(docker exec mad-mysql mysql -uroot -proot -N -e 'SELECT @@GLOBAL.sql_mode' 2>/dev/null)"
		docker exec mad-mysql mysql -uroot -proot -e \
			"SET GLOBAL sql_mode=CONCAT(@@GLOBAL.sql_mode, ',NO_BACKSLASH_ESCAPES')" >/dev/null 2>&1
		if ! docker exec mad-mysql mysql -uroot -proot -N -e 'SELECT @@GLOBAL.sql_mode' 2>/dev/null \
			| grep -q 'NO_BACKSLASH_ESCAPES'; then
			fail "MySQL multi-leaf session-aware literals" "the server did not enter NO_BACKSLASH_ESCAPES"
			docker exec mad-mysql mysql -uroot -proot -e "SET GLOBAL sql_mode='${MYSQL_MODE_ORIG}'" >/dev/null 2>&1
			MYSQL_MODE_ORIG=""
		else
			cat > "${WORK}/mysql/escape.madql" <<'EOF'
MADQL 1;
SOURCE employees;
QUERY first ON employees AS
  SELECT mad_escape.id AS id, mad_escape.label AS label
  FROM mad_escape WHERE mad_escape.label = 'O''Brien';
QUERY second ON employees AS
  SELECT mad_escape.id AS id, mad_escape.label AS label
  FROM mad_escape WHERE mad_escape.label = 'C:\temp';
QUERY joined AS
  SELECT x.id AS id, x.label AS a_label, y.label AS b_label
  FROM first AS x INNER JOIN second AS y ON x.id = y.id;
ROOT joined;
EOF
			ESCAPE_OK=1
			for attempt in 1 2; do
				if ! "${MAD}" run "${WORK}/mysql/escape.madql" --bindings "${WORK}/mysql/sources.json" \
					--credential-map "${WORK}/mysql/map.json" --credential-dir "${WORK}/mysql/secrets" --json \
					>"${WORK}/mysql/escape${attempt}.json" 2>"${WORK}/mysql/escape${attempt}.err"; then
					ESCAPE_OK=0
				elif ! python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1 and d["rows"][0][1]=="O\u0027Brien" and d["rows"][0][2]=="C:\\temp"' "${WORK}/mysql/escape${attempt}.json"; then
					ESCAPE_OK=0
				fi
			done
			docker exec mad-mysql mysql -uroot -proot -e "SET GLOBAL sql_mode='${MYSQL_MODE_ORIG}'" >/dev/null 2>&1
			MYSQL_MODE_ORIG=""
			if [[ "${ESCAPE_OK}" -eq 1 ]]; then
				pass "MySQL multi-leaf session-aware literals"
			else
				fail "MySQL multi-leaf session-aware literals" "$(cat "${WORK}/mysql/escape2.err" 2>/dev/null)"
			fi
		fi
	else
		skip "MySQL multi-leaf session-aware literals (needs the mad-mysql container)"
	fi

	# A server with TLS disabled must refuse a required-encryption request before
	# authentication.  A disposable container proves the pre-authentication path,
	# which the TLS-capable container cannot exercise.
	docker rm -f mad-mysql-notls >/dev/null 2>&1 || true
	if command -v docker >/dev/null 2>&1 && \
		docker run -d --name mad-mysql-notls -e MYSQL_ROOT_PASSWORD=root -e MYSQL_DATABASE=employees \
			-p 127.0.0.1:13307:3306 "${MYSQL_IMAGE}" --tls-version='' >/dev/null 2>&1; then
		LIVE_EXTRA_CONTAINERS="mad-mysql-notls"
		NOTLS_READY=0
		for i in $(seq 1 45); do
			if docker exec mad-mysql-notls mysqladmin -uroot -proot ping >/dev/null 2>&1; then
				NOTLS_READY=1
				break
			fi
			sleep 2
		done
		if [[ "${NOTLS_READY}" -eq 1 ]]; then
			cat > "${WORK}/mysql/notls.json" <<EOF
{"employees":{"driver":"mysql","host":"127.0.0.1","port":13307,"database":"employees","transport":"require"}}
EOF
			provision "${WORK}/mysql/notls.json" "${WORK}/mysql/notls-map.json" \
				"${WORK}/mysql/notls-secrets" "employees:root:root"
			if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql/notls.json" \
				--credential-map "${WORK}/mysql/notls-map.json" \
				--credential-dir "${WORK}/mysql/notls-secrets" --json \
				>"${WORK}/mysql/notls-out.json" 2>/dev/null; then
				fail "MySQL required encryption is refused before auth"
			elif grep -q '"reason":"transport"' "${WORK}/mysql/notls-out.json"; then
				pass "MySQL required encryption is refused before auth"
			else
				fail "MySQL required encryption is refused before auth" "$(cat "${WORK}/mysql/notls-out.json")"
			fi
			docker rm -f mad-mysql-notls >/dev/null 2>&1 || true
			LIVE_EXTRA_CONTAINERS=""
		else
			skip "MySQL required encryption is refused before auth (the disposable server did not start)"
			docker rm -f mad-mysql-notls >/dev/null 2>&1 || true
			LIVE_EXTRA_CONTAINERS=""
		fi
	else
		skip "MySQL required encryption is refused before auth (could not start a disposable no-TLS server)"
	fi

	# Plaintext modes must not negotiate TLS.  A server that requires secure
	# transport distinguishes the two: `require` still connects, while a
	# transport that really is plaintext is refused by the server.  Before the
	# server requires it, the plaintext binding must connect normally.
	if command -v docker >/dev/null 2>&1 && [[ "${MYSQL_USER}" == "root" && "${MYSQL_PASSWORD}" == "root" ]] && \
		docker exec mad-mysql mysql -uroot -proot -e "SET GLOBAL require_secure_transport=OFF" >/dev/null 2>&1; then
		cat > "${WORK}/mysql/plain.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"disable"}}
EOF
		provision "${WORK}/mysql/plain.json" "${WORK}/mysql/plain-map.json" \
			"${WORK}/mysql/plain-secrets" "employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
		run_plain() {
			"${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql/plain.json" \
				--credential-map "${WORK}/mysql/plain-map.json" \
				--credential-dir "${WORK}/mysql/plain-secrets" --json "$@"
		}
		if run_plain >"${WORK}/mysql/plain-out.json" 2>"${WORK}/mysql/plain-err"; then
			pass "MySQL plaintext transport connects"
		else
			fail "MySQL plaintext transport connects" "$(cat "${WORK}/mysql/plain-err")"
		fi
		MYSQL_REQUIRE_TLS_SET=1
		docker exec mad-mysql mysql -uroot -proot -e "SET GLOBAL require_secure_transport=ON" >/dev/null 2>&1
		cat > "${WORK}/mysql/tls-required.json" <<EOF
{"employees":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"require"}}
EOF
		provision "${WORK}/mysql/tls-required.json" "${WORK}/mysql/tls-required-map.json" \
			"${WORK}/mysql/tls-required-secrets" "employees:${MYSQL_USER}:${MYSQL_PASSWORD}"
		if "${MAD}" run "${WORK}/mysql/q.madql" --bindings "${WORK}/mysql/tls-required.json" \
			--credential-map "${WORK}/mysql/tls-required-map.json" \
			--credential-dir "${WORK}/mysql/tls-required-secrets" --json \
			>"${WORK}/mysql/tls-required-out.json" 2>"${WORK}/mysql/tls-required-err"; then
			pass "MySQL required encryption negotiates TLS"
		else
			fail "MySQL required encryption negotiates TLS" "$(cat "${WORK}/mysql/tls-required-err")"
		fi
		if run_plain >"${WORK}/mysql/plain-refused.json" 2>/dev/null; then
			fail "MySQL plaintext mode does not negotiate TLS"
		else
			pass "MySQL plaintext mode does not negotiate TLS"
		fi
		docker exec mad-mysql mysql -uroot -proot -e "SET GLOBAL require_secure_transport=OFF" >/dev/null 2>&1
		MYSQL_REQUIRE_TLS_SET=""
	else
		skip "MySQL plaintext transport proof (needs the mad-mysql container)"
	fi
else
	skip "MySQL (no server on ${MYSQL_HOST}:${MYSQL_PORT})"
fi

# --- PostgreSQL + a cross-source join -------------------------------------
if reachable "${PG_HOST}" "${PG_PORT}"; then
	mkdir -p "${WORK}/pg"
	cat > "${WORK}/pg/sources.json" <<EOF
{"pg":{"driver":"postgres","host":"${PG_HOST}","port":${PG_PORT},"database":"chinook","transport":"prefer"}}
EOF
	provision "${WORK}/pg/sources.json" "${WORK}/pg/map.json" "${WORK}/pg/secrets" \
		"pg:${PG_USER}:${PG_PASSWORD}"
	cat > "${WORK}/pg/q.madql" <<'EOF'
MADQL 1;
SOURCE pg;
QUERY one ON pg AS
  SELECT artist.artist_id AS id, artist.name AS name FROM artist WHERE artist.artist_id = 1;
ROOT one;
EOF
	if "${MAD}" run "${WORK}/pg/q.madql" --bindings "${WORK}/pg/sources.json" \
		--credential-map "${WORK}/pg/map.json" --credential-dir "${WORK}/pg/secrets" --json \
		>"${WORK}/pg/out.json" 2>"${WORK}/pg/err"; then
		python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1 and d["rows"][0][0]==1' "${WORK}/pg/out.json" \
			&& pass "PostgreSQL standalone row" || fail "PostgreSQL standalone row"
	else
		fail "PostgreSQL standalone row" "$(cat "${WORK}/pg/err")"
	fi
	# A report refresh can override the endpoint for one run.  The credential is
	# one-use and pinned to the overridden endpoint, so the check needs no
	# personal credential store and cannot release a secret to a third host.
	PG_DOC="${REPO_ROOT}/Samples/Reports/PostgreSQL-Chinook.mad"
	if [[ -f "${PG_DOC}" ]]; then
		cp "${PG_DOC}" "${WORK}/pg/pgdoc.mad"
		cat > "${WORK}/pg/pgdoc-bindings.json" <<EOF
{"pgdoc":{"driver":"postgres","host":"${PG_HOST}","port":${PG_PORT},"database":"chinook","transport":"prefer"}}
EOF
		PG_FPR="$("${MAD}" sources show pgdoc --bindings "${WORK}/pg/pgdoc-bindings.json" --json 2>/dev/null \
			| python3 -I -c 'import json,sys; print(json.load(sys.stdin)["fingerprint"])')"
		PGDOC_HASH="$(hash_of "${WORK}/pg/pgdoc.mad")"
		mkdir -p "${WORK}/pg/tmp"
		printf '{"user":"%s","password":"%s"}\n' "${PG_USER}" "${PG_PASSWORD}" \
			| TMPDIR="${WORK}/pg/tmp" "${MAD}" refresh "${WORK}/pg/pgdoc.mad" \
				--host "${PG_HOST}" --port "${PG_PORT}" --database chinook \
				--transport prefer --credentials-stdin --expect-endpoint "${PG_FPR}" --json \
				>"${WORK}/pg/refresh.json" 2>"${WORK}/pg/refresh.err"
		if [[ $? -eq 0 ]] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["ok"] and d["attempt"]["status"]=="ok" and d["published"]==False' "${WORK}/pg/refresh.json"; then
			pass "report refresh endpoint override (session preview)"
		else
			fail "report refresh endpoint override (session preview)" "$(cat "${WORK}/pg/refresh.err")"
		fi
		if "${MAD}" result "${WORK}/pg/pgdoc.mad" --json >"${WORK}/pg/override-result.json" 2>/dev/null; then
			fail "override preview is not published" "the saved document has a result"
		else
			grep -q '"code":"E_NO_RESULT"' "${WORK}/pg/override-result.json" \
				&& pass "override preview is not published" || fail "override preview is not published" "$(cat "${WORK}/pg/override-result.json")"
		fi
		if [[ "$(hash_of "${WORK}/pg/pgdoc.mad")" == "${PGDOC_HASH}" ]]; then
			pass "override refresh leaves the document unchanged"
		else
			fail "override refresh leaves the document unchanged"
		fi
		if [[ -z "$(find "${WORK}/pg/tmp" -maxdepth 1 -name 'mad-session-*' -print -quit 2>/dev/null)" ]]; then
			pass "session cache is removed on exit"
		else
			fail "session cache is removed on exit"
		fi
		# An export with the same override renders the preview without saving or
		# publishing it.
		printf '{"user":"%s","password":"%s"}\n' "${PG_USER}" "${PG_PASSWORD}" \
			| TMPDIR="${WORK}/pg/tmp" "${MAD}" export "${WORK}/pg/pgdoc.mad" --format csv \
				--out "${WORK}/pg/override.csv" --host "${PG_HOST}" --port "${PG_PORT}" \
				--database chinook --transport prefer --credentials-stdin \
				--expect-endpoint "${PG_FPR}" --json \
				>"${WORK}/pg/export-override.json" 2>"${WORK}/pg/export-override.err"
		if [[ $? -eq 0 && -s "${WORK}/pg/override.csv" ]]; then
			pass "export endpoint override renders the preview"
		else
			fail "export endpoint override renders the preview" "$(cat "${WORK}/pg/export-override.err")"
		fi
		if "${MAD}" result "${WORK}/pg/pgdoc.mad" --json >/dev/null 2>&1; then
			fail "export override does not publish" "the saved document has a result"
		else
			pass "export override does not publish"
		fi

		printf '{"user":"%s","password":"%s"}\n' "${PG_USER}" "${PG_PASSWORD}" \
			| "${MAD}" validate "${WORK}/pg/pgdoc.mad" --live --transport prefer \
				--credentials-stdin --expect-endpoint "${PG_FPR}" --json \
				>"${WORK}/pg/validate.json" 2>"${WORK}/pg/validate.err"
		if [[ $? -eq 0 ]] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["ok"] and d["valid"]' "${WORK}/pg/validate.json"; then
			pass "live validate with credentials"
		else
			fail "live validate with credentials" "$(cat "${WORK}/pg/validate.err")"
		fi
	else
		skip "report refresh endpoint override (sample document absent)"
	fi

	# --- managed transport ----------------------------------------------------
	PG_CA="${MAD_PG_TEST_CA:-}"
	if [[ -z "${PG_CA}" ]]; then
		PG_CA="${WORK}/pg/ca.pem"
		provision_pg_tls "${PG_CA}" || PG_CA=""
	fi
	if [[ -n "${PG_CA}" && -s "${PG_CA}" ]]; then
		cat > "${WORK}/pg/verified.json" <<EOF
{"pg":{"driver":"postgres","host":"${PG_HOST}","port":${PG_PORT},"database":"${PG_DATABASE}","transport":"verify-full","ca":"${PG_CA}"}}
EOF
		provision "${WORK}/pg/verified.json" "${WORK}/pg/verified-map.json" \
			"${WORK}/pg/verified-secrets" "pg:${PG_USER}:${PG_PASSWORD}"
		if "${MAD}" run "${WORK}/pg/q.madql" --bindings "${WORK}/pg/verified.json" \
			--credential-map "${WORK}/pg/verified-map.json" \
			--credential-dir "${WORK}/pg/verified-secrets" --json \
			>"${WORK}/pg/verified-out.json" 2>"${WORK}/pg/verified-err"; then
			python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1' "${WORK}/pg/verified-out.json" \
				&& pass "PostgreSQL verified transport (verify-full)" || fail "PostgreSQL verified transport (verify-full)"
		else
			fail "PostgreSQL verified transport (verify-full)" "$(cat "${WORK}/pg/verified-err")"
		fi

		openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
			-keyout "${WORK}/pg/wrong-key.pem" -out "${WORK}/pg/wrong-ca.pem" \
			-subj "/CN=untrusted" >/dev/null 2>&1
		cat > "${WORK}/pg/untrusted.json" <<EOF
{"pg":{"driver":"postgres","host":"${PG_HOST}","port":${PG_PORT},"database":"${PG_DATABASE}","transport":"verify-full","ca":"${WORK}/pg/wrong-ca.pem"}}
EOF
		provision "${WORK}/pg/untrusted.json" "${WORK}/pg/untrusted-map.json" \
			"${WORK}/pg/untrusted-secrets" "pg:${PG_USER}:${PG_PASSWORD}"
		if "${MAD}" run "${WORK}/pg/q.madql" --bindings "${WORK}/pg/untrusted.json" \
			--credential-map "${WORK}/pg/untrusted-map.json" \
			--credential-dir "${WORK}/pg/untrusted-secrets" --json \
			>"${WORK}/pg/untrusted-out.json" 2>"${WORK}/pg/untrusted-err"; then
			fail "PostgreSQL untrusted CA is rejected"
		elif grep -q '"reason":"transport"' "${WORK}/pg/untrusted-out.json"; then
			pass "PostgreSQL untrusted CA is rejected"
		else
			fail "PostgreSQL untrusted CA is rejected" "$(cat "${WORK}/pg/untrusted-out.json")"
		fi

		# The native app's stdio boundary accepts the same explicit policy.  A
		# session-only endpoint is a preview (`published: false`) even when the
		# transport verification succeeds.
		if [[ -f "${WORK}/pg/pgdoc.mad" ]]; then
			if python3 -I - "${MAD}" "${WORK}/pg/pgdoc.mad" "${PG_HOST}" "${PG_PORT}" \
				"${PG_DATABASE}" "${PG_USER}" "${PG_PASSWORD}" "${PG_CA}" <<'PY'
import json, os, subprocess, sys, threading, time
mad, doc, host, port, database, user, password, ca = sys.argv[1:9]
env = dict(os.environ)
# Standard output is the protocol channel; stderr is not read here, so it goes
# to the void rather than filling a pipe and blocking serve.  A watchdog turns
# a wedged child into a failure instead of an endless wait.
process = subprocess.Popen([mad, "serve"], stdin=subprocess.PIPE,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           text=True, bufsize=1, env=env)
def watchdog():
    time.sleep(180)
    process.kill()
    os._exit(3)
threading.Thread(target=watchdog, daemon=True).start()
request_id = 0
def call(method, params=None):
    global request_id
    request_id += 1
    print("serve check:", method, file=sys.stderr, flush=True)
    process.stdin.write(json.dumps({"id": request_id, "method": method,
                                    "params": params or {}}) + "\n")
    process.stdin.flush()
    line = process.stdout.readline()
    if not line:
        raise SystemExit("serve exited before answering " + method)
    return json.loads(line)
opened = call("open", {"path": doc, "host": host, "port": int(port),
                        "database": database, "transport": "verify-full", "ca": ca})
assert opened.get("ok"), opened
handle = opened["result"]["handle"]
refreshed = call("refresh", {"handle": handle, "credentials": user + ":" + password})
assert refreshed.get("ok"), refreshed
assert refreshed["result"]["published"] is False, refreshed
info = call("document-info", {"handle": handle})
assert info.get("ok") and info["result"]["sessionResult"] is True, info
call("shutdown")
process.wait(timeout=30)
PY
			then
				pass "serve verified transport is a session preview"
			else
				fail "serve verified transport is a session preview"
			fi
		else
			skip "serve verified transport (sample document absent)"
		fi

		# A certificate for another name must be refused before the password is
		# accepted.  A disposable server presents exactly that certificate.
		BAD_CERT="${WORK}/pg/bad-cert"
		mkdir -p "${BAD_CERT}"
		openssl req -x509 -newkey rsa:2048 -nodes -days 1 \
			-keyout "${BAD_CERT}/server.key" -out "${BAD_CERT}/server.crt" \
			-subj "/CN=wrong.example" -addext "subjectAltName=DNS:wrong.example" >/dev/null 2>&1
		chmod 644 "${BAD_CERT}/server.crt"; chmod 600 "${BAD_CERT}/server.key"
		if start_postgres mad-postgres-tlsbad 5434 "${BAD_CERT}"; then
			LIVE_EXTRA_CONTAINERS="mad-postgres-tlsbad"
			cat > "${WORK}/pg/identity.json" <<EOF
{"pg":{"driver":"postgres","host":"127.0.0.1","port":5434,"database":"chinook","transport":"verify-full","ca":"${BAD_CERT}/server.crt"}}
EOF
			provision "${WORK}/pg/identity.json" "${WORK}/pg/identity-map.json" \
				"${WORK}/pg/identity-secrets" "pg:postgres:mad_test_pw"
			if "${MAD}" run "${WORK}/pg/q.madql" --bindings "${WORK}/pg/identity.json" \
				--credential-map "${WORK}/pg/identity-map.json" \
				--credential-dir "${WORK}/pg/identity-secrets" --json \
				>"${WORK}/pg/identity-out.json" 2>"${WORK}/pg/identity-err"; then
				fail "PostgreSQL certificate identity is rejected"
			elif grep -q '"reason":"transport"' "${WORK}/pg/identity-out.json"; then
				pass "PostgreSQL certificate identity is rejected"
			else
				fail "PostgreSQL certificate identity is rejected" "$(cat "${WORK}/pg/identity-out.json")"
			fi
			docker rm -f mad-postgres-tlsbad >/dev/null 2>&1 || true
			LIVE_EXTRA_CONTAINERS=""
		else
			skip "PostgreSQL certificate identity (could not start a disposable TLS server)"
		fi

		# A server without TLS must fail a required-encryption request before
		# authentication.
		if start_postgres mad-postgres-notls 5435 ""; then
			LIVE_EXTRA_CONTAINERS="mad-postgres-notls"
			cat > "${WORK}/pg/notls.json" <<EOF
{"pg":{"driver":"postgres","host":"127.0.0.1","port":5435,"database":"chinook","transport":"require"}}
EOF
			provision "${WORK}/pg/notls.json" "${WORK}/pg/notls-map.json" \
				"${WORK}/pg/notls-secrets" "pg:postgres:mad_test_pw"
			if "${MAD}" run "${WORK}/pg/q.madql" --bindings "${WORK}/pg/notls.json" \
				--credential-map "${WORK}/pg/notls-map.json" \
				--credential-dir "${WORK}/pg/notls-secrets" --json \
				>"${WORK}/pg/notls-out.json" 2>"${WORK}/pg/notls-err"; then
				fail "required encryption is enforced"
			elif grep -q '"reason":"transport"' "${WORK}/pg/notls-out.json"; then
				pass "required encryption is enforced"
			else
				fail "required encryption is enforced" "$(cat "${WORK}/pg/notls-out.json")"
			fi
			docker rm -f mad-postgres-notls >/dev/null 2>&1 || true
			LIVE_EXTRA_CONTAINERS=""
		else
			skip "required encryption is enforced (could not start a disposable no-TLS server)"
		fi
	else
		skip "PostgreSQL verified transport (no CA; set MAD_PG_TEST_CA or run the mad-postgres container)"
	fi
else
	skip "PostgreSQL (no server on ${PG_HOST}:${PG_PORT})"
fi

# The cross-database join needs a key both servers share.  Create a small probe
# table when the local Docker containers are reachable; otherwise skip.
if reachable "${MYSQL_HOST}" "${MYSQL_PORT}" && reachable "${PG_HOST}" "${PG_PORT}" && command -v docker >/dev/null 2>&1; then
	docker exec mad-postgres psql -U "${PG_USER}" -d chinook -c \
		'CREATE TABLE IF NOT EXISTS mad_probe (id integer PRIMARY KEY, label text); INSERT INTO mad_probe VALUES (10001, $$alpha$$) ON CONFLICT (id) DO NOTHING;' >/dev/null 2>&1
	mkdir -p "${WORK}/join"
	cat > "${WORK}/join/sources.json" <<EOF
{"mysql":{"driver":"mysql","host":"${MYSQL_HOST}","port":${MYSQL_PORT},"database":"employees","transport":"prefer"},
 "pg":{"driver":"postgres","host":"${PG_HOST}","port":${PG_PORT},"database":"chinook","transport":"prefer"}}
EOF
	provision "${WORK}/join/sources.json" "${WORK}/join/map.json" "${WORK}/join/secrets" \
		"mysql:${MYSQL_USER}:${MYSQL_PASSWORD}" "pg:${PG_USER}:${PG_PASSWORD}"
	cat > "${WORK}/join/q.madql" <<'EOF'
MADQL 1;
SOURCE mysql;
SOURCE pg;
QUERY a ON mysql AS
  SELECT employees.emp_no AS id, employees.first_name AS name
  FROM employees WHERE employees.emp_no = 10001;
QUERY b ON pg AS
  SELECT mad_probe.id AS id, mad_probe.label AS label
  FROM mad_probe WHERE mad_probe.id = 10001;
QUERY joined AS
  SELECT x.id AS id, x.name AS name, y.label AS label
  FROM a AS x INNER JOIN b AS y ON x.id = y.id;
ROOT joined;
EOF
	if "${MAD}" run "${WORK}/join/q.madql" --bindings "${WORK}/join/sources.json" \
		--credential-map "${WORK}/join/map.json" --credential-dir "${WORK}/join/secrets" --json \
		>"${WORK}/join/out.json" 2>"${WORK}/join/err"; then
		python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1 and d["rows"][0][1]=="Georgi" and d["rows"][0][2]=="alpha"' "${WORK}/join/out.json" \
			&& pass "MySQL + PostgreSQL local join" || fail "MySQL + PostgreSQL local join"
	else
		fail "MySQL + PostgreSQL local join" "$(cat "${WORK}/join/err")"
	fi
	# A changed endpoint must fail before the credential is released.
	python3 -I - "${WORK}/join/sources.json" <<'PY'
import json,sys
p=sys.argv[1]; d=json.load(open(p)); d["pg"]["host"]="127.0.0.2"; json.dump(d,open(p,"w"))
PY
	if "${MAD}" run "${WORK}/join/q.madql" --bindings "${WORK}/join/sources.json" \
		--credential-map "${WORK}/join/map.json" --credential-dir "${WORK}/join/secrets" --json \
		>"${WORK}/join/bad.json" 2>/dev/null; then
		fail "changed endpoint is rejected"
	else
		grep -q 'endpoint_mismatch' "${WORK}/join/bad.json" && pass "changed endpoint is rejected" || fail "changed endpoint is rejected"
	fi
else
	skip "cross-database join (needs both servers and Docker)"
fi

# --- SQL Server -----------------------------------------------------------
if reachable "${TDS_HOST}" "${TDS_PORT}"; then
	mkdir -p "${WORK}/tds"
	cat > "${WORK}/tds/sources.json" <<EOF
{"aw":{"driver":"sqlserver","host":"${TDS_HOST}","port":${TDS_PORT},"database":"AdventureWorksLT2022","transport":"prefer"}}
EOF
	provision "${WORK}/tds/sources.json" "${WORK}/tds/map.json" "${WORK}/tds/secrets" \
		"aw:${TDS_USER}:${TDS_PASSWORD}"
	cat > "${WORK}/tds/q.madql" <<'EOF'
MADQL 1;
SOURCE aw;
QUERY one ON aw AS
  SELECT "SalesLT.Product".ProductID AS id, "SalesLT.Product".Name AS name
  FROM "SalesLT.Product" WHERE "SalesLT.Product".ProductID = 680;
ROOT one;
EOF
	if "${MAD}" run "${WORK}/tds/q.madql" --bindings "${WORK}/tds/sources.json" \
		--credential-map "${WORK}/tds/map.json" --credential-dir "${WORK}/tds/secrets" --json \
		>"${WORK}/tds/out.json" 2>"${WORK}/tds/err"; then
		python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rowCount"]==1 and d["rows"][0][0]==680' "${WORK}/tds/out.json" \
			&& pass "SQL Server standalone row" || fail "SQL Server standalone row"
	else
		fail "SQL Server standalone row" "$(cat "${WORK}/tds/err")"
	fi

	# SQL Server metadata reads get a fresh process because a TDS connection
	# cannot be reused after executeSQL; two consecutive schemas prove it.
	TDS_SCHEMA_OK=1
	for attempt in 1 2; do
		"${MAD}" sources schema aw --bindings "${WORK}/tds/sources.json" \
			--credential-map "${WORK}/tds/map.json" --credential-dir "${WORK}/tds/secrets" --json \
			>"${WORK}/tds/schema${attempt}.json" 2>"${WORK}/tds/schema${attempt}.err" || TDS_SCHEMA_OK=0
	done
	if [[ "${TDS_SCHEMA_OK}" -eq 1 ]] && \
		python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["tables"]' "${WORK}/tds/schema2.json"; then
		pass "SQL Server catalog connections are reusable"
	else
		fail "SQL Server catalog connections are reusable" "$(cat "${WORK}/tds/schema2.err")"
	fi

	# FreeTDS cannot verify a certificate chain or name, so a managed verified
	# policy is refused as unsupported before the password is sent.
	cat > "${WORK}/tds/verified.json" <<EOF
{"aw":{"driver":"sqlserver","host":"${TDS_HOST}","port":${TDS_PORT},"database":"AdventureWorksLT2022","transport":"verify-full"}}
EOF
	provision "${WORK}/tds/verified.json" "${WORK}/tds/verified-map.json" "${WORK}/tds/verified-secrets" \
		"aw:${TDS_USER}:${TDS_PASSWORD}"
	if "${MAD}" run "${WORK}/tds/q.madql" --bindings "${WORK}/tds/verified.json" \
		--credential-map "${WORK}/tds/verified-map.json" --credential-dir "${WORK}/tds/verified-secrets" --json \
		>"${WORK}/tds/verified.json.out" 2>/dev/null; then
		fail "SQL Server verify-full is unsupported"
	elif grep -q '"code":"E_UNSUPPORTED"' "${WORK}/tds/verified.json.out"; then
		pass "SQL Server verify-full is unsupported"
	else
		fail "SQL Server verify-full is unsupported" "$(cat "${WORK}/tds/verified.json.out")"
	fi
else
	skip "SQL Server (no server on ${TDS_HOST}:${TDS_PORT})"
fi

printf '\n%d passed, %d failed, %d skipped\n' "${PASS}" "${FAIL}" "${SKIP}"
[[ "${FAIL}" -eq 0 ]]
