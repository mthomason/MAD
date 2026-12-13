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
TDS_HOST="${MAD_TDS_TEST_HOST:-127.0.0.1}"
TDS_PORT="${MAD_TDS_TEST_PORT:-1433}"
TDS_USER="${MAD_TDS_TEST_USER:-sa}"
TDS_PASSWORD="${MAD_TDS_TEST_PASSWORD:-Root1@Root2}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mad-live-tests.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
PASS=0; FAIL=0; SKIP=0
pass() { PASS=$((PASS+1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf 'FAIL %s\n' "$1"; shift; for l in "$@"; do printf '     %s\n' "$l"; done; }
skip() { SKIP=$((SKIP+1)); printf 'skip %s\n' "$1"; }

reachable() { nc -z "$1" "$2" >/dev/null 2>&1; }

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
		printf '{"user":"%s","password":"%s"}\n' "${PG_USER}" "${PG_PASSWORD}" \
			| "${MAD}" refresh "${WORK}/pg/pgdoc.mad" --host "${PG_HOST}" --port "${PG_PORT}" \
				--database chinook --transport prefer --credentials-stdin --expect-endpoint "${PG_FPR}" --json \
				>"${WORK}/pg/refresh.json" 2>"${WORK}/pg/refresh.err"
		if [[ $? -eq 0 ]] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["ok"] and d["attempt"]["status"]=="ok"' "${WORK}/pg/refresh.json"; then
			pass "report refresh endpoint override"
		else
			fail "report refresh endpoint override" "$(cat "${WORK}/pg/refresh.err")"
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
