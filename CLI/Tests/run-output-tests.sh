#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-output-tests.sh -- compile and run the CLI row/table writer tests.
#
#  The layer is Foundation-only, so the test links no MAD framework: it compiles
#  MADQueryResult.m and the two output sources directly.  Run from anywhere;
#  the temporary directory is removed on exit.

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mad-cli-output-tests.XXXXXX")"
readonly TEST_BINARY="${BUILD_DIR}/output-writer-tests"

trap 'rm -rf "${BUILD_DIR}"' EXIT

# MADQueryResult.m uses the exact-decimal helpers in MADFoundation; this test
# compiles that implementation directly instead of linking the framework, so
# expose the MADFoundation headers through a tiny include shim.
mkdir -p "${BUILD_DIR}/include"
ln -s "${REPO_ROOT}/MADFoundation/Source" "${BUILD_DIR}/include/MADFoundation"

xcrun --sdk macosx clang \
	-fobjc-arc \
	-fblocks \
	-g -O0 \
	-Wall -Wextra -Werror \
	-I "${REPO_ROOT}/MAD/Source" \
	-I "${BUILD_DIR}/include" \
	-I "${REPO_ROOT}/CLI/Source/Output" \
	-framework Foundation \
	"${REPO_ROOT}/MADFoundation/Source/MADDataType.m" \
	"${REPO_ROOT}/MAD/Source/MADQL/MADQueryResult.m" \
	"${REPO_ROOT}/CLI/Source/Output/MADCLIRowOutput.m" \
	"${REPO_ROOT}/CLI/Source/Output/MADCLITableWriter.m" \
	"${SCRIPT_DIR}/OutputWriterTests.m" \
	-o "${TEST_BINARY}"

"${TEST_BINARY}"
