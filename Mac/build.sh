#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  Mac/build.sh -- Build, bundle, test, and package the native macOS MAD Designer app.
#
#  Usage:
#    ./Mac/build.sh                     build frameworks + MAD Designer.app
#    ./Mac/build.sh --no-frameworks     build only MAD Designer.app (fresh products required)
#    ./Mac/build.sh --smoke-test        build and run the end-to-end macOS smoke suite
#    ./Mac/build.sh --package           build and create MAD-Designer-macOS.zip + .dmg
#    ./Mac/build.sh --cli               build the native mad command-line tool
#    ./Mac/build.sh --cli --install-cli DIR
#                                       install it under DIR (bin/, lib/, share/)
#

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly BUILD_DIR="${SCRIPT_DIR}/build"
readonly APP_NAME="MAD Designer"
readonly APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
readonly CONTENTS_DIR="${APP_BUNDLE}/Contents"
readonly MACOS_DIR="${CONTENTS_DIR}/MacOS"
readonly FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
readonly RESOURCES_DIR="${CONTENTS_DIR}/Resources"

readonly DEFAULT_DD="${HOME}/Library/Developer/Xcode/DerivedData/Reports-cozeiyczmvgrbeapplwfuygymqci"
readonly DERIVED_DATA="${MAD_DERIVED_DATA:-${DEFAULT_DD}}"
readonly PRODUCTS="${DERIVED_DATA}/Build/Products/Debug"
readonly DEPLOYMENT_TARGET="12.0"

readonly FRAMEWORKS=(
	MADFoundation
	MADDataStructures
	MADCocoaExtensions
	MADFileManager
	MADAPI
	MADSqlite3
	MADTds
	MADTdsClient
	MADMySQL
	MADPostgres
	MADBarcodes
	MAD
)

readonly TRANSFORMERS=(
	"${REPO_ROOT}/MADDesigner/Source/MADColorTransformer.m"
	"${REPO_ROOT}/MADDesigner/Source/MADLocaleTransformer.m"
	"${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition/MADPngImageTransformer.m"
)

readonly LEGACY_SOURCES=(
	"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreConverter.m"
	"${REPO_ROOT}/MADDesigner/Source/MADStoreLegacy/MADStoreLegacyConverter.m"
)

framework_flags() {
	local fw
	for fw in "${FRAMEWORKS[@]}"; do
		printf -- '-framework %s ' "${fw}"
	done
}

build_frameworks() {
	echo "==> Ensuring macOS static libraries (Compressor)..."
	"${REPO_ROOT}/Compressor/build.sh" --verify --all --platforms macosx >/dev/null

	echo "==> Building 12 MAD frameworks for native macOS (arm64, macOS ${DEPLOYMENT_TARGET}+)..."
	local scheme
	for scheme in MADFoundation MADDataStructures MADCocoaExtensions MADFileManager MADAPI MADSqlite3 MADTdsClient MADMySQL MADPostgres MADBarcodes MAD; do
		echo "    - ${scheme}.framework"
		xcodebuild build \
			-workspace "${REPO_ROOT}/Reports.xcworkspace" \
			-scheme "${scheme}" \
			-destination 'platform=macOS,arch=arm64' \
			-derivedDataPath "${DERIVED_DATA}" \
			-quiet < /dev/null
	done
}

# Fail if a product in PRODUCTS is older than any relevant source/header/
# resource/project input of its framework (tests and build outputs excluded).
# Runs after build_frameworks() and before assembling the app or CLI, including
# --no-frameworks so stale reused products cannot be packaged.
check_framework_freshness() {
	echo "==> Verifying framework products are not older than their sources..."
	python3 -I "${REPO_ROOT}/scripts/dev/check_framework_freshness.py" \
		--repo "${REPO_ROOT}" --products "${PRODUCTS}"
}

