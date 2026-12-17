#!/bin/bash
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  ctest-failure-report.sh -- bounded failure diagnostics from a CTest run.
#
#  Reads the captured `ctest -V -j...` transcript (stdin by default) and the
#  CTest logs in --log-dir when present (LastTest.log is preferred for each
#  failing suite's output; LastTestsFailed.log is a last-resort failure list).
#  Prints only diagnostics for failing suites, retaining suite IDs and names:
#  assertion lines, exceptions, crash tails and explicit notes when output or
#  logs are missing.  Unrelated passing suites and CTest command/environment
#  headers are never printed.  Output is bounded per line, per failure,
#  in failing-suite count and overall; every omission is identified.
#
#  Exit status is 0 after writing a report (even when failures are found); a
#  usage error exits 2.  The caller keeps the original test exit status.

set -euo pipefail

transcript="-"
log_dir=""
max_failures="${MAD_CTEST_REPORT_MAX_FAILURES:-20}"
max_per_failure="${MAD_CTEST_REPORT_MAX_LINES_PER_FAILURE:-30}"
max_total="${MAD_CTEST_REPORT_MAX_TOTAL_LINES:-120}"
max_line_chars="${MAD_CTEST_REPORT_MAX_LINE_CHARS:-400}"

usage() {
	cat <<'EOF'
usage: ctest-failure-report.sh [--transcript FILE|-] [--log-dir DIR]
                               [--max-failures N]
                               [--max-lines-per-failure N]
                               [--max-total-lines N]
                               [--max-line-chars N]

Reads the CTest -V transcript from FILE (or stdin when omitted or "-") and
prints bounded diagnostics for the failing suites.  DIR is the CTest
Testing/Temporary directory holding LastTest.log and LastTestsFailed.log.
Defaults can also be set with MAD_CTEST_REPORT_MAX_FAILURES,
MAD_CTEST_REPORT_MAX_LINES_PER_FAILURE, MAD_CTEST_REPORT_MAX_TOTAL_LINES and
MAD_CTEST_REPORT_MAX_LINE_CHARS.
EOF
}

need_number() { # name value
	case "${2}" in
		'' | *[!0-9]*) echo "ctest-failure-report: ${1} must be a non-negative integer" >&2; exit 2 ;;
	esac
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--transcript) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; transcript="$1" ;;
		--log-dir) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; log_dir="$1" ;;
		--max-failures) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; max_failures="$1" ;;
		--max-lines-per-failure) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; max_per_failure="$1" ;;
		--max-total-lines) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; max_total="$1" ;;
		--max-line-chars) shift; [[ $# -gt 0 ]] || { usage >&2; exit 2; }; max_line_chars="$1" ;;
		-h | --help) usage; exit 0 ;;
		*) echo "ctest-failure-report: unknown argument: $1" >&2; usage >&2; exit 2 ;;
	esac
	shift
done

