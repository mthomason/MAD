#!/bin/bash
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
# Opt-in test-build lane: run every fault-injection suite against a binary
# compiled with -DMAD_TEST_HOOKS (never a production/Debug/Release build).
# Usage: CLI/Tests/run-instrumented-hook-tests.sh --mad /path/to/mad
set -euo pipefail
MAD=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		--mad) shift; MAD="${1:-}"; ;;
		*) echo "Unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done
if [[ -z "${MAD}" || ! -x "${MAD}" ]]; then
	echo "Usage: $0 --mad /path/to/instrumented/mad" >&2
	exit 2
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 -I "${HERE}/run-signal-lifetime-tests.py" --mad "${MAD}" "$@"
python3 -I "${HERE}/run-scratch-failure-tests.py" --mad "${MAD}" --instrumented "$@"
