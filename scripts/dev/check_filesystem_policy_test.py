#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Tests for the filesystem ownership policy checker.

Run with: python3 -I scripts/dev/check_filesystem_policy_test.py
"""

import io
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import check_filesystem_policy


class CheckFilesystemPolicyTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.root = Path(self._tmp.name)
		self.write("MADFoundation/Source/MADURLFactory.m", "// policy\n")
		self.write("MADFoundation/Source/MADFileSystemPath.m", "// policy\n")
		self.write("Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs", "// policy\n")
		for tree in check_filesystem_policy.REQUIRED_TREES:
			(self.root / tree).mkdir(parents=True, exist_ok=True)

	def tearDown(self):
		self._tmp.cleanup()

	def write(self, relpath, text):
		path = self.root / relpath
		path.parent.mkdir(parents=True, exist_ok=True)
		path.write_text(text, encoding="utf-8")
		return path

	def rules(self):
		return [(v["rule"], v["line"]) for v in check_filesystem_policy.scan(self.root)]

	def test_clean_caller_using_policy_is_accepted(self):
		self.write("CLI/Source/Commands/Clean.m", """
#import <MADFoundation/MADURLFactory.h>
static void clean(NSURL *destination) {
	NSURL *dir = [MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"run" identifier:@"id"];
	NSString *name = [MADURLFactory publicationManifestFileName];
	NSString *user = destination.path;
	[NSData dataWithContentsOfURL:destination options:0 error:NULL];
	(void)dir; (void)name; (void)user;
}
""")
		self.assertEqual(check_filesystem_policy.scan(self.root), [])
		with redirect_stdout(io.StringIO()):
			self.assertEqual(check_filesystem_policy.main(["--root", str(self.root)]), 0)

	def test_policy_modules_and_tests_may_use_raw_roots(self):
		self.write("MADFoundation/Source/MADURLFactory.m",
				   '@"generation.json"; NSTemporaryDirectory(); getenv("TMPDIR");\n')
		self.write("MAD/MADTests/FixtureTests.m",
				   '@".mad-build-x.mad"; NSTemporaryDirectory(); MultiByteToWideChar(0,0,0,0,0,0);\n')
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_protocol_token_and_legacy_contract_are_allowed(self):
		self.write("MAD/Source/Marker.m", '@"mad-pin"; @"mad-stage"; @"mad-sqlite-result";\n')
		self.write("MAD/Source/rptq/store/MADLegacyStoreConversion.m",
				   'NSString * const MADLegacyStoreDirectory = @"StoreContent";\n')
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_comments_are_not_violations(self):
		self.write("MAD/Source/Comment.m", """
// NSTemporaryDirectory() and ".mad-export-x.part" are described here.
/* getenv("TMPDIR") and @"generation.json" in a block comment */
static void keep(void) {}
""")
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_root_selection_is_detected_with_line_number(self):
		self.write("MAD/Source/Bad.m", "static void f(void) {\n\tNSString *p = NSTemporaryDirectory();\n}\n")
		violations = check_filesystem_policy.scan(self.root)
		self.assertEqual([(v["rule"], v["line"]) for v in violations], [("root-selection", 2)])
		with redirect_stderr(io.StringIO()), redirect_stdout(io.StringIO()):
			self.assertEqual(check_filesystem_policy.main(["--root", str(self.root)]), 1)

	def test_root_environment_selection_is_detected(self):
		self.write("CLI/Source/Bad.m", 'const char *p = getenv("TMPDIR");\n')
		self.assertEqual(self.rules(), [("root-selection", 1)])
		self.write("CLI/Source/Bad.m", 'NSString *p = [NSProcessInfo processInfo].environment[@"LOCALAPPDATA"];\n')
		self.assertEqual(self.rules(), [("root-selection", 1)])

	def test_dotnet_temp_and_appdata_roots_are_detected(self):
		self.write("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
				   'string p = Path.Combine(Path.GetTempPath(), "x");\n')
		self.assertEqual(self.rules(), [("root-selection", 1)])
		self.write("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
				   'string p = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);\n')
		self.assertEqual(self.rules(), [("root-selection", 1)])

	def test_mad_owned_naming_is_detected(self):
		cases = [
			('NSString *n = @".mad-build-abc.mad";', "dot-prefixed MAD staging/name"),
			('NSString *n = @"mad-session-abc";', "mad-prefixed MAD name"),
			('NSString *n = @"generation.json";', "publication filename"),
			('NSString *n = @"publication-format.json";', "publication filename"),
			('NSString *n = @".publication.lock";', "publication filename"),
			('NSString *n = [g stringByAppendingString:@".telemetry.json"];', "result/layout cache suffix"),
			('NSString *n = [g stringByAppendingString:@".maddb-journal"];', "result/layout cache suffix"),
			('NSString *n = @"index.json";', "credential filename"),
			('NSString *n = @"checkpoint-3.mad";', "recovery filename"),
			('NSString *n = @"store.sqlite";', "document/working-copy format name"),
			('NSString *n = @"preview.pdf";', "document/working-copy format name"),
		]
		for source, label in cases:
			with self.subTest(source=source):
				self.write("MAD/Source/Bad.m", source + "\n")
				violations = check_filesystem_policy.scan(self.root)
				self.assertEqual(len(violations), 1, violations)
				self.assertEqual(violations[0]["rule"], "owned-naming")
				self.assertIn(label, violations[0]["detail"])

	def test_csharp_owned_naming_is_detected(self):
		self.write("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
				   'string p = Path.Combine(temp, $"mad-export-{Guid.NewGuid():N}.html");\n')
		self.assertEqual(self.rules(), [("owned-naming", 1)])

	def test_user_supplied_and_ordinary_names_are_not_flagged(self):
		self.write("MAD/Source/Good.m", """
