#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Tests for scripts/dev/build-info.sh.

Run with: python3 -I scripts/dev/build_info_test.py
"""

import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "build-info.sh"
CHECK_FRESHNESS = HERE / "check_framework_freshness.py"
REPO = HERE.parents[1]

MANIFEST = """\
schema: "1"
next_release: "0.8.0"
next_tag: "v0.8.0"
published_release: "0.7.0"
published_tag: "v0.7.0"
macos_app_version: "0.8.0"
windows_app_version: "0.8.0"
ios_app_version: "9.0"
ios_build_floor: "0"
engine_version: "9.0"
published_engine_revision: "r4433"
container_major: "1"
container_minor: "0"
store_revision: "2"
serve_protocol_version: "2"
"""


class BuildInfoTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.root = Path(self._tmp.name)

	def tearDown(self):
		self._tmp.cleanup()

	def write(self, relpath, text):
		path = self.root / relpath
		path.parent.mkdir(parents=True, exist_ok=True)
		path.write_text(text, encoding="utf-8")
		return path

	def make_repo(self):
		manifest = self.write("Versions.yml", MANIFEST)
		subprocess.run(["git", "init", "-q", str(self.root)], check=True)
		subprocess.run(["git", "-C", str(self.root), "add", "."], check=True)
		subprocess.run(
			["git", "-C", str(self.root), "-c", "user.email=t@example.com",
			 "-c", "user.name=T", "commit", "-qm", "base"], check=True)
		return manifest

	def run_script(self, manifest, output, fmt, app_version="0.8.0",
				   app_build="7", extra=()):
		return subprocess.run(
			[str(SCRIPT), "--manifest", str(manifest), "--output", str(output),
			 "--format", fmt, "--app-version", app_version,
			 "--app-build", app_build, *extra],
			capture_output=True, text=True, cwd=str(self.root))

	def make_frameworks(self, with_versions=True):
		frameworks = self.root / "Frameworks"
		expected = {}
		specs = (
			("MADFoundation", b"foundation-binary"),
			("MAD", b"mad-binary"),
			("MADSqlite3", b"sqlite-binary"),
		)
		for name, payload in specs:
			framework = frameworks / f"{name}.framework"
			if with_versions and name != "MADSqlite3":
				binary = framework / "Versions" / "A" / name
				binary.parent.mkdir(parents=True)
				binary.write_bytes(payload)
				current = framework / "Versions" / "Current"
				current.symlink_to("A")
			else:
				binary = framework / name
				binary.parent.mkdir(parents=True)
				binary.write_bytes(payload)
			expected[name] = hashlib.sha256(payload).hexdigest()
		return frameworks, expected

	def test_plist_contains_identity_from_manifest(self):
		manifest = self.make_repo()
		output = self.root / "identity.plist"
		result = self.run_script(manifest, output, "plist")
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertEqual(values["MADAppVersion"], "0.8.0")
		self.assertEqual(values["MADAppBuild"], "7")
		self.assertEqual(values["MADBuildNumber"], "1")
		self.assertEqual(values["MADEngineVersion"], "9.0")
		self.assertEqual(values["MADEngineRevision"], "r1")
		self.assertEqual(values["MADContainerFormat"], "1.0")
		self.assertEqual(values["MADStoreRevision"], "2")
		self.assertEqual(values["MADServeProtocolVersion"], "2")
		self.assertEqual(len(values["MADSourceCommit"]), 40)
		self.assertEqual(values["MADSourceCommitShort"], values["MADSourceCommit"][:8])
		self.assertFalse(values["MADSourceDirty"])

	def test_json_matches_plist_fields(self):
		manifest = self.make_repo()
		output = self.root / "identity.json"
		result = self.run_script(manifest, output, "json")
		self.assertEqual(result.returncode, 0, result.stderr)
		values = json.loads(output.read_text(encoding="utf-8"))
		self.assertEqual(values["MADAppVersion"], "0.8.0")
		self.assertEqual(values["MADBuildNumber"], "1")
		self.assertEqual(values["MADEngineVersion"], "9.0")
		self.assertEqual(values["MADEngineRevision"], "r1")
		self.assertEqual(values["MADContainerFormat"], "1.0")
		self.assertIs(values["MADSourceDirty"], False)
		self.assertEqual(len(values["MADSourceCommit"]), 40)

	def test_dirty_tree_is_marked(self):
		manifest = self.make_repo()
		self.write("untracked.txt", "x")
		output = self.root / "identity.plist"
		result = self.run_script(manifest, output, "plist")
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertTrue(values["MADSourceDirty"])

	def test_outside_git_reports_unknown(self):
		manifest = self.write("Versions.yml", MANIFEST)
		output = self.root / "identity.plist"
		result = self.run_script(manifest, output, "plist")
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertEqual(values["MADSourceCommit"], "unknown")
		self.assertEqual(values["MADSourceCommitShort"], "unknown")
		self.assertEqual(values["MADBuildNumber"], "0")
		self.assertEqual(values["MADEngineRevision"], "r0")
		self.assertFalse(values["MADSourceDirty"])

	def test_overrides_supply_identity_without_git(self):
		manifest = self.write("Versions.yml", MANIFEST)
		output = self.root / "identity.plist"
		commit = "0123456789abcdef0123456789abcdef01234567"
		result = self.run_script(
			manifest, output, "plist", extra=(
				"--commit", commit, "--build-number", "5163",
				"--dirty", "false"))
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertEqual(values["MADBuildNumber"], "5163")
		self.assertEqual(values["MADEngineRevision"], "r5163")
		self.assertEqual(values["MADSourceCommit"], commit)
		self.assertEqual(values["MADSourceCommitShort"], commit[:8])
		self.assertFalse(values["MADSourceDirty"])

	def test_dirty_override_is_marked(self):
		manifest = self.write("Versions.yml", MANIFEST)
		output = self.root / "identity.plist"
		result = self.run_script(
			manifest, output, "plist",
			extra=("--commit", "unknown", "--build-number", "0",
				   "--dirty", "true"))
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertTrue(values["MADSourceDirty"])

	def test_build_number_rejects_non_numeric(self):
		manifest = self.write("Versions.yml", MANIFEST)
		output = self.root / "identity.plist"
		result = self.run_script(
			manifest, output, "plist", extra=("--build-number", "nope"))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("--build-number", result.stderr)

	def test_no_frameworks_dir_omits_framework_digests(self):
		manifest = self.make_repo()
		output = self.root / "identity.plist"
		result = self.run_script(manifest, output, "plist")
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertNotIn("MADFrameworkDigests", values)

	def test_plist_records_framework_digests(self):
		manifest = self.make_repo()
		frameworks, expected = self.make_frameworks()
		output = self.root / "identity.plist"
		result = self.run_script(
			manifest, output, "plist",
			extra=("--frameworks-dir", str(frameworks)))
		self.assertEqual(result.returncode, 0, result.stderr)
		values = plistlib.loads(output.read_bytes())
		self.assertEqual(values["MADFrameworkDigests"], expected)
		self.assertEqual(values["MADSourceCommitShort"], values["MADSourceCommit"][:8])

	def test_json_records_framework_digests(self):
		manifest = self.make_repo()
		frameworks, expected = self.make_frameworks()
		output = self.root / "identity.json"
		result = self.run_script(
			manifest, output, "json",
			extra=("--frameworks-dir", str(frameworks)))
		self.assertEqual(result.returncode, 0, result.stderr)
		values = json.loads(output.read_text(encoding="utf-8"))
		self.assertEqual(values["MADFrameworkDigests"], expected)
		self.assertEqual(values["MADBuildNumber"], "1")

	def test_frameworks_dir_errors_are_explicit(self):
		manifest = self.make_repo()
		output = self.root / "identity.plist"
		result = self.run_script(
			manifest, output, "plist",
			extra=("--frameworks-dir", str(self.root / "missing")))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("--frameworks-dir", result.stderr)

		empty = self.root / "empty-frameworks"
		empty.mkdir()
		result = self.run_script(
			manifest, output, "plist",
			extra=("--frameworks-dir", str(empty)))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("no *.framework directories", result.stderr)

		broken = self.root / "broken-frameworks"
		(broken / "MAD.framework" / "Versions" / "A").mkdir(parents=True)
		result = self.run_script(
			manifest, output, "plist",
			extra=("--frameworks-dir", str(broken)))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("has no binary", result.stderr)


FRAMEWORK_NAMES = (
	"MADFoundation", "MADDataStructures", "MADCocoaExtensions", "MADFileManager",
	"MADAPI", "MADSqlite3", "MADTds", "MADTdsClient", "MADMySQL",
	"MADPostgres", "MADBarcodes", "MAD",
)
BASE_NS = 1_700_000_000_000_000_000


class FrameworkFreshnessTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.root = Path(self._tmp.name)
		self.addCleanup(self._tmp.cleanup)

	def make_tree(self, base, names=FRAMEWORK_NAMES, layout="versions",
				  product_ns=BASE_NS + 1_000_000_000, source_ns=BASE_NS):
		repo = base / "repo"
		products = base / "products"
		repo.mkdir(parents=True)
		products.mkdir(parents=True)
		for name in names:
			source = repo / name / "Source" / "Main.m"
			source.parent.mkdir(parents=True)
			source.write_text("// source\n", encoding="utf-8")
			os.utime(source, ns=(source_ns, source_ns))
			framework = products / f"{name}.framework"
			if layout == "versions":
				binary = framework / "Versions" / "A" / name
				binary.parent.mkdir(parents=True)
				(framework / "Versions" / "Current").symlink_to("A")
			else:
				binary = framework / name
				binary.parent.mkdir(parents=True)
			binary.write_bytes(b"product-" + name.encode("utf-8"))
			os.utime(binary, ns=(product_ns, product_ns))
		return repo, products

	def run_check(self, repo, products, extra=()):
		return subprocess.run(
			[sys.executable, "-I", str(CHECK_FRESHNESS),
			 "--repo", str(repo), "--products", str(products), *extra],
			capture_output=True, text=True)

	def test_fresh_products_pass_default_twelve(self):
		repo, products = self.make_tree(self.root / "fresh")
		result = self.run_check(repo, products)
		self.assertEqual(result.returncode, 0, result.stderr)
		self.assertIn("Framework products are fresh (12/12", result.stdout)

	def test_flat_framework_layout_passes(self):
		repo, products = self.make_tree(self.root / "flat", layout="flat")
		result = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertEqual(result.returncode, 0, result.stderr)

	def test_equal_mtime_is_fresh_but_older_product_fails(self):
		repo, products = self.make_tree(
			self.root / "equal", names=("MAD",),
			product_ns=BASE_NS, source_ns=BASE_NS)
		result = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertEqual(result.returncode, 0, result.stderr)
		product = products / "MAD.framework" / "Versions" / "A" / "MAD"
		os.utime(product, ns=(BASE_NS - 1, BASE_NS - 1))
		stale = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertNotEqual(stale.returncode, 0)
		self.assertIn("framework product is stale: MAD", stale.stderr)
		self.assertIn(str((repo / "MAD" / "Source" / "Main.m").resolve()), stale.stderr)
		self.assertIn(str(product.parent.parent / "Current" / "MAD"), stale.stderr)

	def test_newest_source_is_named(self):
		repo, products = self.make_tree(self.root / "newest", names=("MAD",))
		newer = repo / "MAD" / "Source" / "Newer.m"
		newer.write_text("// newer\n", encoding="utf-8")
		os.utime(newer, ns=(BASE_NS + 5_000_000_000, BASE_NS + 5_000_000_000))
		result = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("framework product is stale: MAD", result.stderr)
		self.assertIn(str(newer.resolve()), result.stderr)
		self.assertIn("1 source file(s) are newer than the product", result.stderr)

	def test_tests_build_outputs_and_docs_are_excluded(self):
		repo, products = self.make_tree(self.root / "excluded", names=("MAD",))
		newer_ns = BASE_NS + 10_000_000_000
		ignored = [
			repo / "MAD" / "MADTests" / "Newer.m",
			repo / "MAD" / "Tests" / "Newer.m",
			repo / "MAD" / "TestDatabase" / "Newer.m",
			repo / "MAD" / "build" / "Newer.m",
			repo / "MAD" / "Build" / "Newer.m",
			repo / "MAD" / "DerivedData" / "Newer.m",
			repo / "MAD" / ".git" / "Newer.m",
			repo / "MAD" / "xcuserdata" / "Newer.m",
			repo / "MAD" / "MAD.docc" / "Newer.md",
			repo / "MAD" / "AGENTS.md",
			repo / "MAD" / "README.md",
			repo / "MAD" / "notes.txt",
			repo / "MAD" / ".DS_Store",
		]
		for path in ignored:
			path.parent.mkdir(parents=True, exist_ok=True)
			path.write_text("newer ignored input\n", encoding="utf-8")
			os.utime(path, ns=(newer_ns, newer_ns))
		result = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertEqual(result.returncode, 0, result.stderr)

	def test_resources_and_project_file_are_relevant_inputs(self):
		for relative in ("Resources/Info.plist", "MAD.xcodeproj/project.pbxproj"):
			with self.subTest(relative=relative):
				repo, products = self.make_tree(
					self.root / relative.replace("/", "-"), names=("MAD",))
				newer = repo / "MAD" / relative
				newer.parent.mkdir(parents=True, exist_ok=True)
				newer.write_text("newer build input\n", encoding="utf-8")
				os.utime(newer, ns=(BASE_NS + 10_000_000_000, BASE_NS + 10_000_000_000))
				result = self.run_check(repo, products, extra=("--framework", "MAD"))
				self.assertNotEqual(result.returncode, 0)
				self.assertIn("framework product is stale: MAD", result.stderr)
				self.assertIn(str(newer.resolve()), result.stderr)

	def test_missing_product_and_missing_source_fail(self):
		repo, products = self.make_tree(self.root / "missing-product", names=("MAD",))
		(products / "MAD.framework" / "Versions" / "A" / "MAD").unlink()
		result = self.run_check(repo, products, extra=("--framework", "MAD"))
		self.assertNotEqual(result.returncode, 0)
		self.assertIn("framework product binary missing: MAD", result.stderr)
		self.assertIn("without --no-frameworks", result.stderr)

		repo2, products2 = self.make_tree(self.root / "missing-source", names=("MAD",))
		shutil.rmtree(repo2 / "MAD")
		result2 = self.run_check(repo2, products2, extra=("--framework", "MAD"))
		self.assertNotEqual(result2.returncode, 0)
		self.assertIn("framework source directory missing: MAD", result2.stderr)

	def test_mac_build_wires_digests_and_freshness(self):
		text = (REPO / "Mac" / "build.sh").read_text(encoding="utf-8")
		self.assertIn('--frameworks-dir "${cli_frameworks}"', text)
		self.assertIn('--frameworks-dir "${FRAMEWORKS_DIR}"', text)
		self.assertIn("check_framework_freshness()", text)
		self.assertIn("check_framework_freshness.py", text)
		self.assertIn("\ncheck_framework_freshness\n", text)


if __name__ == "__main__":
	unittest.main()
