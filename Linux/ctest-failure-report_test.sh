#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  ctest-failure-report_test.sh -- deterministic checks for the Linux CTest
#  failure reporter (ctest-failure-report.sh) and its call from build.sh.
#  Runs on macOS bash 3.2 and Linux; uses only bash, awk, sed and grep.

set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
report="${here}/ctest-failure-report.sh"
build_sh="${here}/build.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/mad-ctest-report-test.XXXXXX")"
trap 'rm -rf "${work}"' EXIT

passed=0
failed=0
report_rc=0

ok() {
	passed=$((passed + 1))
	printf 'ok   %s\n' "$1"
}

not_ok() {
	failed=$((failed + 1))
	printf 'FAIL %s\n' "$1"
}

check_contains() { # name file needle
	if grep -Fq -- "$3" "$2"; then
		ok "$1"
	else
		not_ok "$1"
		printf '  missing: %s\n' "$3" >&2
	fi
}

check_not_contains() { # name file needle
	if grep -Fq -- "$3" "$2"; then
		not_ok "$1"
		printf '  unexpected: %s\n' "$3" >&2
	else
		ok "$1"
	fi
}

check_eq() { # name actual expected
	if [[ "$2" == "$3" ]]; then
		ok "$1"
	else
		not_ok "$1"
		printf '  got: %q\n  want: %q\n' "$2" "$3" >&2
	fi
}

run_report() { # output_file args...
	local out="$1"
	shift
	if bash "${report}" "$@" > "${out}" 2>&1; then
		report_rc=0
	else
		report_rc=$?
	fi
}

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

write_many_fixture() { # file
	awk '
	function emit_pass(i,   nm) {
		nm = sprintf("Suite%03d", i)
		printf "%d: Test command: /bin/true --ignored\n", i
		printf "%d: Working Directory: /src/Linux/build\n", i
		printf "%d: Test timeout computed to be: 10000000\n", i
		printf "%d: Passed test:     /src/Linux/Tests/%s.m:1 ... unrelated success\n", i, nm
		printf "%d: MADTEST %s tests=5 needs=0 skips=0 failed=0\n", i, nm
		if (i % 7 == 0) printf "%d: NEED: unrelated platform need %d\n", i, i
		if (i % 11 == 0) {
			printf "%d: Start set:       /src/Linux/Tests/Support/MADTestSupport.h:160 ... testFailedPublicationLeavesTheLastResultUsable\n", i
			printf "%d: End set:         /src/Linux/Tests/Support/MADTestSupport.h:162 ... testFailedPublicationLeavesTheLastResultUsable\n", i
		}
	}
	function emit_fail(i) {
		printf "%d: Test command: /bin/MADQLTests --secret-command-arg\n", i
		printf "%d: Working Directory: /src/Linux/build\n", i
		printf "%d: Test timeout computed to be: 10000000\n", i
		printf "%d: Passed test:     /src/Linux/Tests/MADQLTests.m:10 ... early ok\n", i
		printf "%d: Start set:       /src/Linux/Tests/Support/MADTestSupport.h:160 ... testRefreshKeepsPreviousGeneration\n", i
		printf "%d: Failed test:     /src/Linux/Tests/MADQLTests.m:4104 ... refresh result matches the previous generation\n", i
		printf "%d:         got 3, expected 7\n", i
		printf "%d: End set:         /src/Linux/Tests/Support/MADTestSupport.h:162 ... testRefreshKeepsPreviousGeneration\n", i
		printf "%d: MADTEST MADQLTests tests=33 needs=1 skips=0 failed=1\n", i
		printf "%d: FAIL MADQLTests: 1 failure(s)\n", i
	}
	BEGIN {
		n = 135
		fail = 102
		print "Test project /src/Linux/build"
		for (i = 1; i <= n; i++) {
			if (i == fail) {
				printf "test %d\n    Start %d: MADQLTests\n", i, i
			} else {
				printf "test %d\n    Start %d: Suite%03d\n", i, i, i
			}
		}
		for (i = 1; i <= 101; i++) emit_pass(i)
		emit_fail(fail)
		for (i = 103; i <= n; i++) emit_pass(i)
		for (i = 1; i <= n; i++) {
			if (i == fail) continue
			printf "%d/%d Test #%d: Suite%03d ...............   Passed    0.01 sec\n", i, n, i, i
		}
		printf "111/%d Test #%d: MADQLTests ........................***Failed    4.16 sec\n", n, fail
		print ""
		print "99% tests passed, 1 tests failed out of 135"
		print ""
		print "Total Test time (real) =   4.20 sec"
		print ""
		print "The following tests FAILED:"
		print "\t102 - MADQLTests (Failed)"
		print "Errors while running CTest"
	}
	' > "$1"
}

