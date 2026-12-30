#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Regression tests for the macOS verification failure summary.

The summary script is embedded in .github/workflows/macos.yml; these tests
extract and execute it with a disposable xcrun shim and synthetic result
bundles.  No Xcode or real xcresult bundle is required.

Run with: python3 -I -B scripts/dev/macos_failure_summary_test.py
"""

import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
MACOS_WORKFLOW = REPO / ".github" / "workflows" / "macos.yml"
LINUX_WORKFLOW = REPO / ".github" / "workflows" / "linux.yml"
SCRATCH = "synthetic-untrusted-marker"

SHIM = """#!/usr/bin/env python3
import json
import os
import sys
import time

config = json.loads(open(os.environ["MAD_SHIM_CONFIG"], encoding="utf-8").read())
args = sys.argv[1:]
key = "build-results" if "build-results" in args else "test-results"
bundle = ""
if "--path" in args:
	bundle = os.path.basename(args[args.index("--path") + 1])
spec = None
for prefix, entries in config.get("by_bundle", {}).items():
	if bundle.startswith(prefix):
		spec = entries.get(key)
		break
if spec is None:
	spec = config.get(key, {"exit": 2})
if spec.get("mode") == "endless":
	chunk = b"x" * 65536
	try:
		while True:
			sys.stdout.buffer.write(chunk)
			sys.stdout.buffer.flush()
	except (BrokenPipeError, OSError):
		pass
	sys.exit(0)
if spec.get("mode") == "sleep":
	time.sleep(spec.get("seconds", 10))
	sys.exit(0)
