#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  build.sh -- the Linux entry point (docs/developers/build/linux.md §9).
#
#  Builds the toolchain image, compiles the ten headless frameworks and the `mad`
#  CLI inside it, and runs the Linux tests.  The runtime image is the CLI
#  deliverable: `mad` on PATH, the libraries it links, and the Sqlite3 sample
#  database -- no compiler, sources or test binaries.  `--verify` runs the CLI
#  end to end against the checked-in fixtures and their pinned digests.
#
#  Usage:
#    build.sh                 build the build image, run the tests
#    build.sh --test          run the tests in the existing build image
#    build.sh --runtime       build the runtime image (mad-cli:latest)
#    build.sh --verify        build the runtime image, then verify the CLI in it
#    build.sh --live          --verify, plus the three live database refreshes
#    build.sh --probe         run only the toolchain probe, with its report
#    build.sh --info          print clang and gnustep-config from the image
#    build.sh --shell         interactive shell in the build image
#    build.sh --toolchain     build only the toolchain image (the cache base)
#    build.sh --rebuild       rebuild the images without cache
#    build.sh --clean         remove the build, toolchain and runtime images
#    build.sh --platform P    docker --platform (default: native)
#    build.sh --in-image S    internal: configure | build | test | probe
#
#  The docker CLI is found on PATH or at Docker Desktop's bundle, and the build
#  context is the repo root (.dockerignore keeps it to the sources).

set -euo pipefail

LINUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${LINUX_DIR}/.." && pwd)"
. "${LINUX_DIR}/lib/common.sh"

IMAGE="${MAD_LINUX_IMAGE:-mad-linux:phase-b}"
TOOLCHAIN_IMAGE="${MAD_LINUX_TOOLCHAIN_IMAGE:-mad-linux-toolchain:1}"
RUNTIME_IMAGE="${MAD_LINUX_RUNTIME_IMAGE:-mad-cli:latest}"
BUILD_DIR="${LINUX_DIR}/build"

MODE=all
REBUILD=0
PLATFORM="${MAD_LINUX_PLATFORM:-}"

build_identity_args=()

set_build_identity_args() { # the Docker context has no .git; pass the identity in
	local commit count dirty
	commit="$(git -C "${REPO_ROOT}" rev-parse HEAD 2>/dev/null || echo unknown)"
	count="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
	if [[ -n "$(git -C "${REPO_ROOT}" status --porcelain 2>/dev/null || true)" ]]; then
		dirty=true
	else
		dirty=false
	fi
	build_identity_args=(--build-arg "MAD_SOURCE_COMMIT=${commit}"
		--build-arg "MAD_BUILD_NUMBER=${count}"
		--build-arg "MAD_SOURCE_DIRTY=${dirty}")
}