write_two_failure_fixture() { # file
	cat > "$1" <<'EOF'
Test project /src/Linux/build
7: Test command: /bin/AlphaTests
7: Failed test:     /src/a.m:12 ... weight equals '7 & 8 | (x)'
102: Failed test:     /src/b.m:99 ... exact text with "quotes" and |pipes|
7:         got 1, expected 2
102:         got alpha, expected beta
7: MADTEST AlphaTests tests=1 needs=0 skips=0 failed=1
102: MADTEST BetaTests tests=1 needs=0 skips=0 failed=1
7/102 Test #7: AlphaTests ....................***Failed    0.20 sec
102/102 Test #102: BetaTests .................***Failed    0.30 sec

98% tests passed, 2 tests failed out of 102

The following tests FAILED:
	  7 - AlphaTests (Failed)
	102 - BetaTests (Failed)
Errors while running CTest
EOF
}

write_crash_fixture() { # file
	cat > "$1" <<'EOF'
Test project /src/Linux/build
3: Start set:       /src/crash.m:1 ... crashCase
3: last progress line before signal
4: EXCEPTION: NSException name=MADTestException reason=escaped
4: MADTEST-FAIL set: testEscape (exception escaped)
3/10 Test #3: CrashTests .............***Exception: SegFault  0.10 sec
4/10 Test #4: EscapeTests ............***Failed    0.20 sec

80% tests passed, 2 tests failed out of 10

The following tests FAILED:
	  3 - CrashTests (SEGFAULT)
	  4 - EscapeTests (Failed)
Errors while running CTest
EOF
}

write_missing_fixture() { # file
	cat > "$1" <<'EOF'
Test project /src/Linux/build
77/100 Test #77: GhostTests ...................***Failed    1.00 sec

99% tests passed, 1 tests failed out of 100

The following tests FAILED:
	 77 - GhostTests (Failed)
Errors while running CTest
EOF
}

write_logged_fixture() { # transcript file
	cat > "$1" <<'EOF'
Test project /src/Linux/build
88/100 Test #88: LoggedTests ...................***Failed    0.50 sec

99% tests passed, 1 tests failed out of 100

The following tests FAILED:
	 88 - LoggedTests (Failed)
Errors while running CTest
EOF
}

write_last_test_log() { # file
	cat > "$1" <<'EOF'
Start testing: Dec 17 05:00 EST
----------------------------------------------------------
88/100 Testing: LoggedTests
88/100 Test: LoggedTests
Command: "/usr/bin/run" "--token" "SECRET-COMMAND-TOKEN"
Directory: /secret/working/directory
"LoggedTests" start time: Dec 17 05:00 EST
Output:
----------------------------------------------------------
Passed test:     /src/x.m:1 ... ok
Failed test:     /src/logged.m:5 ... from CTest log
        got 1, expected 2
<end of output>
Test time =   0.00 sec
----------------------------------------------------------
Test Failed.
"LoggedTests" end time: Dec 17 05:00 EST
"LoggedTests" time elapsed: 00:00:00
----------------------------------------------------------
End testing: Dec 17 05:00 EST
EOF
}

write_bounds_single_fixture() { # file
	awk 'BEGIN {
		print "Test project /src/Linux/build"
		for (i = 1; i <= 12; i++) {
			printf "50: Failed test:     /src/bounds.m:%d ... assertion %d\n", i, i
			printf "50:         got %d, expected 0\n", i, i
		}
		print "50: MADTEST BoundsTests tests=12 needs=0 skips=0 failed=12"
		print "50/60 Test #50: BoundsTests ...................***Failed    0.50 sec"
		print ""
		print "The following tests FAILED:"
		print "\t 50 - BoundsTests (Failed)"
	}' > "$1"
}

