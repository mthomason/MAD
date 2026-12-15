#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  build-tools.sh -- compile the payroll lab's native macOS tools against the
#  frameworks built by ./Mac/build.sh.  Run that first when the engine changes.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
APP_FRAMEWORKS="${MAD_PAYROLL_FRAMEWORKS:-${REPO_ROOT}/Mac/build/MAD Designer.app/Contents/Frameworks}"
BUILD_DIR="${SCRIPT_DIR}/build"

if [[ ! -d "${APP_FRAMEWORKS}" ]]; then
	echo "Missing ${APP_FRAMEWORKS}. Run ./Mac/build.sh first." >&2
	exit 1
fi

mkdir -p "${BUILD_DIR}"

FRAMEWORKS=(
	MADFoundation MADDataStructures MADCocoaExtensions MADFileManager MADAPI
	MADSqlite3 MADTds MADTdsClient MADMySQL MADPostgres MADBarcodes MAD
)

framework_flags() {
	local framework
	for framework in "${FRAMEWORKS[@]}"; do
		printf -- '-framework %s ' "${framework}"
	done
}

build_maker() {
	local output="${BUILD_DIR}/mad-payroll-sample-maker"
	echo "Compiling mad-payroll-sample-maker..."
	# shellcheck disable=SC2046
	xcrun --sdk macosx clang \
		-fobjc-arc -g -O0 -target arm64-apple-macos12.0 \
		-F "${APP_FRAMEWORKS}" \
		$(framework_flags) \
		-framework Cocoa -framework CoreData -framework Quartz \
		-framework WebKit -framework UniformTypeIdentifiers -framework Security \
		-Wl,-rpath,"${APP_FRAMEWORKS}" \
		"${SCRIPT_DIR}/Tools/MADPayrollSampleMaker.m" \
		-o "${output}"
	codesign --force --sign - "${output}"
	echo "Built ${output}"
}

build_harness() {
	local output="${BUILD_DIR}/mad-payroll-lab-harness"
	echo "Compiling mad-payroll-lab-harness..."
	local cli_sources
	cli_sources="$(find "${REPO_ROOT}/CLI/Source" -name '*.m' -type f ! -name 'main.m' | sort)"
	local cli_extra=(
		"${REPO_ROOT}/MADDesigner/Source/MADColorTransformer.m"
		"${REPO_ROOT}/MADDesigner/Source/MADLocaleTransformer.m"
		"${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition/MADPngImageTransformer.m"
		"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreConverter.m"
		"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreLegacyConverter.m"
	)
	# shellcheck disable=SC2046,SC2086
	xcrun --sdk macosx clang \
		-fobjc-arc -g -O0 -target arm64-apple-macos12.0 \
		-I "${REPO_ROOT}/CLI/Source" \
		-I "${REPO_ROOT}/CLI/Source/Core" \
		-I "${REPO_ROOT}/CLI/Source/Commands" \
		-I "${REPO_ROOT}/CLI/Source/Output" \
		-I "${REPO_ROOT}/CLI/Source/Credentials" \
		-I "${REPO_ROOT}/CLI/Source/Authoring" \
		-I "${REPO_ROOT}/MAD/Source" \
		-I "${REPO_ROOT}/MAD/Source/MADQL" \
		-I "${REPO_ROOT}/MADDesigner/Source" \
		-I "${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy" \
		-I "${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition" \
		-F "${APP_FRAMEWORKS}" \
		$(framework_flags) \
		-framework Cocoa -framework CoreData -framework Quartz \
		-framework WebKit -framework UniformTypeIdentifiers -framework Security \
		-Wl,-rpath,"${APP_FRAMEWORKS}" \
		"${SCRIPT_DIR}/Tools/MADPayrollLabHarness.m" \
		${cli_sources} \
		"${cli_extra[@]}" \
		-o "${output}"
	codesign --force --sign - "${output}"
	echo "Built ${output}"
}

build_appcheck() {
	local output="${BUILD_DIR}/mad-payroll-app-check"
	echo "Compiling mad-payroll-app-check..."
	local app_sources=(
		"${REPO_ROOT}/Mac/Source/MADMacDocument.m"
		"${REPO_ROOT}/Mac/Source/MADMacDocumentController.m"
		"${REPO_ROOT}/Mac/Source/MADMacWindowController.m"
		"${REPO_ROOT}/Mac/Source/MADMacConnectionWindowController.m"
		"${REPO_ROOT}/Mac/Source/MADMacQueryViewController.m"
		"${REPO_ROOT}/Mac/Source/MADMacDesignerViewController.m"
		"${REPO_ROOT}/Mac/Source/MADMacDesignerCanvasView.m"
		"${REPO_ROOT}/Mac/Source/MADMacViewerViewController.m"
		"${REPO_ROOT}/Mac/Source/MADMacTipBar.m"
		"${REPO_ROOT}/MADDesigner/Source/MADColorTransformer.m"
		"${REPO_ROOT}/MADDesigner/Source/MADLocaleTransformer.m"
		"${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition/MADPngImageTransformer.m"
		"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreConverter.m"
		"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreLegacyConverter.m"
	)
	# shellcheck disable=SC2046
	xcrun --sdk macosx clang \
		-fobjc-arc -g -O0 -target arm64-apple-macos12.0 \
		-I "${REPO_ROOT}/Mac/Source" \
		-I "${REPO_ROOT}/MAD/Source" \
		-I "${REPO_ROOT}/MAD/Source/sql" \
		-I "${REPO_ROOT}/MAD/Source/rptq" \
		-I "${REPO_ROOT}/MAD/Source/rptq/autogen" \
		-I "${REPO_ROOT}/MAD/Source/rptq/store" \
		-I "${REPO_ROOT}/MAD/Source/paper" \
		-I "${REPO_ROOT}/MAD/Source/model" \
		-I "${REPO_ROOT}/MADDesigner/Source" \
		-I "${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy" \
		-I "${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition" \
		-F "${APP_FRAMEWORKS}" \
		$(framework_flags) \
		-framework Cocoa -framework CoreData -framework Quartz \
		-framework WebKit -framework UniformTypeIdentifiers -framework Security \
		-Wl,-rpath,"${APP_FRAMEWORKS}" \
		"${SCRIPT_DIR}/Tools/MADPayrollAppCheck.m" \
		"${app_sources[@]}" \
		-o "${output}"
	codesign --force --sign - "${output}"
	echo "Built ${output}"
}

if [[ $# -eq 0 || "${1:-}" == "maker" || "${1:-}" == "all" ]]; then
	build_maker
fi
if [[ $# -eq 0 || "${1:-}" == "harness" || "${1:-}" == "all" ]]; then
	build_harness
fi
if [[ $# -eq 0 || "${1:-}" == "appcheck" || "${1:-}" == "all" ]]; then
	build_appcheck
fi
