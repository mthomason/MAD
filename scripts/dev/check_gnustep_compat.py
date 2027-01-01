#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Check the shared GNUstepCompat tree and its single source inventory.

The headless Linux and Windows builds compile GNUstep compatibility shims from
the repo-level GNUstepCompat/ tree: Common/ (both platforms), Linux/ and
Windows/ overlays.  Both builds read the one inventory GNUstepCompat/sources.txt.

This script checks, without building or writing anything:
  * every implementation file under Common/, Linux/ and Windows/ is listed in
    the manifest exactly once, in the section matching its directory;
  * every manifest entry exists and no path escapes its section directory;
  * no manifest entries are duplicated and no unknown sections are present;
  * Common/.m category implementations and their categories are registered
    once (no duplicate selector/category registrations across the manifest);
  * every quoted local header imported by a compat source resolves for the
    platforms that compile it (Common resolves in Common; a platform overlay
    resolves in Common plus that overlay);
  * each platform prelude (Linux/MADCompat.h, Windows/MADCompat.h) includes the
    shared MADCompatCommon.h, and every common category header imported by it
    exists; the retired NSCoder+TopLevel and MADCompatFileCopy surfaces are gone;
  * the legacy in-build directories Linux/Compat and Windows/Engine/Compat are
    gone and the Apple build inputs (Xcode projects and workspaces) never name
    GNUstepCompat.

Run with:
	python3 -I scripts/dev/check_gnustep_compat.py
	python3 -I scripts/dev/check_gnustep_compat.py --root /path/to/repo

