#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Enforce MAD's centralized filesystem path policy.

MADFoundation/Source/MADURLFactory.{h,m} is the single authoritative location
and naming policy; MADFoundation/Source/MADFileSystemPath.{h,m} is the single
Windows long-path conversion and Foundation boundary.  This checker fails when
first-party shipping code outside those modules:

  * selects a storage root directly (NSTemporaryDirectory, Known Folder APIs,
    NSSearchPathForDirectoriesInDomains, root environment variables, .NET
    Temp/AppData APIs), instead of asking MADURLFactory;
  * constructs or matches a MAD-owned filename, suffix or sibling staging name
    as a string literal, instead of calling the policy method; or
  * performs another UTF-8 -> wide path conversion for filesystem use instead
    of MADFileSystemPath's conversion.

It is deliberately lexical.  It reads source files, never writes, and never
invokes a build.  Detection limits are documented in
.claude/skills/mad-filesystem/SKILL.md; in particular, indirect naming through
variables, dynamic assembly, and user-supplied filenames are outside lexical
detection, and passing a user-selected URL to a file API is legitimate.

Run with:
	python3 -I scripts/dev/check_filesystem_policy.py
	python3 -I scripts/dev/check_filesystem_policy.py --root /path/to/repo

Exit status: 0 when clean, 1 when a violation is found, 2 on a usage or I/O
error.
"""

import argparse
import json
import re
import sys
from pathlib import Path

# ---------------------------------------------------------------------------
# Scope
# ---------------------------------------------------------------------------

# First-party shipping source trees.  Tests, tools, vendor and build trees are
# classified separately and are not scanned: test fixtures legitimately create
# temporary files and names with the raw APIs they exercise.
OBJC_TREES = (
	"MADFoundation/Source",
	"MAD/Source",
	"MADAPI/Source",
	"MADSqlite3/Source",
	"MADFileManager/Source",
	"MADMySQL/Source",
	"MADPostgres/Source",
	"MADTds/MADTds",
	"MADTdsClient/Source",
	"MADBarcodes/MADBarcodes",
	"MADCocoaExtensions/Source",
	"MADDataStructures/Source",
	"MADExplorer/MADExplorer",
	"MADDesigner/Source",
	"Mac/Source",
	"CLI/Source",
)
CSHARP_TREES = (
	"Windows/App/Mad.Designer.Windows",
)
OBJC_SUFFIXES = {".m", ".mm", ".c", ".h", ".cpp", ".hpp"}
CSHARP_SUFFIXES = {".cs"}
# First-party monitored trees must all exist: a renamed or absent directory would
# otherwise silently shrink the checked surface.  Known code-language suffixes
# that are not scanned are rejected explicitly so a new implementation language
# cannot be added unnoticed.
REQUIRED_TREES = OBJC_TREES + CSHARP_TREES
UNMONITORED_CODE_SUFFIXES = {
	".swift", ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".py", ".rb", ".go",
	".rs", ".java", ".kt", ".kts", ".scala", ".csx", ".fs",
}
EXCLUDED_PATH_PARTS = {"Tests", "MADTests", "MADBarcodesTests", "MADExplorerTests"}

# The authoritative policy modules.  Root selection, MAD-owned naming and wide
# path conversion belong here and nowhere else.
POLICY_FILES = {
	"MADFoundation/Source/MADURLFactory.h",
	"MADFoundation/Source/MADURLFactory.m",
	"MADFoundation/Source/MADFileSystemPath.h",
	"MADFoundation/Source/MADFileSystemPath.m",
}
# MADWindowsSecurity.m owns the Windows identity/DACL helpers and the Known
# Folder lookup used by MADURLFactory's root policy; it does not choose a
# storage location.  The WPF app's adjacent C# class keeps the app's own
# user-interface artifacts (preferences, WebView data, preview/export temp).
POLICY_ADJACENT_FILES = {
	"MADFoundation/Source/MADWindowsSecurity.h",
	"MADFoundation/Source/MADWindowsSecurity.m",
	"Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs",
}
# Narrow, rule-specific exemptions.  MADWindowsSecurity owns the Known Folder
# lookup mechanics used by the Windows root policy but may not construct
# MAD-owned names.  MadStoragePaths is the WPF app's designated naming/root
# policy module (the desktop app cannot call Objective-C); generic app code is
# scanned.  Every other adjacent file is checked for both rules.
ROOT_POLICY_EXEMPT = POLICY_FILES | POLICY_ADJACENT_FILES
NAMING_POLICY_EXEMPT = POLICY_FILES | {
	"Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs",
}

# ---------------------------------------------------------------------------
# Rules
# ---------------------------------------------------------------------------

ROOT_PATTERNS = [
	("temporary root", re.compile(r"\bNSTemporaryDirectory\s*\(")),
	("temporary root", re.compile(r"\bGetTempPath[2W]*\s*\(")),
	("temporary root", re.compile(r"\bGetTempFileName")),
	("known folder", re.compile(r"\bSHGetKnownFolderPath\b|\bGetKnownFolderPath\b|\bFOLDERID_")),
	("Apple cache/support directory", re.compile(
		r"\b(NSCachesDirectory|NSApplicationSupportDirectory|NSDownloadsDirectory|NSDocumentDirectory)\b")),
	("platform search path", re.compile(
		r"\bNSSearchPathForDirectoriesInDomains\b|\bURLsForDirectory:|\bURLForDirectory:")),
	("home directory", re.compile(r"\bNSHomeDirectory\s*\(")),
	("app-group container", re.compile(r"\bcontainerURLForSecurityApplicationGroupIdentifier\b")),
	(".NET temporary/app-data root", re.compile(
		r"\bPath\.GetTempPath\s*\(|\bGetFolderPath\s*\(|\bSpecialFolder\.")),
]

ROOT_ENV_NAMES = (
	"TMPDIR", "TEMP", "TMP", "LOCALAPPDATA", "APPDATA", "USERPROFILE",
	"XDG_CACHE_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME", "HOME",
	"MAD_TEST_TEMP_ROOT", "MAD_TEST_CACHE_ROOT", "MAD_RECOVERY_DIR",
	"MAD_CONFIG_HOME",
)
ROOT_ENV_RE = re.compile(
	r"(?:getenv\s*\(\s*|_dupenv_s\s*\([^,]*,\s*[^,]*,\s*|"
	r"environment\s*\[\s*)@?\"(" + "|".join(ROOT_ENV_NAMES) + r")\""
)

NAMING_PATTERNS = [
	("dot-prefixed MAD staging/name", re.compile(r"^\.(mad|mex|madb|mads|mbk)-")),
	("mad-prefixed MAD name", re.compile(r"^mad-[A-Za-z0-9]")),
	("publication filename", re.compile(
		r"^(generation\.json|publication-format\.json|"
		r"\.publication[-.])")),
	("result/layout cache suffix", re.compile(
		r"\.(maddb|mdcache|madac|telemetry\.json)(-|$)")),
	("credential filename", re.compile(r"^(credentials-v2|index\.json)$")),
	("recovery filename", re.compile(
		r"^(session\.json|owner\.json|\.owner\.lock|\.discard|"
		r"checkpoint-.*\.(mad|revision))$")),
	("application preference filename", re.compile(r"^(preferences\.json|recent\.json)$")),
	("application preview filename", re.compile(r"^(preview-temp\.html|preview-[^/\\]*\.html)$")),
	("document/working-copy format name", re.compile(
		r"^(StoreContent|analyitics|AdditionalContent|WorkingCopy|Document\.mada|"
		r"store\.sqlite|meta\.plist|requirements\.plist|rows\.sqlite3|preview\.pdf|"
		r"ca\.pem|mac-designer)$")),
]

# Non-filename protocol tokens that share a mad- spelling: JSON marker format
# values, receipt format identifiers, capability names and a thread name.  They
# are not paths; each is explicitly listed rather than pattern-exempted.
PROTOCOL_LITERALS = {
	"mad-pin": "publication pin marker JSON format value",
	"mad-stage": "publication stage lease JSON format value",
	"mad-generation": "publication-format marker JSON format value",
	"mad-sqlite-result": "receipt row-storage format identifier",
	"mad-publication-map-marker-v1": "retained map marker schema name",
	"mad-secret-deadline": "GLib thread name for the Secret Service watchdog",
	"credentials-v2": "engine-info capability name (not a filename)",
}

# Format contracts declared as exported constants (legacy Core Data member
# names).  The policy returns the same values through its semantic methods.
FILE_LITERAL_ALLOW = {
	("MAD/Source/rptq/store/MADLegacyStoreConversion.m", "StoreContent"):
		"exported legacy archive member-name contract; policy storeContentDirectoryName matches",
	("MAD/Source/rptq/store/MADLegacyStoreConversion.m", "analyitics"):
		"exported legacy Core Data store-name contract; policy cliLegacyStoreFileName matches",
}

CONVERSION_RE = re.compile(r"\bMultiByteToWideChar\s*\(")
CONVERSION_ALLOWED = {
	"MADFoundation/Source/MADFileSystemPath.m":
		"the single UTF-8 to wide long-path conversion policy",
	"CLI/Source/Output/MADCLIRowOutput.m":
		"encoding of the CLI-injected native spool path in the Foundation-only output layer; no location policy",
	"MADFoundation/Source/MADWindowsCredentialProvider.m":
		"Credential Manager target-name encoding; not a filesystem path",
}

STRING_RE = re.compile(r'@?"((?:[^"\\\n]|\\.)*)"')


def strip_comments(text, csharp=False):
	"""Blank comments while preserving line numbers and string literals."""
	out = []
	i = 0
	n = len(text)
	in_line = False
	in_block = False
	in_string = False
	while i < n:
		c = text[i]
		if in_line:
			if c == "\n":
				in_line = False
				out.append(c)
			else:
				out.append(" ")
			i += 1
			continue
		if in_block:
			if c == "*" and i + 1 < n and text[i + 1] == "/":
				out.append("  ")
				i += 2
				in_block = False
			elif c == "\n":
				out.append(c)
				i += 1
			else:
				out.append(" ")
				i += 1
			continue
		if in_string:
			out.append(c)
			if c == "\\" and i + 1 < n:
				out.append(text[i + 1])
				i += 2
				continue
			if c == '"':
				in_string = False
			i += 1
			continue
		if c == '"':
			in_string = True
			out.append(c)
			i += 1
			continue
		if c == "/" and i + 1 < n and text[i + 1] == "/":
			out.append("  ")
			in_line = True
			i += 2
			continue
		if c == "/" and i + 1 < n and text[i + 1] == "*":
			out.append("  ")
			in_block = True
			i += 2
			continue
		out.append(c)
		i += 1
	return "".join(out)


def iter_literals(line):
	for match in STRING_RE.finditer(line):
		raw = match.group(1)
		# Decode short simple escapes for comparison.
		value = raw.replace("\\\"", '"').replace("\\\\", "\\")
		yield match.start(), value


def scan_file(relpath, text, csharp=False):
	violations = []
	stripped_lines = strip_comments(text, csharp=csharp).splitlines()
	raw_lines = text.splitlines()
	for index, line in enumerate(stripped_lines, 1):
		if relpath not in ROOT_POLICY_EXEMPT:
			for label, pattern in ROOT_PATTERNS:
				if pattern.search(line):
					violations.append({
						"file": relpath, "line": index, "rule": "root-selection",
						"detail": label,
						"source": raw_lines[index - 1].strip()[:160],
					})
					break
			env_match = ROOT_ENV_RE.search(line)
			if env_match:
				violations.append({
					"file": relpath, "line": index, "rule": "root-selection",
					"detail": "root environment variable " + env_match.group(1),
					"source": raw_lines[index - 1].strip()[:160],
				})
		if CONVERSION_RE.search(line) and relpath not in CONVERSION_ALLOWED:
			violations.append({
				"file": relpath, "line": index, "rule": "duplicate-path-conversion",
				"detail": "MultiByteToWideChar outside MADFileSystemPath",
				"source": raw_lines[index - 1].strip()[:160],
			})
		if relpath in NAMING_POLICY_EXEMPT:
			continue
		matches = list(STRING_RE.finditer(line))
		values = [match.group(1).replace('\\"', '"').replace("\\\\", "\\")
				  for match in matches]
		candidates = list(values)
		# Catch a simple split construction such as @"preferences." @"json"
		# or "preview-" + "temp.html" on one line: only literals joined by an
		# empty gap (Objective-C adjacency) or '+' are combined, never separate
		# literals in a literal array or call argument list.
		match_index = 0
		while match_index < len(matches):
			combined = values[match_index]
			cursor = match_index
			while cursor + 1 < len(matches):
				gap = line[matches[cursor].end():matches[cursor + 1].start()].strip()
				if gap not in ("", "+"):
					break
				cursor += 1
				combined += values[cursor]
			if cursor > match_index and len(combined) <= 100 and combined not in candidates:
				candidates.append(combined)
			match_index = cursor + 1
		for literal in candidates:
			if len(literal) > 100:
				continue
			if literal in PROTOCOL_LITERALS:
				continue
			if (relpath, literal) in FILE_LITERAL_ALLOW:
				continue
			for label, pattern in NAMING_PATTERNS:
				if pattern.search(literal):
					violations.append({
						"file": relpath, "line": index, "rule": "owned-naming",
						"detail": f"{label}: {literal!r}",
						"source": raw_lines[index - 1].strip()[:160],
					})
					break
	return violations


def collect_files(root):
	root = Path(root)
	files = []
	missing = [tree for tree in REQUIRED_TREES if not (root / tree).is_dir()]
	if missing:
		raise RuntimeError("missing monitored source tree(s): %s" % ", ".join(missing))
	for tree in OBJC_TREES:
		base = root / tree
		for path in sorted(base.rglob("*")):
			if not path.is_file():
				continue
			parts = path.relative_to(root).parts
			if any(part in EXCLUDED_PATH_PARTS for part in parts):
				continue
			rel = path.relative_to(root).as_posix()
			if path.suffix.lower() in UNMONITORED_CODE_SUFFIXES:
				raise RuntimeError("unmonitored source language %s in %s; add a policy rule and tests before shipping it" % (path.suffix, rel))
			if path.suffix not in OBJC_SUFFIXES:
				continue
			files.append((rel, path, False))
	for tree in CSHARP_TREES:
		base = root / tree
		for path in sorted(base.rglob("*")):
			if not path.is_file():
				continue
			parts = path.relative_to(root).parts
			if any(part in EXCLUDED_PATH_PARTS for part in parts):
				continue
			rel = path.relative_to(root).as_posix()
			if path.suffix.lower() in UNMONITORED_CODE_SUFFIXES:
				raise RuntimeError("unmonitored source language %s in %s; add a policy rule and tests before shipping it" % (path.suffix, rel))
			if path.suffix not in CSHARP_SUFFIXES:
				continue
			files.append((rel, path, True))
	return files


def scan(root):
	violations = []
	for rel, path, csharp in collect_files(root):
		try:
			text = path.read_text(encoding="utf-8")
		except OSError as exc:
			raise RuntimeError(f"cannot read {rel}: {exc}") from exc
		violations.extend(scan_file(rel, text, csharp=csharp))
	return violations


def describe(violations):
	lines = []
	for violation in violations:
		lines.append("%s:%s: [%s] %s — %s" % (
			violation["file"], violation["line"], violation["rule"],
			violation["detail"], violation["source"]))
	return lines


def main(argv=None):
	parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
	parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]),
						help="repository root (default: this checkout)")
	parser.add_argument("--json", action="store_true", help="print JSON")
	args = parser.parse_args(argv)
	root = Path(args.root).resolve()
	if not (root / "MADFoundation" / "Source" / "MADURLFactory.m").is_file():
		print("not a MAD repository root: %s" % root, file=sys.stderr)
		return 2
	try:
		violations = scan(root)
	except (OSError, RuntimeError) as exc:
		print("check_filesystem_policy: %s" % exc, file=sys.stderr)
		return 2
	if args.json:
		print(json.dumps({"violations": violations}, indent=1))
	else:
		for line in describe(violations):
			print(line)
	if violations:
		print("%d filesystem-policy violation(s). Move root selection, MAD-owned naming "
			 "and path conversion to MADURLFactory / MADFileSystemPath." % len(violations),
			  file=sys.stderr)
		return 1
	print("Filesystem policy clean: no unauthorized root selection, MAD-owned naming or "
		  "duplicate wide-path conversion outside the policy modules.")
	return 0


if __name__ == "__main__":
	sys.exit(main())
