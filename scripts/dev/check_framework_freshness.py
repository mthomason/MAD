#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Verify that built MAD framework products are newer than their sources.

Used by Mac/build.sh after build_frameworks() (and before assembling the app or
CLI, including --no-frameworks) so stale products cannot be packaged as current
builds.  For each framework, the product binary in PRODUCTS/<Name>.framework is
compared with the newest relevant source/header/resource/project file in
<repo>/<Name>.  Tests, build outputs and DerivedData are excluded.  The check
fails (not warns) with the framework, product and offending source named.

Run with:
    python3 -I scripts/dev/check_framework_freshness.py --products DIR
    python3 -I scripts/dev/check_framework_freshness.py --repo ROOT --products DIR
"""

from __future__ import annotations

import argparse
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

# Mirrors FRAMEWORKS in Mac/build.sh.
FRAMEWORKS = (
	"MADFoundation",
	"MADDataStructures",
	"MADCocoaExtensions",
	"MADFileManager",
	"MADAPI",
	"MADSqlite3",
	"MADTds",
	"MADTdsClient",
	"MADMySQL",
	"MADPostgres",
	"MADBarcodes",
	"MAD",
)

EXCLUDED_DIR_NAMES = {
	"Tests",
	"TestDatabase",
	"Build",
	"build",
	"DerivedData",
	".git",
	".build",
	"xcuserdata",
}

# Source, header, resource and Xcode project inputs that affect a framework product.
RELATED_SUFFIXES = {
	".m", ".mm", ".h", ".hh", ".hpp", ".hxx",
	".c", ".cc", ".cpp", ".cxx", ".swift",
	".s", ".S", ".metal",
	".xib", ".storyboard", ".plist", ".strings", ".stringsdict",
	".xcstrings", ".xcprivacy", ".entitlements",
	".pbxproj", ".xcconfig",
}


def _excluded_dir(name: str) -> bool:
	return (
		name in EXCLUDED_DIR_NAMES
		or name.endswith("Tests")
		or name.endswith(".docc")
	)


def _iso_time(ns: int) -> str:
	seconds = ns / 1_000_000_000
	return datetime.fromtimestamp(seconds, tz=timezone.utc).strftime(
		"%Y-%m-%dT%H:%M:%S.%fZ")


def _relevant_source(path: Path, framework_root: Path) -> bool:
	if path.name == ".DS_Store":
		return False
	try:
		relative = path.relative_to(framework_root)
	except ValueError:
		return False
	if "Resources" in relative.parts:
		return True
	return path.suffix in RELATED_SUFFIXES


def framework_sources(framework_root: Path) -> list[tuple[int, Path]]:
	"""Return (mtime_ns, path) for relevant build inputs under framework_root."""
	entries: list[tuple[int, Path]] = []
	if not framework_root.is_dir():
		return entries
	for directory, dirnames, filenames in os.walk(framework_root):
		dirnames[:] = sorted(
			name for name in dirnames if not _excluded_dir(name))
		for filename in sorted(filenames):
			path = Path(directory) / filename
			if not _relevant_source(path, framework_root):
				continue
			try:
				stat = path.stat()
			except OSError:
				continue
			if not path.is_file():
				continue
			entries.append((stat.st_mtime_ns, path))
	return entries


def product_binary(products: Path, name: str) -> tuple[Path | None, list[Path]]:
	framework = products / f"{name}.framework"
	candidates = [
		framework / "Versions" / "Current" / name,
		framework / name,
	]
	versions = framework / "Versions"
	if versions.is_dir():
		try:
			for child in sorted(versions.iterdir(), key=lambda item: item.name):
				if child.name == "Current":
					continue
				candidates.append(child / name)
		except OSError:
			pass
	for candidate in candidates:
		try:
			if candidate.is_file():
				return candidate, candidates
		except OSError:
			continue
	return None, candidates


def check_freshness(repo: Path, products: Path, frameworks: list[str]) -> list[str]:
	errors: list[str] = []
	for name in frameworks:
		framework_root = repo / name
		if not framework_root.is_dir():
			errors.append(
				f"framework source directory missing: {name}: {framework_root}")
			continue
		binary, candidates = product_binary(products, name)
		if binary is None:
			looked = ", ".join(str(candidate) for candidate in candidates[:2])
			errors.append(
				f"framework product binary missing: {name}: looked for {looked}. "
				"Run ./Mac/build.sh without --no-frameworks first.")
			continue
		try:
			product_ns = binary.stat().st_mtime_ns
		except OSError as error:
			errors.append(
				f"framework product binary unreadable: {name}: {binary}: {error}")
			continue
		sources = framework_sources(framework_root)
		if not sources:
			errors.append(
				f"framework source files missing: {name}: no relevant source/header/"
				f"resource/project files under {framework_root}")
			continue
		newest_ns, newest_path = max(sources, key=lambda item: (item[0], str(item[1])))
		if product_ns < newest_ns:
			newer_count = sum(1 for mtime_ns, _path in sources if mtime_ns > product_ns)
			errors.append(
				f"framework product is stale: {name}: product {binary} "
				f"(mtime {_iso_time(product_ns)}) is older than newest source "
				f"{newest_path} (mtime {_iso_time(newest_ns)}); "
				f"{newer_count} source file(s) are newer than the product")
	return errors


def main(argv: list[str] | None = None) -> int:
	parser = argparse.ArgumentParser(
		description="Verify MAD framework products are not older than their sources")
	parser.add_argument(
		"--repo", default=str(Path(__file__).resolve().parents[2]),
		help="repository root (default: two levels above this script)")
	parser.add_argument(
		"--products", required=True,
		help="Xcode BUILT_PRODUCTS_DIR containing <Name>.framework products")
	parser.add_argument(
		"--framework", action="append", default=None,
		help="framework name(s) to check (default: all 12 MAD frameworks)")
	args = parser.parse_args(argv)
	repo = Path(args.repo).resolve()
	products = Path(args.products).resolve()
	frameworks = args.framework if args.framework else list(FRAMEWORKS)
	errors = check_freshness(repo, products, frameworks)
	if errors:
		for error in errors:
			print(f"ERROR: {error}", file=sys.stderr)
		print(
			f"Framework freshness check failed with {len(errors)} error(s). "
			"Re-run ./Mac/build.sh without --no-frameworks, or resolve the "
			"newer source changes before packaging.",
			file=sys.stderr)
		return 1
	print(
		f"Framework products are fresh ({len(frameworks)}/{len(frameworks)} "
		"product binary mtimes are not older than their newest relevant source).")
	return 0


if __name__ == "__main__":
	raise SystemExit(main(sys.argv[1:]))