Exit status: 0 when the tree is coherent, 1 when problems are found, 2 on a
usage or I/O error.
"""

import argparse
import re
import sys
from pathlib import Path

SECTIONS = [
	("common", "Common"),
	("linux", "Linux"),
	("windows", "Windows"),
]
SECTION_NAMES = {name for name, _ in SECTIONS}
DIR_FOR_SECTION = dict(SECTIONS)
SECTION_FOR_DIR = {directory: name for name, directory in SECTIONS}

IMPORT_RE = re.compile(r'^\s*#\s*(?:import|include)\s+"([^"]+)"', re.M)
IMPLEMENTATION_RE = re.compile(r"@implementation\s+(\w+)\s*\(\s*(\w+)\s*\)")
METHOD_RE = re.compile(r"^\s*([-+])\s*\([^)]*\)\s*([A-Za-z_]\w*(?::[A-Za-z_]\w*)*)", re.M)
PRELUDE_IMPORT_RE = re.compile(r'^\s*#\s*(?:import|include)\s+"([^"]+)"', re.M)


def parse_manifest(path):
	"""Return (entries_by_section, problems).

	entries_by_section maps section name to a list of relative paths in
	manifest order.  problems is a list of human-readable strings.
	"""
	problems = []
	entries = {name: [] for name in SECTION_NAMES}
	current = None
	try:
		lines = Path(path).read_text(encoding="utf-8").splitlines()
	except (OSError, UnicodeDecodeError) as error:
		raise OSError("cannot read %s: %s" % (path, error))
	for number, raw in enumerate(lines, 1):
		line = raw.split("#", 1)[0].strip()
		if not line:
			continue
		if line.startswith("[") and line.endswith("]"):
			name = line[1:-1].strip().lower()
			if name not in SECTION_NAMES:
				problems.append("sources.txt:%d: unknown section %s" % (number, line))
				current = None
			else:
				current = name
			continue
		if current is None:
			problems.append("sources.txt:%d: entry outside a section: %s" % (number, line))
			continue
		if not line.endswith(".m"):
			problems.append("sources.txt:%d: expected a .m implementation file: %s"
				% (number, line))
			continue
		entries[current].append(line)
	return entries, problems


def check_tree(root):
	"""Return a list of problem strings for the repository at root."""
	problems = []
	compat = root / "GNUstepCompat"
	if not compat.is_dir():
		return ["GNUstepCompat/ is missing"]

	manifest = compat / "sources.txt"
	if not manifest.is_file():
		return ["GNUstepCompat/sources.txt is missing"]
	try:
		entries, manifest_problems = parse_manifest(manifest)
	except OSError as error:
		return [str(error)]
	problems.extend(manifest_problems)

	seen = {}
	for section, directory in SECTIONS:
		for relative in entries[section]:
			if relative in seen:
				problems.append("sources.txt: %s is listed in [%s] and [%s]"
					% (relative, seen[relative], section))
			else:
				seen[relative] = section
			normalized = relative.replace("\\", "/")
			parts = normalized.split("/")
			if ".." in parts or normalized.startswith("/"):
				problems.append("sources.txt: path escapes GNUstepCompat/: %s" % relative)
			elif parts[0] != directory:
				problems.append("sources.txt: [%s] entry must live under %s/: %s"
					% (section, directory, relative))
			target = compat / normalized
			if not target.is_file():
				problems.append("sources.txt names a missing file: %s" % relative)

	# Every implementation file on disk must be registered once.
	actual = {}
	for section, directory in SECTIONS:
		folder = compat / directory
		if not folder.is_dir():
			problems.append("GNUstepCompat/%s/ is missing" % directory)
			continue
		for path in sorted(folder.rglob("*.m")):
			relative = path.relative_to(compat).as_posix()
			actual[relative] = section
			if relative not in seen:
				problems.append("unregistered implementation file: %s (add it to sources.txt [%s])"
					% (relative, section))
	for relative in sorted(seen):
		if relative not in actual:
			# Missing files are already reported; avoid a second message.
			continue
		if actual[relative] != seen[relative]:
			problems.append("%s is listed in [%s] but lives under %s/"
				% (relative, seen[relative], DIR_FOR_SECTION[actual[relative]]))

	# Category registration uniqueness across every compiled shim.
	registrations = {}
	for section, directory in SECTIONS:
		for relative in entries[section]:
			target = compat / relative.replace("\\", "/")
			if not target.is_file():
				continue
			try:
				text = target.read_text(encoding="utf-8")
			except (OSError, UnicodeDecodeError) as error:
				problems.append("cannot read %s: %s" % (relative, error))
				continue
			for match in IMPLEMENTATION_RE.finditer(text):
				class_name, category_name = match.group(1), match.group(2)
				key = (class_name, category_name)
				if key in registrations:
					problems.append("duplicate category registration %s(%s) in %s and %s"
						% (class_name, category_name, registrations[key], relative))
				else:
					registrations[key] = relative
				# Method selectors within one implementation.
				body = text[match.end():]
				next_impl = body.find("@end")
				if next_impl >= 0:
					body = body[:next_impl]
				selectors = {}
				for method in METHOD_RE.finditer(body):
					selector = method.group(2)
					marker = method.group(1)
					count = selector.count(":")
					if count:
						selector = ":".join(selector.split(":")[:count]) + ":"
					method_key = (class_name, category_name, marker, selector)
					if method_key in selectors:
						problems.append("method %s%s is implemented twice in %s"
							% (marker, selector, relative))
					selectors[method_key] = relative

	# Quoted local header imports must resolve for the platforms compiling them.
	def available_for(section):
		names = set()
		for directory in ["Common", DIR_FOR_SECTION[section]]:
			folder = compat / directory
			if folder.is_dir():
				for header in folder.rglob("*.h"):
					names.add(header.relative_to(folder).as_posix())
		return names

	for section, directory in SECTIONS:
		headers = available_for(section)
		for relative in entries[section]:
			target = compat / relative.replace("\\", "/")
			if not target.is_file():
				continue
			text = target.read_text(encoding="utf-8", errors="replace")
			for imported in IMPORT_RE.findall(text):
				if "/" in imported and imported.startswith(("Foundation/", "UIKit/", "AppKit/")):
					continue
				if imported.startswith("MAD/"):
					continue
				if imported in headers:
					continue
				# A header from the other platform overlay named inside a
				# platform-conditional block is a drift hazard; report it.
				problems.append("%s imports %s, which is not on the include path for %s"
					% (relative, imported, section))

	# Preludes and shared imports.
	common_dir = compat / "Common"
	for relative in ["Common/MADCompatCommon.h",
			"Linux/MADCompat.h", "Windows/MADCompat.h"]:
		path = compat / relative
		if not path.is_file():
			problems.append("missing prelude/header: GNUstepCompat/%s" % relative)
			continue
		text = path.read_text(encoding="utf-8", errors="replace")
		for imported in PRELUDE_IMPORT_RE.findall(text):
			if imported.startswith(("MAD/")):
				continue
			section = "linux" if relative.startswith("Linux/") else (
				"windows" if relative.startswith("Windows/") else "common")
			if imported not in available_for(section):
				problems.append("GNUstepCompat/%s imports %s, which does not resolve for %s"
					% (relative, imported, section))
	for relative in ["Linux/MADCompat.h", "Windows/MADCompat.h"]:
		path = compat / relative
		if path.is_file() and '"MADCompatCommon.h"' not in path.read_text(encoding="utf-8"):
			problems.append("GNUstepCompat/%s must include MADCompatCommon.h" % relative)

	# Retired surfaces must stay gone.
	common_text = (common_dir / "MADCompatCommon.h").read_text(encoding="utf-8", errors="replace") \
		if (common_dir / "MADCompatCommon.h").is_file() else ""
	for retired_stem in ["NSCoder+TopLevel", "MADCompatFileCopy"]:
		if (retired_stem + ".h") in common_text:
			problems.append("MADCompatCommon.h still imports retired shim %s.h" % retired_stem)
		for section, directory in SECTIONS:
			folder = compat / directory
			if not folder.is_dir():
				continue
			for path in folder.rglob(retired_stem + ".*"):
				problems.append("retired compat file still present: %s"
					% path.relative_to(root).as_posix())

	# Every common category implementation has its header imported by the
	# shared prelude, so both builds register the same categories.
	imported_common = set(PRELUDE_IMPORT_RE.findall(common_text))
	for path in sorted(common_dir.glob("*.m")):
		header = path.with_suffix(".h").name
		if header not in imported_common:
			problems.append("Common/%s header %s is not imported by MADCompatCommon.h"
				% (path.name, header))

	# Legacy locations and Apple isolation.
	for legacy in ["Linux/Compat", "Windows/Engine/Compat"]:
		if (root / legacy).exists():
			problems.append("legacy compat directory still exists: %s" % legacy)
	for project in sorted(root.rglob("*.pbxproj")) + sorted(root.rglob("*.xcworkspace")) \
			+ sorted(root.rglob("*.xcconfig")):
		try:
			text = project.read_text(encoding="utf-8", errors="replace")
		except OSError:
			continue
		if "GNUstepCompat" in text:
			problems.append("Apple build input references GNUstepCompat: %s"
				% project.relative_to(root).as_posix())

	# Both builds must consume the same manifest.
	for build_file, label in [("Linux/CMakeLists.txt", "Linux build"),
			("Windows/Engine/build.ps1", "Windows build")]:
		path = root / build_file
		if not path.is_file() or "sources.txt" not in path.read_text(encoding="utf-8", errors="replace"):
			problems.append("%s does not read GNUstepCompat/sources.txt" % label)

	return problems


def main(argv=None):
	parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
	parser.add_argument("--root", default=None,
		help="repository root (default: the parent of scripts/)")
	args = parser.parse_args(argv)

	root = Path(args.root).resolve() if args.root else Path(__file__).resolve().parents[2]
	try:
		if not root.is_dir():
			raise FileNotFoundError(str(root))
		problems = check_tree(root)
	except (OSError, UnicodeDecodeError) as error:
		print("error: %s" % error, file=sys.stderr)
		return 2

	if problems:
		print("GNUstepCompat problems (%d):" % len(problems))
		for problem in problems:
			print("  " + problem)
		return 1
	manifest = root / "GNUstepCompat" / "sources.txt"
	entries, _ = parse_manifest(manifest)
	total = sum(len(entries[name]) for name in SECTION_NAMES)
	print("GNUstepCompat OK: %d sources in %d sections, one shared inventory."
		% (total, len(SECTIONS)))
	return 0


if __name__ == "__main__":
	sys.exit(main())