write_three_failure_fixture() { # file
	cat > "$1" <<'EOF'
Test project /src/Linux/build
10: Failed test:     /src/one.m:1 ... first assertion
20: Failed test:     /src/two.m:2 ... second assertion
30: Failed test:     /src/three.m:3 ... third assertion
10/30 Test #10: FirstTests ...................***Failed    0.10 sec
20/30 Test #20: SecondTests ..................***Failed    0.10 sec
30/30 Test #30: GammaTests ...................***Failed    0.10 sec

The following tests FAILED:
	10 - FirstTests (Failed)
	20 - SecondTests (Failed)
	30 - GammaTests (Failed)
EOF
}

write_long_line_fixture() { # file
	awk 'BEGIN {
		line = "/src/long.m:1 ... "
		for (i = 0; i < 12; i++) line = line "ABCDEFGHIJ"
		line = line "TAILSECRET"
		print "Test project /src/Linux/build"
		print "10: Failed test:     " line
		print "10/10 Test #10: LongTests ...................***Failed    0.10 sec"
		print ""
		print "The following tests FAILED:"
		print "\t 10 - LongTests (Failed)"
	}' > "$1"
}

# ---------------------------------------------------------------------------
# 1. Interleaved output, many unrelated successes and the lost diagnostic
# ---------------------------------------------------------------------------

many="${work}/many.txt"
write_many_fixture "${many}"
legacy_file="${work}/legacy.txt"
printf '%s\n' "$(cat "${many}")" |
	sed 's/^[[:space:]]*[0-9][0-9]*: //' |
	grep -E "^MADTEST |^NEED:|EXCEPTION|Failed|tests passed" |
	tail -40 > "${legacy_file}" || true
check_not_contains "many: legacy reporter loses the assertion" "${legacy_file}" "Failed test:     /src/Linux/Tests/MADQLTests.m:4104"

run_report "${work}/many-report.txt" --transcript "${many}" --log-dir "${work}/no-logs"
check_eq "many: helper exit status" "${report_rc}" "0"
check_contains "many: failing suite ID and name retained" "${work}/many-report.txt" "[#102 MADQLTests]"
check_contains "many: result line retained" "${work}/many-report.txt" "Test #102: MADQLTests"
check_contains "many: assertion text survives" "${work}/many-report.txt" "Failed test:     /src/Linux/Tests/MADQLTests.m:4104 ... refresh result matches the previous generation"
check_contains "many: expected/actual pair survives" "${work}/many-report.txt" "got 3, expected 7"
check_contains "many: suite failure count retained" "${work}/many-report.txt" "MADTEST MADQLTests tests=33 needs=1 skips=0 failed=1"
check_not_contains "many: passing assertion text excluded" "${work}/many-report.txt" "Passed test:"
check_not_contains "many: unrelated success summary excluded" "${work}/many-report.txt" "MADTEST Suite001"
check_not_contains "many: unrelated NEED excluded" "${work}/many-report.txt" "NEED: unrelated platform need"
check_not_contains "many: CTest command header excluded" "${work}/many-report.txt" "Test command:"
check_not_contains "many: secret command argument excluded" "${work}/many-report.txt" "secret-command-arg"

# ---------------------------------------------------------------------------
# 2. Two failures with distinct assertion text and interleaved lines
# ---------------------------------------------------------------------------

