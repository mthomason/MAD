#!/bin/bash
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  scripts/dev/build-info.sh -- write a build's identity from Versions.yml + git.
#
#  Usage:
#    build-info.sh --output PATH [--format plist|json] [--manifest PATH]
#                  [--app-version V] [--app-build N]
#                  [--commit SHA] [--build-number N] [--dirty true|false]
#                  [--frameworks-dir DIR]
#
#  The app version comes from Versions.yml.  The build number is the git commit
#  count at build time; MADEngineRevision is that number as rNNNN.  A build with
#  no .git (the Linux image's Docker context) passes --commit, --build-number,
#  and --dirty instead, so the identity still names the source it came from.  The
#  output is a build product: it is never a tracked plist, and the script writes
#  nothing except the requested file.  Read it with MADCLIBuildInfo(), AppDelegate
#  +buildInfoForBundle:, or Windows BuildInfo.  With --frameworks-dir DIR the
#  identity also records MADFrameworkDigests (framework name -> SHA-256 of its
#  binary) so benchmark provenance can detect stale framework products.

set -euo pipefail

usage() {
	sed -n 's/^#  \{0,2\}//p' "$0" | sed -n '1,12p'
}

manifest=""
output=""
format="plist"
app_version=""
app_build=""
commit_override=""
build_number_override=""
dirty_override=""
frameworks_dir=""

while [[ $# -gt 0 ]]; do
	case "$1" in
		--output)			output="$2"; shift 2 ;;
		--format)			format="$2"; shift 2 ;;
		--manifest)			manifest="$2"; shift 2 ;;
		--app-version)		app_version="$2"; shift 2 ;;
		--app-build)		app_build="$2"; shift 2 ;;
		--commit)			commit_override="$2"; shift 2 ;;
		--build-number)		build_number_override="$2"; shift 2 ;;
		--dirty)			dirty_override="$2"; shift 2 ;;
		--frameworks-dir)	frameworks_dir="$2"; shift 2 ;;
		-h|--help)			usage; exit 0 ;;
		*) echo "build-info.sh: unknown option $1" >&2; exit 2 ;;
	esac
done

if [[ -z "$output" ]]; then
	echo "build-info.sh: --output is required" >&2
	exit 2
fi
if [[ -z "$manifest" ]]; then
	root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
	manifest="${root}/Versions.yml"
fi
if [[ ! -f "$manifest" ]]; then
	echo "build-info.sh: no manifest at $manifest" >&2
	exit 2
fi

manifest_root="$(cd "$(dirname "$manifest")" && pwd)"

value() {
	awk -F': *' -v key="$1" '
		$1 == key { gsub(/"/, "", $2); sub(/[ \t]+$/, "", $2); print $2; exit }
	' "$manifest"
}

app_version="${app_version:-$(value macos_app_version)}"
engine_version="$(value engine_version)"
container_format="$(value container_major).$(value container_minor)"
store_revision="$(value store_revision)"
protocol_version="$(value serve_protocol_version)"

if [[ -n "$build_number_override" ]]; then
	if ! [[ "$build_number_override" =~ ^[0-9]+$ ]]; then
		echo "build-info.sh: --build-number must be a non-negative integer" >&2
		exit 2
	fi
	build_number="$build_number_override"
else
	build_number="$(git -C "$manifest_root" rev-list --count HEAD 2>/dev/null || echo 0)"
	if ! [[ "$build_number" =~ ^[0-9]+$ ]]; then
		build_number=0
	fi
fi
engine_revision="r${build_number}"
app_build="${app_build:-${build_number}}"

if [[ -n "$commit_override" ]]; then
	commit="$commit_override"
else
	commit="$(git -C "$manifest_root" rev-parse HEAD 2>/dev/null || echo unknown)"
fi
if [[ -z "$commit" || "$commit" == "unknown" ]]; then
	commit="unknown"
	short="unknown"
else
	short="${commit:0:8}"
fi

if [[ -n "$dirty_override" ]]; then
	case "$dirty_override" in
		true|false) dirty="$dirty_override" ;;
		*) echo "build-info.sh: --dirty must be true or false" >&2; exit 2 ;;
	esac
elif [[ "$commit" == "unknown" ]]; then
	dirty="false"
elif [[ -n "$(git -C "$manifest_root" status --porcelain 2>/dev/null || true)" ]]; then
	dirty="true"
else
	dirty="false"
fi

build_date="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