assemble_app_bundle() {
	echo "==> Assembling ${APP_BUNDLE}..."
	rm -rf "${APP_BUNDLE}"
	mkdir -p "${MACOS_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"

	# 1. Info.plist
	sed \
		-e "s/\$(EXECUTABLE_NAME)/${APP_NAME}/g" \
		-e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.thomason.report.mac/g" \
		-e "s/\$(PRODUCT_NAME)/${APP_NAME}/g" \
		-e "s/\$(MACOSX_DEPLOYMENT_TARGET)/${DEPLOYMENT_TARGET}/g" \
		"${SCRIPT_DIR}/Resources/Info.plist" > "${CONTENTS_DIR}/Info.plist"

	# 1b. Version and build come from the manifest.  The tracked template stays
	# generic, and the built plist -- not the source -- carries the release numbers.
	local app_version app_build
	app_version="$(python3 -I "${REPO_ROOT}/scripts/dev/versions.py" --repo "${REPO_ROOT}" read macos_app_version)"
	app_build="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${app_version}" "${CONTENTS_DIR}/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${app_build}" "${CONTENTS_DIR}/Info.plist"

	# 2. Embed all 12 frameworks
	local fw
	for fw in "${FRAMEWORKS[@]}"; do
		if [[ ! -d "${PRODUCTS}/${fw}.framework" ]]; then
			echo "ERROR: Missing ${PRODUCTS}/${fw}.framework. Run ./Mac/build.sh without --no-frameworks first." >&2
			exit 1
		fi
		cp -R "${PRODUCTS}/${fw}.framework" "${FRAMEWORKS_DIR}/${fw}.framework"
	done

	# 3. Compile Core Data legacy model (MAD.xcdatamodeld -> MAD.momd)
	xcrun momc \
		"${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition/MAD.xcdatamodeld" \
		"${RESOURCES_DIR}/MAD.momd"

	# 3b. Bundle third-party license texts, notices, metadata, and icon
	cp -R "${REPO_ROOT}/ThirdParty/Licenses" "${RESOURCES_DIR}/Licenses"
	cp "${REPO_ROOT}/LICENSE" "${RESOURCES_DIR}/LICENSE"
	cp "${REPO_ROOT}/NOTICE" "${RESOURCES_DIR}/NOTICE"
	cp "${REPO_ROOT}/MADDesigner/Resources/Assets/MADMeta.plist" "${RESOURCES_DIR}/MADMeta.plist"
	# The generated identity sits beside it; About prefers it and falls back to
	# MADMeta only for the engine's static version.
	"${REPO_ROOT}/scripts/dev/build-info.sh" --format plist \
		--output "${RESOURCES_DIR}/MADBuildInfo.plist" \
		--frameworks-dir "${FRAMEWORKS_DIR}" \
		--app-version "${app_version}" --app-build "${app_build}"
	cp "${SCRIPT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
	cp "${REPO_ROOT}/docs/assets/mad-designer-macos-icon-512.png" "${RESOURCES_DIR}/AppIcon.png"

	# 3c. Compile the shared String Catalog into Contents/Resources/<lang>.lproj
	echo "==> Compiling localization catalog..."
	local catalog="${REPO_ROOT}/MADDesigner/Resources/Localizable.xcstrings"
	if [[ ! -f "${catalog}" ]]; then
		echo "ERROR: Missing ${catalog}." >&2
		exit 1
	fi
	xcrun xcstringstool compile "${catalog}" --output-directory "${RESOURCES_DIR}"

	# 4. Compile native AppKit executable
	echo "==> Compiling ${APP_NAME} (AppKit, arm64-apple-macos${DEPLOYMENT_TARGET})..."
	# shellcheck disable=SC2046
	xcrun --sdk macosx clang \
		-fobjc-arc \
		-g -O2 \
		-target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
		-I "${SCRIPT_DIR}/Source" \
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
		-F "${FRAMEWORKS_DIR}" \
		$(framework_flags) \
		-framework Cocoa \
		-framework CoreData \
		-framework Quartz \
		-framework WebKit \
		-framework UniformTypeIdentifiers \
		-Wl,-rpath,@executable_path/../Frameworks \
		"${SCRIPT_DIR}"/Source/*.m \
		"${TRANSFORMERS[@]}" \
		"${LEGACY_SOURCES[@]}" \
		-o "${MACOS_DIR}/${APP_NAME}"

	# 5b. The native command-line tool rides in the app bundle as well, so the
	# packaged application and a terminal install are the same build.
	echo "==> Compiling mad (native command line)..."
	local cli_sources
	cli_sources="$(find "${REPO_ROOT}/CLI/Source" -name '*.m' -type f | sort)"
	# shellcheck disable=SC2046,SC2086
	xcrun --sdk macosx clang \
		-fobjc-arc \
		-g -O2 \
		-target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
		-I "${PRODUCTS}/include" \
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
		-F "${FRAMEWORKS_DIR}" \
		$(framework_flags) \
		-framework CoreData \
		-framework CoreGraphics \
		-framework AppKit \
		-Wl,-rpath,@executable_path/../Frameworks \
		${cli_sources} \
		"${TRANSFORMERS[@]}" \
		"${LEGACY_SOURCES[@]}" \
		-o "${MACOS_DIR}/mad"
	cp "${REPO_ROOT}/CLI/Resources/Messages.json" "${RESOURCES_DIR}/Messages.json"
	cp "${RESOURCES_DIR}/MADBuildInfo.plist" "${MACOS_DIR}/MADBuildInfo.plist"

	# 6. Ad-hoc sign embedded frameworks and app bundle
	echo "==> Signing ${APP_BUNDLE}..."
	for fw in "${FRAMEWORKS[@]}"; do
		codesign --force --sign - "${FRAMEWORKS_DIR}/${fw}.framework"
	done
	codesign --force --deep --sign - "${APP_BUNDLE}"
}

run_smoke_test() {
	local smoke_bin="${BUILD_DIR}/mad-mac-smoke-test"
	echo "==> Compiling and running macOS smoke test against bundled frameworks..."
	# shellcheck disable=SC2046
	xcrun --sdk macosx clang \
		-fobjc-arc \
		-g -O0 \
		-target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
		-I "${SCRIPT_DIR}/Source" \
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
		-F "${FRAMEWORKS_DIR}" \
		$(framework_flags) \
		-framework Cocoa \
		-framework CoreData \
		-framework UniformTypeIdentifiers \
		-framework Quartz \
		-framework WebKit \
		-Wl,-rpath,"${FRAMEWORKS_DIR}" \
		-Wl,-sectcreate,__TEXT,__info_plist,"${CONTENTS_DIR}/Info.plist" \
		"${SCRIPT_DIR}/Tests/MADMacSmokeTest.m" \
		"${SCRIPT_DIR}/Source/MADMacAboutWindowController.m" \
		"${SCRIPT_DIR}/Source/MADMacDocumentController.m" \
		"${SCRIPT_DIR}/Source/MADMacAppDelegate.m" \
		"${SCRIPT_DIR}/Source/MADMacDocument.m" \
		"${SCRIPT_DIR}/Source/MADMacWindowController.m" \
		"${SCRIPT_DIR}/Source/MADMacConnectionWindowController.m" \
		"${SCRIPT_DIR}/Source/MADMacQueryViewController.m" \
		"${SCRIPT_DIR}/Source/MADMacDesignerViewController.m" \
		"${SCRIPT_DIR}/Source/MADMacViewerViewController.m" \
		"${SCRIPT_DIR}/Source/MADMacDesignerCanvasView.m" \
		"${SCRIPT_DIR}/Source/MADMacTipBar.m" \
		"${TRANSFORMERS[@]}" \
		"${LEGACY_SOURCES[@]}" \
		-o "${smoke_bin}"

	codesign --force --sign - "${smoke_bin}"
	"${smoke_bin}" "${APP_BUNDLE}" "${REPO_ROOT}"
}

package_release_artifacts() {
	local zip_out="${BUILD_DIR}/MAD-Designer-macOS.zip"
	local dmg_out="${BUILD_DIR}/MAD-Designer-macOS.dmg"
	local staging="${BUILD_DIR}/dmg-staging"

	echo "==> Creating release archive ${zip_out}..."
	rm -f "${zip_out}"
	ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${zip_out}"

	echo "==> Creating disk image ${dmg_out}..."
	rm -rf "${staging}" "${dmg_out}"
	mkdir -p "${staging}"
	cp -R "${APP_BUNDLE}" "${staging}/${APP_NAME}.app"
	ln -s /Applications "${staging}/Applications"
	hdiutil create \
		-volname "${APP_NAME}" \
		-srcfolder "${staging}" \
		-ov \
		-format UDZO \
		"${dmg_out}" >/dev/null
	rm -rf "${staging}"

	echo "==> Packaged:"
	ls -lh "${zip_out}" "${dmg_out}"
}

# The native command-line tool: the same CLI sources the simulator and Linux
# builds compile, linked against the macOS framework slices and MADHeadlessDocument.
assemble_cli() {
	# MAD_TEST_HOOKS=1 builds the separate opt-in test binary for signal fault
	# injection; ordinary builds never compile those hooks.
	local test_hook_flags=""
	local cli_dir="${BUILD_DIR}/mad-cli"
	if [[ "${MAD_TEST_HOOKS:-0}" != "0" && -n "${MAD_TEST_HOOKS:-}" ]]; then
		test_hook_flags="-DMAD_TEST_HOOKS=1"
		cli_dir="${BUILD_DIR}/mad-cli-test-hooks"
	fi
	local cli_bin="${cli_dir}/mad"
	local cli_frameworks="${cli_dir}/Frameworks"
	echo "==> Assembling the native mad command-line tool..."
	rm -rf "${cli_dir}"
	mkdir -p "${cli_dir}/Resources" "${cli_frameworks}"

	local hook_frameworks=""
	if [[ -n "${test_hook_flags}" ]]; then
		# The internal receipt-v3 writer and its document-execution hooks, and the
		# SQLite source-file metadata seam (BUG-112), are compiled only into this
		# separate test-hooks framework build.  Shipping products (built without
		# MAD_TEST_HOOKS) contain no hook API, seam or strings.
		local hooks_dd="${DERIVED_DATA}-test-hooks"
		local hooks_products="${hooks_dd}/Build/Products/Debug"
		echo "==> Building test-only MAD and MADSqlite3 frameworks (MAD_TEST_HOOKS=1)..."
		local hook_scheme
		for hook_scheme in MAD MADSqlite3; do
			xcodebuild build \
				-workspace "${REPO_ROOT}/Reports.xcworkspace" \
				-scheme "${hook_scheme}" \
				-destination 'platform=macOS,arch=arm64' \
				-derivedDataPath "${hooks_dd}" \
				GCC_PREPROCESSOR_DEFINITIONS='$(inherited) MAD_TEST_HOOKS=1' \
				-quiet < /dev/null
		done
		hook_frameworks="${hooks_products}"
	fi

	local fw
	for fw in "${FRAMEWORKS[@]}"; do
		local source_product="${PRODUCTS}/${fw}.framework"
		if [[ -n "${hook_frameworks}" && ( "${fw}" == "MAD" || "${fw}" == "MADSqlite3" ) ]]; then
			source_product="${hook_frameworks}/${fw}.framework"
		fi
		if [[ ! -d "${source_product}" ]]; then
			echo "ERROR: Missing ${source_product}. Run ./Mac/build.sh without --no-frameworks first." >&2
			exit 1
		fi
		cp -R "${source_product}" "${cli_frameworks}/${fw}.framework"
	done
	if [[ -n "${test_hook_flags}" ]]; then
		# Test-only writer header for the hook CLI/harness consumers; never
		# copied into a shipping framework or installed CLI.
		cp "${REPO_ROOT}/MAD/Source/MADReceiptV3Writer.h" \
			"${cli_frameworks}/MAD.framework/Headers/MADReceiptV3Writer.h"
	fi

	local cli_sources
	cli_sources="$(find "${REPO_ROOT}/CLI/Source" -name '*.m' -type f | sort)"

	if [[ -n "${test_hook_flags}" ]]; then
		# Test-only verified-delivery entry (R1.0D3B): the real CLI sources
		# plus a test main that provisions synthetic v3 publications and
		# attaches a trusted provider.  Never built by ordinary configurations.
		local harness_sources
		harness_sources="$(find "${REPO_ROOT}/CLI/Source" -name '*.m' -type f ! -name 'main.m' | sort)"
		xcrun --sdk macosx clang \
			-fobjc-arc -g -O2 ${test_hook_flags} \
			-target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
			-I "${PRODUCTS}/include" \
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
			-F "${cli_frameworks}" \
			$(framework_flags) \
			-framework CoreData \
			-framework CoreGraphics \
			-framework AppKit \
			-Wl,-rpath,@executable_path/Frameworks \
			${harness_sources} \
			"${REPO_ROOT}/CLI/Tests/MADVerifiedDeliveryHarness.m" \
			"${TRANSFORMERS[@]}" \
			"${LEGACY_SOURCES[@]}" \
			-o "${cli_dir}/mad-verified-delivery-harness"
	fi

	# shellcheck disable=SC2046,SC2086
	xcrun --sdk macosx clang \
		-fobjc-arc \
		-g -O2 \
		${test_hook_flags} \
		-target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
		-I "${PRODUCTS}/include" \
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
		-F "${cli_frameworks}" \
		$(framework_flags) \
		-framework CoreData \
		-framework CoreGraphics \
		-framework AppKit \
		-Wl,-rpath,@executable_path/Frameworks \
		${cli_sources} \
		"${TRANSFORMERS[@]}" \
		"${LEGACY_SOURCES[@]}" \
		-o "${cli_bin}"

	cp "${REPO_ROOT}/CLI/Resources/Messages.json" "${cli_dir}/Resources/Messages.json"
	# The legacy converter finds its model in the main bundle.  For a plain
	# executable that is the directory holding the binary, so the compiled model
	# sits beside it, as in the simulator build.
	rm -rf "${cli_dir}/MAD.momd"
	local momd="${APP_BUNDLE}/Contents/Resources/MAD.momd"
	if [[ ! -d "${momd}" ]]; then
		momd="${PRODUCTS}/MAD Designer.app/Contents/Resources/MAD.momd"
	fi
	if [[ -d "${momd}" ]]; then
		cp -R "${momd}" "${cli_dir}/MAD.momd"
	else
		xcrun momc "${REPO_ROOT}/MADDesigner/Resources/MADFileDefinition/MAD.xcdatamodeld" \
			"${cli_dir}/MAD.momd"
	fi
	"${REPO_ROOT}/scripts/dev/build-info.sh" --format plist \
		--output "${cli_dir}/MADBuildInfo.plist" \
		--frameworks-dir "${cli_frameworks}" \
		--app-version "$(python3 -I "${REPO_ROOT}/scripts/dev/versions.py" read macos_app_version)" \
		--app-build "$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 0)"

	for fw in "${FRAMEWORKS[@]}"; do
		codesign --force --sign - "${cli_frameworks}/${fw}.framework" >/dev/null 2>&1
	done
	codesign --force --sign - "${cli_bin}" >/dev/null 2>&1
	if [[ -n "${test_hook_flags}" ]]; then
		codesign --force --sign - "${cli_dir}/mad-verified-delivery-harness" >/dev/null 2>&1 || true
	fi

	echo "==> Built: ${cli_bin}"
	echo "    Run:  ${cli_bin} version"
}

install_cli() {
	local prefix="$1"
	if [[ -z "${prefix}" ]]; then
		echo "ERROR: --install-cli needs a prefix directory." >&2
		exit 1
	fi
	local cli_dir="${BUILD_DIR}/mad-cli"
	if [[ ! -x "${cli_dir}/mad" ]]; then
		echo "ERROR: ${cli_dir}/mad is missing. Run ./Mac/build.sh --cli first." >&2
		exit 1
	fi
	local bin_dir="${prefix}/bin"
	local lib_dir="${prefix}/lib/mad"
	local share_dir="${prefix}/share/mad/messages"
	mkdir -p "${bin_dir}" "${lib_dir}" "${share_dir}"
	cp "${cli_dir}/mad" "${bin_dir}/mad"
	cp "${cli_dir}/MADBuildInfo.plist" "${bin_dir}/MADBuildInfo.plist"
	rm -rf "${bin_dir}/MAD.momd"
	cp -R "${cli_dir}/MAD.momd" "${bin_dir}/MAD.momd"
	rm -rf "${lib_dir}/Frameworks"
	cp -R "${cli_dir}/Frameworks" "${lib_dir}/Frameworks"
	cp "${cli_dir}/Resources/Messages.json" "${share_dir}/Messages.json"
	# The binary beside its frameworks, with the shared catalog one level up.
	if [[ -d "${prefix}/lib/mad/Frameworks" ]]; then
		ln -sfn "../lib/mad/Frameworks" "${bin_dir}/Frameworks"
	fi
	echo "==> Installed ${bin_dir}/mad"
}

BUILD_FW=1
RUN_SMOKE=0
DO_PACKAGE=0
BUILD_CLI=0
INSTALL_CLI_PREFIX=""

while [[ $# -gt 0 ]]; do
	case "$1" in
		--no-frameworks) BUILD_FW=0 ;;
		--smoke-test) RUN_SMOKE=1 ;;
		--package) DO_PACKAGE=1 ;;
		--cli) BUILD_CLI=1 ;;
		--install-cli)
			BUILD_CLI=1
			shift
			INSTALL_CLI_PREFIX="${1:-}"
			if [[ -z "${INSTALL_CLI_PREFIX}" ]]; then
				echo "ERROR: --install-cli needs a prefix directory." >&2
				exit 1
			fi
			;;
		*)
			echo "Unknown option: $1" >&2
			exit 1
			;;
	esac
	shift
done

if [[ "${BUILD_FW}" -eq 1 ]]; then
	build_frameworks
fi

check_framework_freshness

if [[ "${BUILD_CLI}" -eq 1 ]]; then
	assemble_cli
	if [[ -n "${INSTALL_CLI_PREFIX}" ]]; then
		install_cli "${INSTALL_CLI_PREFIX}"
	fi
	if [[ "${RUN_SMOKE}" -eq 0 && "${DO_PACKAGE}" -eq 0 ]]; then
		exit 0
	fi
fi

assemble_app_bundle

if [[ "${RUN_SMOKE}" -eq 1 ]]; then
	run_smoke_test
fi

if [[ "${DO_PACKAGE}" -eq 1 ]]; then
	package_release_artifacts
fi

echo "==> Built: ${APP_BUNDLE}"