sys.stdout.write(spec.get("stdout", ""))
sys.stdout.flush()
sys.exit(spec.get("exit", 0))
"""


def extract_summary_script():
	text = MACOS_WORKFLOW.read_text(encoding="utf-8")
	step = text.index("- name: Summarize the verification failure")
	opener = "          python3 -I - <<'PY'\n"
	start = text.index(opener, step) + len(opener)
	closer = "\n          PY\n"
	end = text.index(closer, start)
	lines = text[start:end].split("\n")
	for line in lines:
		if line and not line.startswith("          "):
			raise AssertionError("unexpected indentation in embedded summary script")
	code = "\n".join(line[10:] if line else "" for line in lines)
	return "python3 -I - <<'PY'\n" + code + "\nPY\n"


def response(payload, exit_code=0):
	return {"stdout": json.dumps(payload), "exit": exit_code}


def raw_response(text, exit_code=0):
	return {"stdout": text, "exit": exit_code}


def test_failure(identifier, failure_text="synthetic failure"):
	return {
		"result": "Failed",
		"failedTests": 1,
		"testFailures": [{
			"testIdentifierString": identifier,
			"failureText": failure_text,
			"targetName": "MADTests",
			"testName": "testExample",
		}],
	}


class MacosFailureSummaryTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory(prefix="mad-summary-test-")
		self.root = Path(self._tmp.name)
		self.runner_temp = self.root / "runner_temp"
		self.runner_temp.mkdir()
		self.derived = self.runner_temp / "DerivedData"
		self.logs = self.derived / "Logs" / "Test"
		self.shim_bin = self.root / "bin"
		self.shim_bin.mkdir()
		shim = self.shim_bin / "xcrun"
		shim.write_text(SHIM, encoding="utf-8")
		shim.chmod(0o755)
		self.config = self.root / "shim.json"
		self.summary_path = self.root / "summary.md"
		self.marker_ns = 1_800_000_000_000_000_000
		self.script = extract_summary_script()

	def tearDown(self):
		self._tmp.cleanup()

	def make_marker(self, step_id):
		path = self.runner_temp / ("mad-step-%s.started" % step_id)
		path.touch()
		os.utime(path, ns=(self.marker_ns, self.marker_ns))

	def make_bundle(self, name, mtime_ns=None):
		self.logs.mkdir(parents=True, exist_ok=True)
		path = self.logs / name
		path.mkdir()
		if mtime_ns is None:
			mtime_ns = self.marker_ns + 1_000_000_000
		os.utime(path, ns=(mtime_ns, mtime_ns))
		return path

	def run_summary(self, config, outcomes=None, include_derived=True, timeout=20):
		self.config.write_text(json.dumps(config), encoding="utf-8")
		if self.summary_path.exists():
			self.summary_path.unlink()
		env = os.environ.copy()
		for key in list(env):
			if key.startswith("STEP_") or key == "MAD_DERIVED_DATA":
				del env[key]
		env.update({
			"PATH": str(self.shim_bin) + os.pathsep + env.get("PATH", ""),
			"MAD_SHIM_CONFIG": str(self.config),
			"RUNNER_TEMP": str(self.runner_temp),
			"GITHUB_STEP_SUMMARY": str(self.summary_path),
			"GITHUB_RUN_ATTEMPT": "3",
			"GITHUB_RUN_ID": "900001",
		})
		if include_derived:
			env["MAD_DERIVED_DATA"] = str(self.derived)
		for key, value in (outcomes if outcomes is not None else {"STEP_MAD": "failure"}).items():
			env[key] = value
		started = time.monotonic()
		proc = subprocess.run(
			["/bin/bash", "-e", "-o", "pipefail", "-c", self.script],
			env=env,
			capture_output=True,
			text=True,
			timeout=timeout,
		)
		elapsed = time.monotonic() - started
		summary = self.summary_path.read_text(encoding="utf-8") if self.summary_path.exists() else ""
		return proc, summary, elapsed

	def test_confirmed_untrusted_failure_text_is_omitted(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		reason = (
			'password="SYNTHETIC PRIVATE VALUE" '
			'{"password":"SYNTHETIC_ONLY"} '
			"see /Users/Fake/Private Folder/fixture.mad "
			+ SCRATCH
		)
		proc, summary, _ = self.run_summary({
			"test-results": response(test_failure("MADThingsTests/testSafe", reason)),
		})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("- **Failure category:** Test failure", summary)
		self.assertIn("- **First failing test:** `MADThingsTests/testSafe`", summary)
		for forbidden in (
			"SYNTHETIC", "PRIVATE VALUE", "SYNTHETIC_ONLY", "password",
			"/Users", "Fake", "fixture.mad", SCRATCH, "Reason:", "failureText",
		):
			self.assertNotIn(forbidden, summary)

	def test_absolute_path_and_unsafe_identifiers_are_omitted(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		identifiers = (
			"/Users/Fake/Private/fixture.mad",
			"/Users/Fake/Private Folder/fixture.mad",
			"Users/Fake/Private/fixture.mad",
			"MADTests/test/extra",
			"MADTests/test with space",
			"MADTests/test`name`",
			"MADTests/test\nname",
			"MADTests/test<script>",
			"MADTests/" + "a" * 101,
			"MADTests/test() trailing",
			"",
		)
		for identifier in identifiers:
			with self.subTest(identifier=identifier):
				proc, summary, _ = self.run_summary({
					"test-results": response(test_failure(identifier)),
				})
				self.assertEqual(proc.returncode, 0, proc.stderr)
				self.assertIn("- **Failure category:** Test failure", summary)
				self.assertIn("- **First failing test:** omitted (no recognizable safe identifier)", summary)
				if identifier:
					self.assertNotIn(identifier, summary)
				self.assertNotIn("/Users", summary)
				self.assertNotIn("MADTests", summary)

	def test_ordinary_safe_identifiers_are_preserved(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		for identifier in (
			"MADDocumentTests/testRestampNeverRewritesV3UnknownOrMalformedReceipt",
			"MADVerifiedResultTests/testVerifiedObservationWarmRehashOperationScopedCancellation",
			"MADThingTests/testSafe()",
			"A" * 100 + "/" + "b" * 100,
		):
			with self.subTest(identifier=identifier):
				proc, summary, _ = self.run_summary({
					"test-results": response(test_failure(identifier)),
				})
				self.assertEqual(proc.returncode, 0, proc.stderr)
				self.assertIn("- **Failure category:** Test failure", summary)
				self.assertIn("- **First failing test:** `%s`" % identifier, summary)

	def test_oversized_output_is_bounded(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		proc, summary, elapsed = self.run_summary({
			"test-results": {"mode": "endless"},
		}, timeout=15)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertLess(elapsed, 10.0)
		self.assertIn("exceeded the bounded read limit", summary)
		self.assertLess(len(summary), 600)
		self.assertNotIn("Traceback", proc.stderr)

	def test_finite_oversized_report_is_rejected(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		payload = "x" * (4 * 1024 * 1024 + 100)
		proc, summary, _ = self.run_summary({
			"test-results": raw_response(payload),
		})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("exceeded the bounded read limit", summary)
		self.assertNotIn("xxxx", summary)

	def test_malformed_and_unreadable_results(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		cases = (
			{"test-results": raw_response("not json " + SCRATCH)},
			{"test-results": raw_response("[] " + SCRATCH)},
			{"test-results": raw_response('{"result": "Failed"} extra')},
			{"test-results": raw_response(SCRATCH, exit_code=1)},
			{
				"test-results": response({"result": "unknown", "testFailures": []}),
				"build-results": raw_response("{bad " + SCRATCH),
			},
			{
				"test-results": response({"result": "Failed", "testFailures": []}),
				"build-results": raw_response("oops " + SCRATCH),
			},
		)
		for config in cases:
			with self.subTest(config=config):
				proc, summary, _ = self.run_summary(config)
				self.assertEqual(proc.returncode, 0, proc.stderr)
				self.assertIn("- **Earliest failed step:** Run the MAD suite", summary)
				self.assertNotIn(SCRATCH, summary)
				self.assertNotIn("Traceback", proc.stderr)
		proc, summary, _ = self.run_summary({
			"test-results": response({"result": "unknown", "testFailures": []}),
			"build-results": {"mode": "endless"},
		}, timeout=15)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("build report exceeded the bounded read limit", summary)

	def test_missing_results_and_previous_suite_attribution(self):
		# No marker and no derived data directory yet.
		proc, summary, _ = self.run_summary({}, include_derived=False)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("no result bundle from this step was found", summary)

		# Marker exists, no bundle.
		self.make_marker("mad")
		proc, summary, _ = self.run_summary({})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("no result bundle from this step was found", summary)

		# An earlier suite's bundle must not answer for the MAD step.
		earlier = self.marker_ns - 2_000_000_000
		self.make_bundle("Test-MADBarcodes-2026.12.30_00-00-00--0000.xcresult", mtime_ns=earlier)
		config = {
			"by_bundle": {
				"Test-MADBarcodes-": {"test-results": response(test_failure("MADBarcodesTests/testBarcodes"))},
				"Test-MAD-": {"test-results": response(test_failure("MADTests/testMine"))},
			},
		}
		proc, summary, _ = self.run_summary(config)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("no result bundle from this step was found", summary)
		self.assertNotIn("MADBarcodesTests", summary)
		self.assertNotIn("testMine", summary)

		# The step's own bundle wins over an earlier suite's bundle.
		self.make_bundle("Test-MAD-2026.12.30_00-01-00--0000.xcresult")
		proc, summary, _ = self.run_summary(config)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("`MADTests/testMine`", summary)
		self.assertNotIn("MADBarcodesTests", summary)

	def test_stale_same_scheme_bundle_is_ignored(self):
		self.make_marker("mad")
		self.make_bundle(
			"Test-MAD-2026.12.30_00-00-00--0000.xcresult",
			mtime_ns=self.marker_ns - 1_000_000_000,
		)
		proc, summary, _ = self.run_summary({
			"test-results": response(test_failure("MADTests/testStale")),
		})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("no result bundle from this step was found", summary)
		self.assertNotIn("testStale", summary)

	def test_build_failure_uses_fixed_category_without_message(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		proc, summary, _ = self.run_summary({
			"test-results": response({"result": "unknown", "failedTests": 0, "testFailures": []}),
			"build-results": response({
				"status": "failed",
				"errors": [{
					"issueType": "Error",
					"message": "SYNTHETIC BUILD MESSAGE /Users/Fake/Private Folder/x.mad password=\"SYNTHETIC\" " + SCRATCH,
				}],
			}),
		})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("- **Failure category:** Build failure before tests could run.", summary)
		for forbidden in ("SYNTHETIC", "/Users", "Fake", "x.mad", "password", SCRATCH, "Reason:"):
			self.assertNotIn(forbidden, summary)

	def test_passed_and_fixed_result_sentences(self):
		self.make_marker("mad")
		self.make_bundle("Test-MAD-2026.12.30_00-00-00--0000.xcresult")
		cases = (
			({"result": "Passed", "testFailures": []}, "reports Passed; the failed step is not a failing test"),
			({"result": "Skipped", "testFailures": []}, "reports Skipped; no failing test was recorded"),
			({"result": "Expected Failure", "testFailures": []}, "reports Expected Failure; no failing test was recorded"),
			({"result": "Failed", "testFailures": []}, "Test run failed without a recorded failing test"),
			({"result": "unknown", "testFailures": []}, "reports no recognized test failure"),
			({"result": SCRATCH, "testFailures": []}, "reports no recognized test failure"),
		)
		for payload, expected in cases:
			with self.subTest(result=payload.get("result")):
				config = {
					"test-results": response(payload),
					"build-results": response({"status": "succeeded", "errors": []}),
				}
				proc, summary, _ = self.run_summary(config)
				self.assertEqual(proc.returncode, 0, proc.stderr)
				self.assertIn(expected, summary)
				self.assertNotIn(SCRATCH, summary)

	def test_attempt_earliest_step_and_where_to_look(self):
		proc, summary, _ = self.run_summary(
			{"test-results": response(test_failure("MADTests/testExample"))},
			outcomes={"STEP_MAD": "failure", "STEP_MACOS_SMOKE": "failure"},
		)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("- **Run attempt:** 3 (run ID 900001)", summary)
		self.assertIn("- **Earliest failed step:** Run the MAD suite", summary)
		self.assertIn('- **Where to look:** the "Run the MAD suite" step log in this run.', summary)

		proc, summary, _ = self.run_summary(
			{},
			outcomes={"STEP_CHOOSE_SIMULATOR": "failure"},
			include_derived=False,
		)
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("- **Earliest failed step:** Choose an available iPhone simulator", summary)
		self.assertIn('- **Where to look:** the "Choose an available iPhone simulator" step log in this run.', summary)
		self.assertNotIn("Test detail", summary)

		proc, summary, _ = self.run_summary({}, outcomes={})
		self.assertEqual(proc.returncode, 0, proc.stderr)
		self.assertIn("- **Earliest failed step:** not identified from step outcomes", summary)

	def test_workflow_wiring_and_fixed_output_only(self):
		macos = MACOS_WORKFLOW.read_text(encoding="utf-8")
		self.assertIn("if: failure() && env.MAD_DERIVED_DATA != ''", macos)
		self.assertIn("name: macos-test-results", macos)
		self.assertIn("path: ${{ env.MAD_DERIVED_DATA }}/Logs/Test", macos)
		self.assertIn("if-no-files-found: ignore", macos)
		self.assertIn("- name: Summarize the verification failure", macos)
		script = self.script
		for free_form in ("failureText", "errorCount", "sourceURL", '"message"', "subprocess.run"):
			self.assertNotIn(free_form, script)
		linux = LINUX_WORKFLOW.read_text(encoding="utf-8")
		step = (
			"      - name: Test the Compressor ensure lock\n"
			"        run: python3 -I -B Compressor/tests/ensure_lock_test.py\n"
		)
		self.assertIn(step, linux)


if __name__ == "__main__":
	unittest.main(verbosity=2)
