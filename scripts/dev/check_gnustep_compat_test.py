#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Tests for the GNUstepCompat tree and inventory checker.

Run with: python3 -I scripts/dev/check_gnustep_compat_test.py
"""

import io
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import check_gnustep_compat

MANIFEST = """# test manifest
[common]
Common/FOO+Bar.m

[linux]
Linux/FOO+Linux.m

[windows]
Windows/FOO+Win.m
"""


class CheckGNUstepCompatTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.root = Path(self._tmp.name)

	def tearDown(self):
		self._tmp.cleanup()

	def write(self, relpath, text=""):
		path = self.root / relpath
		path.parent.mkdir(parents=True, exist_ok=True)
		path.write_text(text, encoding="utf-8")
		return path

	def write_preludes(self, common_imports=("FOO+Bar.h",)):
		imports = "\n".join('#import "%s"' % name for name in common_imports)
		self.write("GNUstepCompat/Common/MADCompatCommon.h",
			'#ifndef MADCompatCommon_h\n#define MADCompatCommon_h\n%s\n#endif\n' % imports)
		self.write("GNUstepCompat/Linux/MADCompat.h",
			'#include "MADCompatCommon.h"\n')
		self.write("GNUstepCompat/Windows/MADCompat.h",
			'#include "MADCompatCommon.h"\n')
		self.write("Linux/CMakeLists.txt", 'file(STRINGS ".../GNUstepCompat/sources.txt" x)\n')
		self.write("Windows/Engine/build.ps1", '$c = "GNUstepCompat\\sources.txt"\n')

	def base_tree(self):
		self.write("GNUstepCompat/sources.txt", MANIFEST)
		self.write("GNUstepCompat/Common/FOO+Bar.h", "@interface NSObject (MADCompatBar)\n@end\n")
		self.write("GNUstepCompat/Common/FOO+Bar.m",
			'#import "FOO+Bar.h"\n@implementation NSObject (MADCompatBar)\n@end\n')
		self.write("GNUstepCompat/Linux/FOO+Linux.h", "@interface NSObject (MADCompatLinux)\n@end\n")
		self.write("GNUstepCompat/Linux/FOO+Linux.m",
			'#import "FOO+Linux.h"\n@implementation NSObject (MADCompatLinux)\n@end\n')
		self.write("GNUstepCompat/Windows/FOO+Win.h", "@interface NSObject (MADCompatWin)\n@end\n")
		self.write("GNUstepCompat/Windows/FOO+Win.m",
			'#import "FOO+Win.h"\n@implementation NSObject (MADCompatWin)\n@end\n')
		self.write_preludes()

	def test_coherent_tree_passes(self):
		self.base_tree()
		self.assertEqual(check_gnustep_compat.check_tree(self.root), [])
		with redirect_stdout(io.StringIO()):
			self.assertEqual(check_gnustep_compat.main(["--root", str(self.root)]), 0)

	def test_unregistered_implementation_is_reported(self):
		self.base_tree()
		self.write("GNUstepCompat/Common/Extra.h", "")
		self.write("GNUstepCompat/Common/Extra.m", "")
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("unregistered implementation file: Common/Extra.m" in p for p in problems), problems)

	def test_missing_manifest_file_is_reported(self):
		self.base_tree()
		(self.root / "GNUstepCompat/Linux/FOO+Linux.m").unlink()
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("missing file: Linux/FOO+Linux.m" in p for p in problems), problems)

	def test_duplicate_registration_is_reported(self):
		self.base_tree()
		text = (self.root / "GNUstepCompat/sources.txt").read_text()
		text += "Common/FOO+Bar.m\n"
		(self.root / "GNUstepCompat/sources.txt").write_text(text)
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("%s is listed in" % "Common/FOO+Bar.m" in p for p in problems), problems)

	def test_wrong_section_is_reported(self):
		self.base_tree()
		text = (self.root / "GNUstepCompat/sources.txt").read_text()
		text = text.replace("Windows/FOO+Win.m", "Linux/FOO+Win.m")
		(self.root / "GNUstepCompat/sources.txt").write_text(text)
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("must live under Windows/" in p for p in problems), problems)

	def test_duplicate_category_and_method_are_reported(self):
		self.base_tree()
		self.write("GNUstepCompat/Common/FOO+Bar.m",
			'#import "FOO+Bar.h"\n@implementation NSObject (MADCompatBar)\n- (void)one:(id)a two:(id)b {}\n- (void)one:(id)x two:(id)y {}\n@end\n')
		self.write("GNUstepCompat/Common/DUP.m", "@implementation NSObject (MADCompatBar)\n@end\n")
		text = (self.root / "GNUstepCompat/sources.txt").read_text().replace(
			"Common/FOO+Bar.m", "Common/FOO+Bar.m\nCommon/DUP.m")
		(self.root / "GNUstepCompat/sources.txt").write_text(text)
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("duplicate category registration" in p for p in problems), problems)
		self.assertTrue(any("implemented twice" in p for p in problems), problems)

	def test_missing_local_import_is_reported(self):
		self.base_tree()
		self.write("GNUstepCompat/Common/FOO+Bar.m",
			'#import "DoesNotExist.h"\n@implementation NSObject (MADCompatBar)\n@end\n')
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("DoesNotExist.h" in p for p in problems), problems)

	def test_common_import_must_not_come_from_an_overlay(self):
		self.base_tree()
		self.write("GNUstepCompat/Common/FOO+Bar.m",
			'#import "FOO+Win.h"\n#import "FOO+Bar.h"\n@implementation NSObject (MADCompatBar)\n@end\n')
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("not on the include path for common" in p for p in problems), problems)

	def test_missing_prelude_import_is_reported(self):
		self.base_tree()
		self.write_preludes(common_imports=())
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("is not imported by MADCompatCommon.h" in p for p in problems), problems)

	def test_retired_file_is_reported(self):
		self.base_tree()
		self.write("GNUstepCompat/Common/NSCoder+TopLevel.m", "")
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("retired compat file" in p for p in problems), problems)

	def test_legacy_directory_and_apple_isolation_are_reported(self):
		self.base_tree()
		self.write("Linux/Compat/old.m", "")
		self.write("MAD/MAD.xcodeproj/project.pbxproj", "/* GNUstepCompat */")
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("legacy compat directory" in p for p in problems), problems)
		self.assertTrue(any("Apple build input references GNUstepCompat" in p for p in problems), problems)

	def test_missing_manifest_consumer_is_reported(self):
		self.base_tree()
		self.write("Windows/Engine/build.ps1", "# nothing\n")
		problems = check_gnustep_compat.check_tree(self.root)
		self.assertTrue(any("Windows build does not read GNUstepCompat/sources.txt" in p for p in problems), problems)

	def test_missing_root_exits_two(self):
		err = io.StringIO()
		with redirect_stderr(err):
			status = check_gnustep_compat.main(["--root", str(self.root / "absent")])
		self.assertEqual(status, 2)
		self.assertIn("error:", err.getvalue())

	def test_read_only(self):
		self.base_tree()
		files = sorted(p for p in self.root.rglob("*") if p.is_file())
		before = {p: p.read_bytes() for p in files}
		check_gnustep_compat.check_tree(self.root)
		after = {p: p.read_bytes() for p in sorted(self.root.rglob("*")) if p.is_file()}
		self.assertEqual(before, after)


if __name__ == "__main__":
	unittest.main()