need_number --max-failures "${max_failures}"
need_number --max-lines-per-failure "${max_per_failure}"
need_number --max-total-lines "${max_total}"
need_number --max-line-chars "${max_line_chars}"
max_failures=$((10#${max_failures}))
max_per_failure=$((10#${max_per_failure}))
max_total=$((10#${max_total}))
max_line_chars=$((10#${max_line_chars}))
[[ "${max_line_chars}" -gt 0 ]] || { echo "ctest-failure-report: --max-line-chars must be positive" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/mad-ctest-report.XXXXXX")"
trap 'rm -rf "${tmp}"' EXIT

if [[ "${transcript}" != "-" ]]; then
	[[ -f "${transcript}" ]] || { echo "ctest-failure-report: transcript not found: ${transcript}" >&2; exit 2; }
	transcript_file="${transcript}"
else
	cat > "${tmp}/transcript"
	transcript_file="${tmp}/transcript"
fi

log_file=""
log_state="not requested"
if [[ -n "${log_dir}" ]]; then
	log_file="${log_dir}/LastTest.log"
	if [[ -f "${log_file}" ]]; then
		log_state="present"
	else
		log_state="missing"
	fi
fi

events="${tmp}/events"
: > "${events}"

# Normalize the CTest transcript into tab-separated events:
#   F <id> <name> <status>    summary entry after "The following tests FAILED:"
#   R <id> <name> <line>      "12/135 Test #102: ...***Failed ..." result line
#   O <id> <text>             test output line (the "<id>: " prefix stripped)
# CTest's per-test metadata headers are skipped so commands and working
# directories never enter the report.
awk -v out="${events}" '
	BEGIN { in_failed = 0 }
	{
		line = $0
		sub(/\r$/, "", line)
		if (in_failed) {
			if (line ~ /^[[:space:]]*[0-9]+ - /) {
				s = line
				sub(/^[[:space:]]*/, "", s)
				id = s
				sub(/ .*$/, "", id)
				rest = s
				sub(/^[0-9]+ - /, "", rest)
				status = ""
				name = rest
				if (match(rest, / \([^()]*\)$/)) {
					status = substr(rest, RSTART + 2, RLENGTH - 3)
					name = substr(rest, 1, RSTART - 1)
				}
				printf "F\t%s\t%s\t%s\n", id, name, status >> out
				next
			}
			in_failed = 0
		}
		if (line ~ /^The following tests FAILED:/) {
			in_failed = 1
			next
		}
		if (line ~ /^[[:space:]]*[0-9]+\/[0-9]+[[:space:]]+Test[[:space:]]+#[0-9]+:/) {
			s = line
			sub(/^[[:space:]]*[0-9]+\/[0-9]+[[:space:]]+Test[[:space:]]+#/, "", s)
			id = s
			sub(/:.*$/, "", id)
			rest = s
			sub(/^[0-9]+:[[:space:]]*/, "", rest)
			name = rest
			sub(/[[:space:]]*\.+.*$/, "", name)
			if (name == rest) sub(/[[:space:]]+\*\*\*.*$/, "", name)
			printf "R\t%s\t%s\t%s\n", id, name, line >> out
			next
		}
		if (line ~ /^[[:space:]]*[0-9]+:/) {
			id = line
			sub(/^[[:space:]]*/, "", id)
			sub(/:.*$/, "", id)
			s = line
			sub(/^[[:space:]]*[0-9]+: ?/, "", s)
			if (s ~ /^Test command:/ || s ~ /^Working Directory:/ || s ~ /^Test timeout computed to be:/) next
			printf "O\t%s\t%s\n", id, s >> out
			next
		}
	}
' "${transcript_file}"

if [[ "${log_state}" == "present" ]]; then
	# Prefer CTest's own per-test log: it groups each suite's output without
	# the parallel transcript's prefix and interleaving.  Only the Output
	# block is read; Command and Directory headers stay out of the report.
	awk -v out="${events}" '
		BEGIN { in_output = 0; skip_sep = 0; id = ""; name = "" }
		{
			line = $0
			sub(/\r$/, "", line)
			if (line ~ /^[0-9]+\/[0-9]+ Testing: /) {
				s = line
				sub(/^[0-9]+\/[0-9]+ Testing: /, "", s)
				name = s
				id = line
				sub(/\/.*$/, "", id)
				in_output = 0
				skip_sep = 0
				next
			}
			if (!in_output && line == "Output:") {
				in_output = 1
				skip_sep = 1
				next
			}
			if (in_output) {
				if (line == "<end of output>") {
					in_output = 0
					next
				}
				if (skip_sep && line ~ /^-+$/) {
					skip_sep = 0
					next
				}
				skip_sep = 0
				printf "L\t%s\t%s\t%s\n", id, name, line >> out
			}
		}
	' "${log_file}"

	if [[ -f "${log_dir}/LastTestsFailed.log" ]]; then
		awk -v out="${events}" '
			{
				line = $0
				sub(/\r$/, "", line)
				if (line == "") next
				p = index(line, ":")
				if (p == 0) next
				id = substr(line, 1, p - 1)
				name = substr(line, p + 1)
				if (id ~ /^[0-9]+$/) printf "T\t%s\t%s\n", id, name >> out
			}
		' "${log_dir}/LastTestsFailed.log"
	fi
fi

awk \
	-v max_failures="${max_failures}" \
	-v max_per_failure="${max_per_failure}" \
	-v max_total="${max_total}" \
	-v max_line_chars="${max_line_chars}" \
	-v log_state="${log_state}" \
	-v log_path="${log_file}" \
'
	function after_fields(line, n,   p, i) {
		for (i = 0; i < n; i++) {
			p = index(line, "\t")
			if (p == 0) return ""
			line = substr(line, p + 1)
		}
		return line
	}
	function clip(line,   n) {
		n = length(line)
		if (n > max_line_chars)
			return substr(line, 1, max_line_chars) " ... [line truncated; " (n - max_line_chars) " char(s) omitted]"
		return line
	}
	function add_suite(id, name, status) {
		if (id in seen_suite) return
		seen_suite[id] = 1
		nf++
		f_id[nf] = id
		f_name[nf] = name
		f_status[nf] = status
	}
	function is_diag(line) {
		if (line ~ /^Failed test:/) return 1
		if (line ~ /^Failed set:/) return 1
		if (line ~ /^EXCEPTION:/) return 1
		if (line ~ /^MADTEST-FAIL/) return 1
		if (line ~ /^FAIL /) return 1
		if (line ~ /^MADTEST .* failed=[1-9]/) return 1
		if (line ~ /^[[:space:]]+got /) return 1
		if (line ~ /^Expected /) return 1
		return 0
	}
	function line_at(j) {
		if (cur_use_log) return l_line[cur_lid, j]
		return o_line[cur_id, j]
	}
	function plan(suite_idx, text) {
		plan_n++
		plan_line[plan_n] = text
		plan_suite[plan_n] = suite_idx
	}
	function suite_label(idx) {
		return "#" f_id[idx] " " f_name[idx]
	}
	BEGIN { FS = "\t"; nf = 0; n_f = 0; n_r = 0; n_t = 0; plan_n = 0 }
	{
		kind = $1
		if (kind == "F") {
			n_f++
			s_id[n_f] = $2
			s_name[n_f] = $3
			s_status[n_f] = $4
		} else if (kind == "R") {
			id = $2
			text = after_fields($0, 3)
			if (!(id in r_seen)) {
				r_seen[id] = 1
				n_r++
				r_order[n_r] = id
			}
			r_line[id] = text
			r_name[id] = $3
		} else if (kind == "O") {
			id = $2
			text = after_fields($0, 2)
			n_o[id]++
			o_line[id, n_o[id]] = text
		} else if (kind == "L") {
			id = $2
			name = $3
			text = after_fields($0, 3)
			lid = id
			if (lid == "" || lid !~ /^[0-9]+$/) lid = name
			n_l[lid]++
			l_line[lid, n_l[lid]] = text
			if (name != "" && !(name in log_name_id) && id ~ /^[0-9]+$/) log_name_id[name] = id
		} else if (kind == "T") {
			n_t++
			t_id[n_t] = $2
			t_name[n_t] = $3
		}
	}
	END {
		if (n_f > 0) {
			for (i = 1; i <= n_f; i++) add_suite(s_id[i], s_name[i], s_status[i])
		} else {
			for (i = 1; i <= n_r; i++) {
				id = r_order[i]
				if (r_line[id] ~ /\*\*\*/)
					add_suite(id, r_name[id], "Failed")
			}
			if (nf == 0) {
				for (i = 1; i <= n_t; i++) add_suite(t_id[i], t_name[i], "Failed")
			}
		}

		if (nf == 0) {
			print "CTest failure diagnostics: no failing suite identified in the CTest transcript or CTest logs."
			if (log_state == "missing")
				print "(CTest log missing: " log_path ")"
			exit
		}

		print "CTest failure diagnostics (" nf " failing suite" (nf == 1 ? "" : "s") "):"

		planned_failures = nf
		if (planned_failures > max_failures) planned_failures = max_failures

		for (fi = 1; fi <= planned_failures; fi++) {
			id = f_id[fi]
			name = f_name[fi]

			hdr = "[#" id " " name "]"
			if (id in r_line && r_line[id] != "") {
				rtext = r_line[id]
				sub(/^[[:space:]]+/, "", rtext)
				hdr = hdr " " rtext
			} else if (f_status[fi] != "") {
				hdr = hdr " (" f_status[fi] ")"
			}
			plan(fi, clip(hdr))

			cur_id = id
			cur_use_log = 0
			cur_lid = ""
			total = 0
			lid = ""
			if (id in n_l && n_l[id] > 0) {
				lid = id
			} else if (name in log_name_id) {
				candidate = log_name_id[name]
				if (candidate in n_l && n_l[candidate] > 0) lid = candidate
			}
			if (lid != "") {
				cur_use_log = 1
				cur_lid = lid
				total = n_l[lid]
			} else if (id in n_o && n_o[id] > 0) {
				total = n_o[id]
			}

			if (total == 0) {
				if (log_state == "missing")
					plan(fi, clip("  (no test output captured; CTest log missing: " log_path ")"))
				else if (log_state == "present")
					plan(fi, clip("  (no test output captured in CTest transcript or LastTest.log)"))
				else
					plan(fi, clip("  (no test output captured)"))
				continue
			}

			diag_n = 0
			for (j = 1; j <= total; j++) {
				ln = line_at(j)
				if (is_diag(ln)) {
					diag_n++
					diag[diag_n] = ln
				}
			}
			if (diag_n > 0) {
				lim = diag_n
				if (lim > max_per_failure) lim = max_per_failure
				for (k = 1; k <= lim; k++) plan(fi, clip("  " diag[k]))
				if (diag_n > lim)
					plan(fi, clip("  ... [" (diag_n - lim) " more diagnostic line(s) omitted for #" id "]"))
			} else {
				tail_limit = 10
				if (tail_limit > max_per_failure) tail_limit = max_per_failure
				start = total - tail_limit + 1
				if (start < 1) start = 1
				shown = total - start + 1
				if (start > 1)
					plan(fi, clip("  (no assertion text captured; last " shown " output line(s):)"))
				else
					plan(fi, clip("  (no assertion text captured; output line(s):)"))
				for (j = start; j <= total; j++) plan(fi, clip("  " line_at(j)))
				if (start > 1)
					plan(fi, clip("  ... [" (start - 1) " earlier output line(s) omitted for #" id "]"))
			}
		}

		emitted = 0
		cut_at = 0
		for (g = 1; g <= plan_n; g++) {
			if (emitted < max_total) {
				print plan_line[g]
				emitted++
			} else {
				cut_at = g
				break
			}
		}
		if (cut_at > 0) {
			omitted_lines = plan_n - cut_at + 1
			first_cut_suite = plan_suite[cut_at]
			omitted_suites_cut = planned_failures - first_cut_suite + 1
			print "... [report truncated at " max_total " line(s); " omitted_lines " diagnostic line(s) omitted across " omitted_suites_cut " suite(s), starting at " suite_label(first_cut_suite) "]"
		}
		if (nf > planned_failures) {
			cap_n = nf - planned_failures
			list = ""
			shown = 0
			for (fi = planned_failures + 1; fi <= nf; fi++) {
				shown++
				if (shown <= 8) {
					if (list != "") list = list ", "
					list = list suite_label(fi)
				}
			}
			if (cap_n > shown) list = list ", ..."
			print "... [" cap_n " failing suite(s) omitted (max-failures=" max_failures "): " list "]"
		}
	}
' "${events}"