static void f(NSURL *userURL, NSString *name) {
	NSString *path = userURL.path;
	NSString *sibling = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
	NSString *report = @"Report.mad";
	NSString *ext = @"maddb";
	(void)sibling; (void)report; (void)ext;
}
""")
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_duplicate_wide_path_conversion_is_detected(self):
		self.write("MAD/Source/Bad.m", "int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);\n")
		self.assertEqual(self.rules(), [("duplicate-path-conversion", 1)])
		# The allowed encoding boundaries are not flagged.
		self.write("MAD/Source/Bad.m", "int n = 0;\n")
		self.write("MADFoundation/Source/MADFileSystemPath.m", "MultiByteToWideChar(...);\n")
		self.write("CLI/Source/Output/MADCLIRowOutput.m", "MultiByteToWideChar(...);\n")
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_application_owned_filenames_are_detected_outside_policy_modules(self):
		cases = [
			("MAD/Source/Bad.m", 'NSString *a = @"preferences.json";\n', "application preference filename"),
			("MAD/Source/Bad.m", 'NSString *a = @"recent.json";\n', "application preference filename"),
			("MAD/Source/Bad.m", 'NSString *a = @"preview-temp.html";\n', "application preview filename"),
			("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
			 'string p = $"preview-{Guid.NewGuid():N}.html";\n', "application preview filename"),
			("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
			 'string p = Path.Combine(temp, "preferences.json");\n', "application preference filename"),
			("MAD/Source/Bad.m", 'NSString *n = @"preferences" @".json";\n', "application preference filename"),
			("Windows/App/Mad.Designer.Windows/Views/Bad.cs",
			 'string p = "preview-" + "temp.html";\n', "application preview filename"),
		]
		for relpath, source, label in cases:
			with self.subTest(source=source):
				self.write("MAD/Source/Bad.m", "// no violation\n")
				self.write("Windows/App/Mad.Designer.Windows/Views/Bad.cs", "string p = userPath;\n")
				self.write(relpath, source)
				violations = check_filesystem_policy.scan(self.root)
				self.assertEqual(len(violations), 1, violations)
				self.assertEqual(violations[0]["rule"], "owned-naming")
				self.assertIn(label, violations[0]["detail"])
		# The designated WPF policy module may construct its own names.
		self.write("MAD/Source/Bad.m", "// no violation\n")
		self.write("Windows/App/Mad.Designer.Windows/Views/Bad.cs", "string p = userPath;\n")
		self.write("Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs",
				   'const string p = $"preview-{Guid.NewGuid():N}.html";\n')
		self.assertEqual(check_filesystem_policy.scan(self.root), [])

	def test_missing_or_renamed_source_tree_is_reported(self):
		import shutil
		shutil.rmtree(self.root / "CLI/Source")
		with self.assertRaises(RuntimeError) as context:
			check_filesystem_policy.scan(self.root)
		self.assertIn("missing monitored source tree", str(context.exception))
		self.assertIn("CLI/Source", str(context.exception))
		with redirect_stderr(io.StringIO()) as err, redirect_stdout(io.StringIO()):
			self.assertEqual(check_filesystem_policy.main(["--root", str(self.root)]), 2)
		self.assertIn("CLI/Source", err.getvalue())

	def test_unmonitored_source_language_is_reported(self):
		self.write("MAD/Source/NewWorker.swift", "let path = \"/tmp/x\"\n")
		with self.assertRaises(RuntimeError) as context:
			check_filesystem_policy.scan(self.root)
		self.assertIn("unmonitored source language .swift", str(context.exception))

	def test_cpp_and_hpp_files_are_scanned(self):
		self.write("MADDataStructures/Source/Extra.cpp", 'const char *p = "preferences.json";\n')
		self.assertEqual(self.rules(), [("owned-naming", 1)])

	def test_json_output_and_usage_errors(self):
		self.write("MAD/Source/Bad.m", "NSString *p = NSTemporaryDirectory();\n")
		out = io.StringIO()
		with redirect_stdout(out):
			code = check_filesystem_policy.main(["--root", str(self.root), "--json"])
		self.assertEqual(code, 1)
		import json
		payload = json.loads(out.getvalue())
		self.assertEqual(payload["violations"][0]["rule"], "root-selection")
		with redirect_stderr(io.StringIO()):
			self.assertEqual(check_filesystem_policy.main(["--root", str(self.root / "missing")]), 2)


if __name__ == "__main__":
	unittest.main()
