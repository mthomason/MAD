#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  payroll-lab.sh -- one opt-in entry point for the payroll composition lab.
#
#  Provisions the isolated payroll fixtures on the three pinned test servers
#  plus a second PostgreSQL container (same pinned image, own volume, loopback
#  port), seeds deterministic data from the pinned employees dataset, verifies
#  the loads, and cleans up only this lab's owned resources.  It never changes
#  stock sample data, stock logins, personal credential stores, or unrelated
#  containers.
#
#  Usage:
#    payroll-lab.sh <action> [options]
#
#  Actions:
#    up            start the stock servers and the lab PostgreSQL; create lab
#                  databases, read-only roles, marker tables and empty tables
#    seed          generate deterministic fixtures/expected results and load
#                  them into the live servers (--scale small|large; default small)
#    verify        verify live table contents and role isolation against the
#                  recipe oracle (--scale; default the seeded scale)
#    status        show container, volume, state and scale status
#    credentials   print lab endpoints and usernames (--show-secrets for the
#                  disposable local-lab passwords)
#    samples       build the portable all-SQLite and live .mad samples
#    madql         run the nested/WITH MADQL acceptance checks
#    tests         run the credential, timing, cache-boundary and failure checks
#    bench         run the opt-in payroll benchmarks
#    down          stop the owned lab PostgreSQL container (keeps the volume);
#                  the stock servers stay as test-databases.sh left them
#    cleanup       drop every lab database/role/login, remove the owned lab
#                  PostgreSQL container/volume, and remove .state/credentials.json
#                  (--keep-state keeps that credential state; generated SQLite
#                  fixtures, samples and expected files are always kept)
#    reset         alias for cleanup
#    help          show this text
#
#  Options:
#    --scale small|large      dataset scale for seed / verify / samples / tests
#    --show-secrets           credentials action: print the disposable passwords
#    --keep-state             cleanup: keep .state/credentials.json (generated
#                             fixtures/samples/expected files are always kept)
#    --state DIR              override the lab state directory
#    --docker PATH            override the docker binary
#
#  Environment:
#    MAD_PAYROLL_PYTHON       Python 3 executable (default: python3, then python)
#    MAD_PAYROLL_STATE        alternative to --state
#    MAD_PAYROLL_DOCKER       alternative to --docker
#    MAD_PAYROLL_PG_B_PORT    preferred loopback port for the second PostgreSQL
#
#  On Windows run this through TestDatabase/payroll/payroll-lab.ps1 (Git Bash
#  is required).  Ordinary PR checks do not run this script.
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TESTDB="${REPO_ROOT}/TestDatabase/test-databases.sh"

die() { echo "error: $*" >&2; exit 1; }
log() { echo "[payroll-lab] $*"; }
usage() {
	awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

find_python() {
	if [ -n "${MAD_PAYROLL_PYTHON:-}" ]; then
		if command -v "${MAD_PAYROLL_PYTHON}" >/dev/null 2>&1 || [ -x "${MAD_PAYROLL_PYTHON}" ]; then
			echo "${MAD_PAYROLL_PYTHON}"
			return
		fi
		die "MAD_PAYROLL_PYTHON points at an unavailable executable: ${MAD_PAYROLL_PYTHON}"
	fi
	if command -v python3 >/dev/null 2>&1; then
		echo "python3"
		return
	fi
	if command -v python >/dev/null 2>&1; then
		echo "python"
		return
	fi
	die "Python 3 is required (python3 not found; see TestDatabase/payroll/README.md)"
}

require_docker() {
	command -v "${DOCKER_BIN}" >/dev/null 2>&1 || die "docker not found (start Docker Desktop with Linux containers)"
	"${DOCKER_BIN}" info >/dev/null 2>&1 || die "the Docker daemon is not running"
}

PYTHON_BIN="$(find_python)"
DOCKER_BIN="${MAD_PAYROLL_DOCKER:-docker}"
STATE_DIR="${MAD_PAYROLL_STATE:-${SCRIPT_DIR}/.state}"

ACTION="${1:-}"
if [ -z "${ACTION}" ]; then
	usage
	exit 1
fi
shift || true

SCALE=""
SHOW_SECRETS=""
KEEP_STATE=""
PDF_MAX_ROWS=""

while [ $# -gt 0 ]; do
	case "$1" in
		--scale)
			[ $# -ge 2 ] || die "--scale needs small or large"
			SCALE="$2"
			shift 2
			;;
		--scale=*)
			SCALE="${1#--scale=}"
			shift
			;;
		--state)
			[ $# -ge 2 ] || die "--state needs a directory"
			STATE_DIR="$2"
			shift 2
			;;
		--state=*)
			STATE_DIR="${1#--state=}"
			shift
			;;
		--docker)
			[ $# -ge 2 ] || die "--docker needs a path"
			DOCKER_BIN="$2"
			shift 2
			;;
		--show-secrets)
			SHOW_SECRETS="--show-secrets"
			shift
			;;
		--keep-state)
			KEEP_STATE="--keep-state"
			shift
			;;
		--pdf-max-rows)
			[ $# -ge 2 ] || die "--pdf-max-rows needs a number"
			PDF_MAX_ROWS="$2"
			shift 2
			;;
		--pdf-max-rows=*)
			PDF_MAX_ROWS="${1#--pdf-max-rows=}"
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			die "unknown option '$1' (try 'payroll-lab.sh help')"
			;;
	esac