usage() { # -> prints the header comment
	sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

setup_docker_path() { # put Docker Desktop's bundle on PATH when the CLI is elsewhere
	local bundled_dir="/Applications/Docker.app/Contents/Resources/bin"
	if [[ -x "${bundled_dir}/docker" ]]; then
		# Not just the CLI: docker-credential-desktop lives beside it and the
		# CLI looks for that on PATH.
		PATH="${bundled_dir}:${PATH}"
		export PATH
	fi
}

docker_bin() { # -> echoes the docker command to use
	command -v docker >/dev/null 2>&1 || die "docker not found (PATH or Docker Desktop's bundle)"
	echo docker
}

build_image() { # build the build-stage image
	local db args=()
	db="$(docker_bin)"
	set_build_identity_args
	# --target build is required: the runtime stage is the Dockerfile's last
	# stage, so without it the default target would be the CLI deliverable.
	args=(build -f "${LINUX_DIR}/Dockerfile" --target build)
	if [[ "${REBUILD}" == "1" ]]; then args+=(--no-cache); fi
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	args+=("${build_identity_args[@]}")
	log "build ${IMAGE} (build stage)"
	( cd "${REPO_ROOT}" && "${db}" "${args[@]}" -t "${IMAGE}" . )
}

build_toolchain_image() { # build the toolchain-stage image only
	local db args=()
	db="$(docker_bin)"
	args=(build -f "${LINUX_DIR}/Dockerfile" --target toolchain)
	if [[ "${REBUILD}" == "1" ]]; then args+=(--no-cache); fi
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	log "build ${TOOLCHAIN_IMAGE} (toolchain stage)"
	( cd "${REPO_ROOT}" && "${db}" "${args[@]}" -t "${TOOLCHAIN_IMAGE}" . )
}

build_runtime_image() { # build the runtime stage: the `mad` deliverable
	local db args=()
	db="$(docker_bin)"
	set_build_identity_args
	args=(build -f "${LINUX_DIR}/Dockerfile" --target runtime)
	if [[ "${REBUILD}" == "1" ]]; then args+=(--no-cache); fi
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	args+=("${build_identity_args[@]}")
	log "build ${RUNTIME_IMAGE} (runtime stage)"
	( cd "${REPO_ROOT}" && "${db}" "${args[@]}" -t "${RUNTIME_IMAGE}" . )
}

run_verify() { # build the runtime image, then run the CLI end-to-end checks in it
	local db args=() expected_revision
	db="$(docker_bin)"
	build_runtime_image
	# The image's revision is the host's commit count.  Assert it exactly so a
	# shallow checkout (which counts 1) cannot pass as a release image.
	expected_revision="r$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
	log "verify ${RUNTIME_IMAGE} (${expected_revision})"
	args=(run --rm)
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	# The repo is mounted read-only: the verification writes only to /tmp.
	"${db}" "${args[@]}" --entrypoint bash \
		-e "MAD_EXPECTED_REVISION=${expected_revision}" \
		-v "${REPO_ROOT}:/repo:ro" \
		"${RUNTIME_IMAGE}" /repo/Linux/verify-cli.sh
}

run_live() { # build the runtime image, then run verify-cli.sh --live beside the DB containers
	local db args=() expected_revision network container
	local mysql_container="${MAD_LIVE_MYSQL_CONTAINER:-mad-mysql}"
	local postgres_container="${MAD_LIVE_POSTGRES_CONTAINER:-mad-postgres}"
	local tds_container="${MAD_LIVE_TDS_CONTAINER:-mad-mssql}"
	network="${MAD_LIVE_NETWORK:-mad-live}"
	db="$(docker_bin)"
	build_runtime_image
	for container in "${mysql_container}" "${postgres_container}" "${tds_container}"; do
		"${db}" inspect "${container}" >/dev/null 2>&1 || die \
			"the test database container '${container}' is not running; start the standard databases with TestDatabase/test-databases.sh"
	done
	"${db}" network inspect "${network}" >/dev/null 2>&1 || "${db}" network create "${network}" >/dev/null
	# Attaching an already-attached container is a harmless "already exists".
	for container in "${mysql_container}" "${postgres_container}" "${tds_container}"; do
		"${db}" network connect "${network}" "${container}" >/dev/null 2>&1 || true
	done
	expected_revision="r$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
	log "live ${RUNTIME_IMAGE} (${expected_revision}) on network ${network}"
	args=(run --rm --network "${network}")
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	# Hosts default to the container names on the shared network; ports are the
	# containers' own ports, not the host-published ones.  Every value can be
	# overridden for another arrangement.
	"${db}" "${args[@]}" --entrypoint bash \
		-e "MAD_EXPECTED_REVISION=${expected_revision}" \
		-e "MAD_MYSQL_TEST_HOST=${MAD_LIVE_MYSQL_HOST:-${mysql_container}}" \
		-e "MAD_MYSQL_TEST_PORT=${MAD_LIVE_MYSQL_PORT:-3306}" \
		-e "MAD_MYSQL_TEST_DATABASE=${MAD_LIVE_MYSQL_DATABASE:-employees}" \
		-e "MAD_MYSQL_TEST_USER=${MAD_LIVE_MYSQL_USER:-root}" \
		-e "MAD_MYSQL_TEST_PASSWORD=${MAD_LIVE_MYSQL_PASSWORD:-root}" \
		-e "MAD_PG_TEST_HOST=${MAD_LIVE_PG_HOST:-${postgres_container}}" \
		-e "MAD_PG_TEST_PORT=${MAD_LIVE_PG_PORT:-5432}" \
		-e "MAD_PG_TEST_DATABASE=${MAD_LIVE_PG_DATABASE:-chinook}" \
		-e "MAD_PG_TEST_USER=${MAD_LIVE_PG_USER:-mad}" \
		-e "MAD_PG_TEST_PASSWORD=${MAD_LIVE_PG_PASSWORD:-mad_test_pw}" \
		-e "MAD_TDS_TEST_HOST=${MAD_LIVE_TDS_HOST:-${tds_container}}" \
		-e "MAD_TDS_TEST_PORT=${MAD_LIVE_TDS_PORT:-1433}" \
		-e "MAD_TDS_TEST_DATABASE=${MAD_LIVE_TDS_DATABASE:-AdventureWorksLT2022}" \
		-e "MAD_TDS_TEST_USER=${MAD_LIVE_TDS_USER:-sa}" \
		-e "MAD_TDS_TEST_PASSWORD=${MAD_LIVE_TDS_PASSWORD:-Root1@Root2}" \
		-e "MAD_MYSQL_SAMPLE_PASSWORD=${MAD_MYSQL_SAMPLE_PASSWORD:-}" \
		-e "MAD_PG_SAMPLE_PASSWORD=${MAD_PG_SAMPLE_PASSWORD:-}" \
		-e "MAD_TDS_SAMPLE_PASSWORD=${MAD_TDS_SAMPLE_PASSWORD:-}" \
		-v "${REPO_ROOT}:/repo:ro" \
		"${RUNTIME_IMAGE}" /repo/Linux/verify-cli.sh --live
}

run_image() { # [command...] -> docker run --rm IMAGE command...
	local db args=()
	db="$(docker_bin)"
	args=(run --rm)
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	"${db}" "${args[@]}" "${IMAGE}" "$@"
}

run_shell() { # interactive shell in the build image
	local db args=()
	db="$(docker_bin)"
	args=(run --rm -it)
	if [[ -n "${PLATFORM}" ]]; then args+=(--platform "${PLATFORM}"); fi
	"${db}" "${args[@]}" "${IMAGE}" bash
}

clean_images() { # remove the build, toolchain and runtime images
	local db
	db="$(docker_bin)"
	"${db}" image rm -f "${IMAGE}" "${TOOLCHAIN_IMAGE}" "${RUNTIME_IMAGE}" || true
	echo "OK linux-phase-b: images removed"
}

in_image_configure() {
	cmake -S "${LINUX_DIR}" -B "${BUILD_DIR}" -DCMAKE_BUILD_TYPE=Debug
}

in_image_build() {
	in_image_configure
	cmake --build "${BUILD_DIR}" -j"$(nproc)"
	echo "OK linux-phase-b: subset built"
}

in_image_test() {
	local out clean rc=0 needs reports report_rc=0
	# -V so every executable's MADTEST/REPORT/NEED lines are in the capture;
	# ctest prefixes test output with "<number>: ", stripped here before
	# parsing.  Only the summaries are printed when everything passes.
	out="$(ctest --test-dir "${BUILD_DIR}" -V -j"$(nproc)" 2>&1)" || rc=$?
	clean="$(printf '%s\n' "${out}" | sed 's/^[[:space:]]*[0-9][0-9]*: //')"
	if [[ "${rc}" != "0" ]]; then
		# Report only the failing suites' bounded diagnostics (assertions,
		# exceptions, crash tails, missing logs) with their CTest IDs.  The
		# helper prefers CTest's LastTest.log when present; its own failure
		# must not replace the original test exit status.
		printf '%s\n' "${out}" | bash "${LINUX_DIR}/ctest-failure-report.sh" \
			--transcript - --log-dir "${BUILD_DIR}/Testing/Temporary" || report_rc=$?
		if [[ "${report_rc}" != "0" ]]; then
			echo "WARN: ctest failure report helper exited ${report_rc}"
		fi
		echo "FAIL linux-phase-b: tests failed (exit ${rc})"
		return "${rc}"
	fi
	printf '%s\n' "${clean}" | grep '^MADTEST ' | sort || true
	printf '%s\n' "${clean}" | grep '^NEED:' | sort || true
	printf '%s\n' "${clean}" | grep -oE '[0-9]+% tests passed[^.]*' | tail -1 || true
	needs="$(printf '%s\n' "${clean}" | sed -n 's/^MADTEST .* needs=\([0-9]*\).*/\1/p' | awk '{n+=$1} END{print n+0}')"
	reports="$(printf '%s\n' "${clean}" | grep -c '^REPORT ' || true)"
	echo "OK linux-phase-b: ${needs} need(s), ${reports} report item(s)"
}

in_image_probe() {
	[[ -x "${BUILD_DIR}/ToolchainProbe" ]] || die "probe not built; run build.sh --in-image build first"
	"${BUILD_DIR}/ToolchainProbe"
}

parse_args() {
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--test) MODE=test ;;
			--runtime) MODE=runtime ;;
			--verify) MODE=verify ;;
			--live) MODE=live ;;
			--probe) MODE=probe ;;
			--info) MODE=info ;;
			--shell) MODE=shell ;;
			--toolchain) MODE=toolchain ;;
			--clean) MODE=clean ;;
			--rebuild) REBUILD=1 ;;
			--platform)
				shift
				PLATFORM="${1:-}"
				[[ -n "${PLATFORM}" ]] || die "--platform needs a value"
				;;
			--in-image)
				shift
				MODE="in-image:${1:-}"
				;;
			-h | --help)
				usage
				exit 0
				;;
			*) die "unknown option: $1 (try --help)" ;;
		esac
		shift
	done
}

main() {
	parse_args "$@"
	setup_docker_path
	case "${MODE}" in
		all)
			build_image
			run_image
			;;
		test) run_image ;;
		runtime) build_runtime_image ;;
		verify) run_verify ;;
		live) run_live ;;
		probe) run_image bash Linux/build.sh --in-image probe ;;
		info)
			run_image sh -c 'clang --version | head -1; echo; gnustep-config --objc-flags; echo; gnustep-config --base-libs'
			;;
		shell) run_shell ;;
		toolchain) build_toolchain_image ;;
		clean) clean_images ;;
		in-image:configure) in_image_configure ;;
		in-image:build) in_image_build ;;
		in-image:test) in_image_test ;;
		in-image:probe) in_image_probe ;;
		*) die "unknown mode: ${MODE} (try --help)" ;;
	esac
}

main "$@"