write_two_failure_fixture "${work}/two.txt"
run_report "${work}/two-report.txt" --transcript "${work}/two.txt" --log-dir "${work}/no-logs"
check_eq "two: helper exit status" "${report_rc}" "0"
check_contains "two: first suite retained" "${work}/two-report.txt" "[#7 AlphaTests]"
check_contains "two: second suite retained" "${work}/two-report.txt" "[#102 BetaTests]"
check_contains "two: first assertion text preserved" "${work}/two-report.txt" "weight equals '7 & 8 | (x)'"
check_contains "two: second assertion text preserved" "${work}/two-report.txt" 'exact text with "quotes" and |pipes|'
check_contains "two: first got/expected preserved" "${work}/two-report.txt" "got 1, expected 2"
check_contains "two: second got/expected preserved" "${work}/two-report.txt" "got alpha, expected beta"
n7="$(grep -nF "[#7 AlphaTests]" "${work}/two-report.txt" | head -1 | cut -d: -f1)"
na="$(grep -nF "weight equals" "${work}/two-report.txt" | head -1 | cut -d: -f1)"
n102="$(grep -nF "[#102 BetaTests]" "${work}/two-report.txt" | head -1 | cut -d: -f1)"
nb="$(grep -nF 'exact text with' "${work}/two-report.txt" | head -1 | cut -d: -f1)"
if [[ -n "${n7}" && -n "${na}" && -n "${n102}" && -n "${nb}" && "${n7}" -lt "${na}" && "${na}" -lt "${n102}" && "${n102}" -lt "${nb}" ]]; then
	ok "two: assertions are grouped under their suites"
else
	not_ok "two: assertions are grouped under their suites"
fi

# ---------------------------------------------------------------------------
# 3. Crash with no assertion and escaped exception
# ---------------------------------------------------------------------------

write_crash_fixture "${work}/crash.txt"
run_report "${work}/crash-report.txt" --transcript "${work}/crash.txt" --log-dir "${work}/no-logs"
check_eq "crash: helper exit status" "${report_rc}" "0"
check_contains "crash: suite ID retained" "${work}/crash-report.txt" "[#3 CrashTests]"
check_contains "crash: CTest exception status retained" "${work}/crash-report.txt" "***Exception: SegFault"
check_contains "crash: missing assertion stated" "${work}/crash-report.txt" "no assertion text captured"
check_contains "crash: bounded tail shows last output" "${work}/crash-report.txt" "last progress line before signal"
check_contains "escape: exception line captured" "${work}/crash-report.txt" "EXCEPTION: NSException name=MADTestException reason=escaped"
check_contains "escape: MADTEST-FAIL line captured" "${work}/crash-report.txt" "MADTEST-FAIL set: testEscape (exception escaped)"

# ---------------------------------------------------------------------------
# 4. Missing logs, preferred CTest log, and metadata exclusion
# ---------------------------------------------------------------------------

write_missing_fixture "${work}/missing.txt"
run_report "${work}/missing-report.txt" --transcript "${work}/missing.txt" --log-dir "${work}/no-logs"
check_eq "missing: helper exit status" "${report_rc}" "0"
check_contains "missing: failing suite still reported" "${work}/missing-report.txt" "[#77 GhostTests]"
check_contains "missing: missing output explained" "${work}/missing-report.txt" "no test output captured; CTest log missing:"
check_contains "missing: missing log path named" "${work}/missing-report.txt" "${work}/no-logs/LastTest.log"

write_logged_fixture "${work}/logged.txt"
mkdir -p "${work}/logs"
write_last_test_log "${work}/logs/LastTest.log"
run_report "${work}/logged-report.txt" --transcript "${work}/logged.txt" --log-dir "${work}/logs"
check_eq "log: helper exit status" "${report_rc}" "0"
check_contains "log: diagnostics recovered from LastTest.log" "${work}/logged-report.txt" "Failed test:     /src/logged.m:5 ... from CTest log"
check_contains "log: got/expected from LastTest.log" "${work}/logged-report.txt" "got 1, expected 2"
check_not_contains "log: command line excluded" "${work}/logged-report.txt" "SECRET-COMMAND-TOKEN"
check_not_contains "log: working directory excluded" "${work}/logged-report.txt" "/secret/working/directory"

write_missing_fixture "${work}/nosection.txt"
cat > "${work}/nosection.txt" <<'EOF'
Test project /src/Linux/build
99/100 Test #99: NoSectionTests ...................***Failed    0.25 sec

The following tests FAILED:
	 99 - NoSectionTests (Failed)
EOF
mkdir -p "${work}/logs-nosection"
write_last_test_log "${work}/logs-nosection/LastTest.log"
run_report "${work}/nosection-report.txt" --transcript "${work}/nosection.txt" --log-dir "${work}/logs-nosection"
check_eq "nosection: helper exit status" "${report_rc}" "0"
check_contains "nosection: absence explained" "${work}/nosection-report.txt" "no test output captured in CTest transcript or LastTest.log"

# Result-line fallback when the summary is absent, and empty-failure transcript.
cat > "${work}/resultonly.txt" <<'EOF'
Test project /src/Linux/build
5: Failed test:     /src/only.m:8 ... result-line fallback works
5/10 Test #5: ResultOnlyTests ...................***Failed    0.12 sec
EOF
run_report "${work}/resultonly-report.txt" --transcript "${work}/resultonly.txt" --log-dir "${work}/no-logs"
check_eq "resultonly: helper exit status" "${report_rc}" "0"
check_contains "resultonly: failure detected without summary" "${work}/resultonly-report.txt" "[#5 ResultOnlyTests]"
check_contains "resultonly: assertion survives" "${work}/resultonly-report.txt" "result-line fallback works"

cat > "${work}/clean.txt" <<'EOF'
Test project /src/Linux/build
1: MADTEST CleanTests tests=1 needs=0 skips=0 failed=0
100% tests passed, 0 tests failed out of 1
EOF
run_report "${work}/clean-report.txt" --transcript "${work}/clean.txt" --log-dir "${work}/no-logs"
check_eq "clean: helper exit status" "${report_rc}" "0"
check_contains "clean: no-failure transcript identified" "${work}/clean-report.txt" "no failing suite identified"

# ---------------------------------------------------------------------------
# 5. Bounds and explicit omissions
# ---------------------------------------------------------------------------

write_bounds_single_fixture "${work}/bounds-one.txt"
MAD_CTEST_REPORT_MAX_LINES_PER_FAILURE=3 run_report "${work}/bounds-one-report.txt" --transcript "${work}/bounds-one.txt" --log-dir "${work}/no-logs"
check_eq "bounds: per-failure exit status" "${report_rc}" "0"
check_contains "bounds: per-failure omission count is exact" "${work}/bounds-one-report.txt" "... [22 more diagnostic line(s) omitted for #50]"
diag_printed="$(grep -c -E '^  (Failed test:|        got |MADTEST )' "${work}/bounds-one-report.txt" || true)"
check_eq "bounds: per-failure line limit enforced" "${diag_printed}" "3"

write_three_failure_fixture "${work}/bounds-three.txt"
MAD_CTEST_REPORT_MAX_FAILURES=2 MAD_CTEST_REPORT_MAX_TOTAL_LINES=100 run_report "${work}/bounds-cap-report.txt" --transcript "${work}/bounds-three.txt" --log-dir "${work}/no-logs"
check_eq "bounds: suite-cap exit status" "${report_rc}" "0"
check_contains "bounds: first two suites shown" "${work}/bounds-cap-report.txt" "[#20 SecondTests]"
check_not_contains "bounds: third suite header omitted" "${work}/bounds-cap-report.txt" "[#30 GammaTests]"
check_contains "bounds: omitted suite identified" "${work}/bounds-cap-report.txt" "... [1 failing suite(s) omitted (max-failures=2): #30 GammaTests]"

MAD_CTEST_REPORT_MAX_TOTAL_LINES=2 MAD_CTEST_REPORT_MAX_FAILURES=10 run_report "${work}/bounds-total-report.txt" --transcript "${work}/bounds-three.txt" --log-dir "${work}/no-logs"
check_eq "bounds: total exit status" "${report_rc}" "0"
check_contains "bounds: total omission marker" "${work}/bounds-total-report.txt" "... [report truncated at 2 line(s); 4 diagnostic line(s) omitted across 2 suite(s), starting at #20 SecondTests]"
check_contains "bounds: first diagnostic printed" "${work}/bounds-total-report.txt" "first assertion"
check_not_contains "bounds: second diagnostic omitted" "${work}/bounds-total-report.txt" "second assertion"
check_not_contains "bounds: third diagnostic omitted" "${work}/bounds-total-report.txt" "third assertion"
total_lines="$(wc -l < "${work}/bounds-total-report.txt" | tr -d ' ')"
check_eq "bounds: total report lines bounded" "${total_lines}" "4"

write_long_line_fixture "${work}/long.txt"
MAD_CTEST_REPORT_MAX_LINE_CHARS=40 run_report "${work}/long-report.txt" --transcript "${work}/long.txt" --log-dir "${work}/no-logs"
check_eq "bounds: line exit status" "${report_rc}" "0"
check_contains "bounds: line truncation marked" "${work}/long-report.txt" "line truncated;"
check_not_contains "bounds: long line tail excluded" "${work}/long-report.txt" "TAILSECRET"

run_report "${work}/padded-report.txt" --transcript "${work}/clean.txt" --log-dir "${work}/no-logs" --max-line-chars 040
check_eq "bounds: zero-padded option accepted" "${report_rc}" "0"

# ---------------------------------------------------------------------------
# 6. build.sh controlled stub: failure path and preserved success behavior
# ---------------------------------------------------------------------------

stub="${work}/stub"
mkdir -p "${stub}/Linux/lib" "${stub}/Linux/build/Testing/Temporary" "${work}/bin"
cp "${build_sh}" "${stub}/Linux/build.sh"
cp "${report}" "${stub}/Linux/ctest-failure-report.sh"
cp "${here}/lib/common.sh" "${stub}/Linux/lib/common.sh"
cat > "${work}/bin/ctest" <<'EOF'
#!/bin/bash
if [[ -n "${STUB_LOG_SOURCE:-}" && -n "${STUB_LOG_DIR:-}" ]]; then
	cp "${STUB_LOG_SOURCE}" "${STUB_LOG_DIR}/LastTest.log"
fi
if [[ -n "${STUB_TRANSCRIPT:-}" ]]; then
	cat "${STUB_TRANSCRIPT}"
fi
exit "${STUB_EXIT:-0}"
EOF
cat > "${work}/bin/nproc" <<'EOF'
#!/bin/bash
echo 2
EOF
chmod +x "${work}/bin/ctest" "${work}/bin/nproc"

cat > "${work}/success.txt" <<'EOF'
1: MADTEST SuiteA tests=2 needs=1 skips=0 failed=0
1: NEED: an example need
1: MADTEST SuiteB tests=1 needs=0 skips=0 failed=0
2: REPORT an example report item
100% tests passed, 0 tests failed out of 2
EOF

run_build_stub() { # output_file transcript exit_code [log_source]
	local out="$1"
	local transcript_file="$2"
	local exit_code="$3"
	local log_source="${4:-}"
	if PATH="${work}/bin:${PATH}" \
		STUB_TRANSCRIPT="${transcript_file}" \
		STUB_EXIT="${exit_code}" \
		STUB_LOG_SOURCE="${log_source}" \
		STUB_LOG_DIR="${stub}/Linux/build/Testing/Temporary" \
		bash "${stub}/Linux/build.sh" --in-image test > "${out}" 2>&1; then
		build_rc=0
	else
		build_rc=$?
	fi
}

run_build_stub "${work}/build-success.txt" "${work}/success.txt" 0
check_eq "build: success exit status preserved" "${build_rc}" "0"
check_contains "build: success MADTEST summary preserved" "${work}/build-success.txt" "MADTEST SuiteA tests=2 needs=1 skips=0 failed=0"
check_contains "build: success NEED summary preserved" "${work}/build-success.txt" "NEED: an example need"
check_contains "build: success percentage preserved" "${work}/build-success.txt" "100% tests passed, 0 tests failed out of 2"
check_contains "build: success counts preserved" "${work}/build-success.txt" "OK linux-phase-b: 1 need(s), 1 report item(s)"

run_build_stub "${work}/build-fail.txt" "${many}" 8
check_eq "build: failure exit status preserved" "${build_rc}" "8"
check_contains "build: failure report reaches assertion" "${work}/build-fail.txt" "Failed test:     /src/Linux/Tests/MADQLTests.m:4104 ... refresh result matches the previous generation"
check_contains "build: failure report retains suite ID" "${work}/build-fail.txt" "[#102 MADQLTests]"
check_not_contains "build: failure report excludes passing suites" "${work}/build-fail.txt" "MADTEST Suite001"
check_contains "build: failure footer preserved" "${work}/build-fail.txt" "FAIL linux-phase-b: tests failed (exit 8)"
last_line="$(tail -1 "${work}/build-fail.txt")"
check_eq "build: failure footer is last line" "${last_line}" "FAIL linux-phase-b: tests failed (exit 8)"

run_build_stub "${work}/build-fail-3.txt" "${many}" 3
check_eq "build: another nonzero exit status preserved" "${build_rc}" "3"
check_contains "build: footer reports original nonzero status" "${work}/build-fail-3.txt" "FAIL linux-phase-b: tests failed (exit 3)"

rm -f "${stub}/Linux/build/Testing/Temporary/LastTest.log"
run_build_stub "${work}/build-fail-log.txt" "${work}/logged.txt" 8 "${work}/logs/LastTest.log"
check_eq "build: logged failure exit status preserved" "${build_rc}" "8"
check_contains "build: failure path prefers CTest log" "${work}/build-fail-log.txt" "Failed test:     /src/logged.m:5 ... from CTest log"
check_not_contains "build: log command line excluded" "${work}/build-fail-log.txt" "SECRET-COMMAND-TOKEN"

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ "${failed}" -eq 0 ]]
