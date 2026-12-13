#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  run-localization-tests.sh -- compile and run the CLI localization tests.
#
#  Foundation only: no framework build, no simulator, and no XCTest bundle.
#  The registry is passed to the test binary as its first argument.

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly BUILD_DIR="${TMPDIR:-/tmp}/mad-localization-tests.$$"

mkdir -p "${BUILD_DIR}"
trap 'rm -rf "${BUILD_DIR}"' EXIT

# The tests deliberately exercise the environment search path, so start clean.
unset MAD_CLI_MESSAGES

xcrun --sdk macosx clang \
	-fobjc-arc \
	-Wall -Wextra \
	-I "${REPO_ROOT}/CLI/Source/Core" \
	"${REPO_ROOT}/CLI/Source/Core/MADCLILocalization.m" \
	"${SCRIPT_DIR}/LocalizationTests.m" \
	-framework Foundation \
	-o "${BUILD_DIR}/localization-tests"

"${BUILD_DIR}/localization-tests" "${REPO_ROOT}/CLI/Resources/Messages.json"