done

case "${ACTION}" in
	help|-h|--help)
		usage
		;;
	up)
		require_docker
		log "starting the pinned stock test servers"
		bash "${TESTDB}" up
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" up \
			--state "${STATE_DIR}" --docker "${DOCKER_BIN}"
		;;
	seed)
		require_docker
		if [ -z "${SCALE}" ]; then SCALE="small"; fi
		case "${SCALE}" in small|large) ;; *) die "--scale must be small or large" ;; esac
		trap 'echo "[payroll-lab] interrupted; cleaning up owned lab resources" >&2; \
			"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" cleanup --state "${STATE_DIR}" --docker "${DOCKER_BIN}" >/dev/null 2>&1 || true; \
			exit 130' INT TERM
		log "seeding scale ${SCALE}"
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" seed \
			--state "${STATE_DIR}" --scale "${SCALE}" --docker "${DOCKER_BIN}"
		trap - INT TERM
		;;
	verify)
		require_docker
		if [ -n "${SCALE}" ]; then
			"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" verify \
				--state "${STATE_DIR}" --scale "${SCALE}" --docker "${DOCKER_BIN}"
		else
			"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" verify \
				--state "${STATE_DIR}" --docker "${DOCKER_BIN}"
		fi
		;;
	status)
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" status \
			--state "${STATE_DIR}" --docker "${DOCKER_BIN}"
		;;
	credentials)
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" credentials \
			--state "${STATE_DIR}" ${SHOW_SECRETS}
		;;
	samples)
		require_docker
		if [ -z "${SCALE}" ]; then SCALE="small"; fi
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_samples.py" build \
			--state "${STATE_DIR}" --scale "${SCALE}" --docker "${DOCKER_BIN}"
		;;
	madql)
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_madql.py" verify \
			--state "${STATE_DIR}" --scale "${SCALE:-small}" --docker "${DOCKER_BIN}"
		;;
	tests)
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_harness.py" run \
			--state "${STATE_DIR}" --scale "${SCALE:-small}" --docker "${DOCKER_BIN}"
		;;
	bench)
		bench_args=("run" "--state" "${STATE_DIR}" "--scale" "${SCALE:-small}" "--docker" "${DOCKER_BIN}")
		if [ -n "${PDF_MAX_ROWS}" ]; then bench_args+=("--pdf-max-rows" "${PDF_MAX_ROWS}"); fi
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_bench.py" "${bench_args[@]}"
		;;
	down)
		require_docker
		if [ "$("${DOCKER_BIN}" inspect --format '{{index .Config.Labels "mad.lab.owner"}}' mad-payroll-pg-b 2>/dev/null || true)" = "mad-payroll-lab" ]; then
			log "stopping owned lab PostgreSQL container"
			if ! "${DOCKER_BIN}" stop mad-payroll-pg-b >/dev/null 2>&1; then
				die "could not stop the owned lab PostgreSQL container"
			fi
		else
			log "no owned lab PostgreSQL container to stop"
		fi
		;;
	cleanup|reset)
		"${PYTHON_BIN}" "${SCRIPT_DIR}/lib/payroll_live.py" cleanup \
			--state "${STATE_DIR}" --docker "${DOCKER_BIN}" ${KEEP_STATE}
		;;
	*)
		die "unknown action '${ACTION}' (try 'payroll-lab.sh help')"
		;;
esac