framework_plist_entries=""
framework_json_entries=""
framework_plist_block=""
framework_json_suffix=""
if [[ -n "$frameworks_dir" ]]; then
	if [[ ! -d "$frameworks_dir" ]]; then
		echo "build-info.sh: --frameworks-dir does not exist: $frameworks_dir" >&2
		exit 2
	fi
	if command -v shasum >/dev/null 2>&1; then
		hash_tool="shasum"
	elif command -v sha256sum >/dev/null 2>&1; then
		hash_tool="sha256sum"
	else
		echo "build-info.sh: no SHA-256 tool available (shasum or sha256sum)" >&2
		exit 2
	fi
	framework_names="$(
		cd "$frameworks_dir"
		for fw_path in *.framework; do
			[[ -d "$fw_path" ]] || continue
			printf '%s\n' "${fw_path%.framework}"
		done | LC_ALL=C sort
	)"
	framework_count=0
	for fw_name in $framework_names; do
		fw_path="${frameworks_dir}/${fw_name}.framework"
		fw_binary="${fw_path}/Versions/Current/${fw_name}"
		if [[ ! -f "$fw_binary" ]]; then
			fw_binary="${fw_path}/${fw_name}"
		fi
		if [[ ! -f "$fw_binary" ]]; then
			echo "build-info.sh: framework ${fw_name} has no binary in ${fw_path}" >&2
			exit 2
		fi
		if [[ "$hash_tool" == "shasum" ]]; then
			fw_digest="$(shasum -a 256 "$fw_binary" | awk '{print $1}')"
		else
			fw_digest="$(sha256sum "$fw_binary" | awk '{print $1}')"
		fi
		if ! [[ "$fw_digest" =~ ^[0-9a-fA-F]{64}$ ]]; then
			echo "build-info.sh: could not hash framework ${fw_name}: ${fw_binary}" >&2
			exit 2
		fi
		fw_digest="$(printf '%s' "$fw_digest" | tr 'A-F' 'a-f')"
		if [[ "$framework_count" -gt 0 ]]; then
			framework_plist_entries="${framework_plist_entries}
"
			framework_json_entries="${framework_json_entries},
"
		fi
		framework_plist_entries="${framework_plist_entries}		<key>${fw_name}</key>
		<string>${fw_digest}</string>"
		framework_json_entries="${framework_json_entries}		\"${fw_name}\": \"${fw_digest}\""
		framework_count=$((framework_count + 1))
	done
	if [[ "$framework_count" -eq 0 ]]; then
		echo "build-info.sh: no *.framework directories found in ${frameworks_dir}" >&2
		exit 2
	fi
	framework_plist_block="	<key>MADFrameworkDigests</key>
	<dict>
${framework_plist_entries}
	</dict>"
	framework_json_suffix=",
	\"MADFrameworkDigests\": {
${framework_json_entries}
	}"
fi

mkdir -p "$(dirname "$output")"
temporary="${output}.tmp.$$"
trap 'rm -f "$temporary"' EXIT

if [[ "$format" == "plist" ]]; then
	if [[ "$dirty" == "true" ]]; then dirty_xml="<true/>"; else dirty_xml="<false/>"; fi
	cat > "$temporary" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>MADAppVersion</key>
	<string>${app_version}</string>
	<key>MADAppBuild</key>
	<string>${app_build}</string>
	<key>MADBuildNumber</key>
	<string>${build_number}</string>
	<key>MADEngineVersion</key>
	<string>${engine_version}</string>
	<key>MADEngineRevision</key>
	<string>${engine_revision}</string>
	<key>MADSourceCommit</key>
	<string>${commit}</string>
	<key>MADSourceCommitShort</key>
	<string>${short}</string>
	<key>MADSourceDirty</key>
	${dirty_xml}
	<key>MADBuildDate</key>
	<string>${build_date}</string>
	<key>MADServeProtocolVersion</key>
	<string>${protocol_version}</string>
	<key>MADContainerFormat</key>
	<string>${container_format}</string>
	<key>MADStoreRevision</key>
	<string>${store_revision}</string>
${framework_plist_block}
</dict>
</plist>
EOF
elif [[ "$format" == "json" ]]; then
	cat > "$temporary" <<EOF
{
	"MADAppVersion": "${app_version}",
	"MADAppBuild": "${app_build}",
	"MADBuildNumber": "${build_number}",
	"MADEngineVersion": "${engine_version}",
	"MADEngineRevision": "${engine_revision}",
	"MADSourceCommit": "${commit}",
	"MADSourceCommitShort": "${short}",
	"MADSourceDirty": ${dirty},
	"MADBuildDate": "${build_date}",
	"MADServeProtocolVersion": "${protocol_version}",
	"MADContainerFormat": "${container_format}",
	"MADStoreRevision": "${store_revision}"${framework_json_suffix}
}
EOF
else
	echo "build-info.sh: --format must be plist or json" >&2
	exit 2
fi

mv "$temporary" "$output"
trap - EXIT
