#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Local checks for the engineering registers and their policy links.

Run with: python3 -I scripts/docs/check_registers.py [--root PATH]

Standard-library only.  This is a local helper, not a CI gate or enforcement hook.
Structured entries are headings beginning with BUG-NNN, DEBT-NNN or DESIGN-NNN.
Legacy headings without such an ID remain valid legacy text and are not schema
validated.  The checker verifies:
  * structured IDs are unique across the registers and their optional companion
    archives (`TECHNICAL_DEBT_ARCHIVE.md`, `DESIGN_ISSUES_ARCHIVE.md`) and match the
    register prefix;
  * required fields, allowed statuses and fixed/closed evidence are present;
  * structured ID cross-references resolve across active registers and archives;
  * relative Markdown links and heading anchors in the tracked record/policy files
    resolve (the existing repository link checker does not inspect anchors).
"""
import argparse
import os
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

REQUIRED_REGISTER_FILES = (
	"docs/project/registers/BUGS.md",
	"docs/project/registers/BUGS_FIXED.md",
	"docs/project/registers/TECHNICAL_DEBT.md",
	"docs/project/registers/DESIGN_ISSUES.md",
)
OPTIONAL_REGISTER_FILES = (
	"docs/project/registers/TECHNICAL_DEBT_ARCHIVE.md",
	"docs/project/registers/DESIGN_ISSUES_ARCHIVE.md",
)
REGISTER_FILES = REQUIRED_REGISTER_FILES + OPTIONAL_REGISTER_FILES

LINK_FILES = REGISTER_FILES + (
	"docs/project/README.md",
	"AGENTS.md",
	".claude/skills/mad-docs/SKILL.md",
	".claude/skills/mad-engineering-review/SKILL.md",
	".claude/skills/mad-pr-workflow/SKILL.md",
)

KINDS = {
	"docs/project/registers/BUGS.md": ("BUG", "bugs_open"),
	"docs/project/registers/BUGS_FIXED.md": ("BUG", "bugs_fixed"),
	"docs/project/registers/TECHNICAL_DEBT.md": ("DEBT", "debt"),
	"docs/project/registers/DESIGN_ISSUES.md": ("DESIGN", "design"),
	"docs/project/registers/TECHNICAL_DEBT_ARCHIVE.md": ("DEBT", "debt_archive"),
	"docs/project/registers/DESIGN_ISSUES_ARCHIVE.md": ("DESIGN", "design_archive"),
}

ALLOWED_STATUSES = {
	"bugs_open": ("Confirmed", "Investigate", "Quirk", "Intentional"),
	"bugs_fixed": ("Fixed",),
	"debt": ("Open", "Deferred", "Resolved", "Closed"),
	"debt_archive": ("Resolved", "Closed"),
	"design": ("Open", "Pending owner decision", "Resolved", "Closed"),
	"design_archive": ("Resolved", "Closed"),
}
CLOSED_STATUSES = {"Fixed", "Resolved", "Closed"}

ENTRY_HEADING_RE = re.compile(r"^(#{2,4})\s+((BUG|DEBT|DESIGN)-\d{3,})\b(.*)$")
ANY_HEADING_RE = re.compile(r"^(#{1,6})\s+")
FIELD_RE = re.compile(r"^\s*(?:[-*]\s+)?\*\*([^*]+):\*\*\s*(.*)$")
ID_TOKEN_RE = re.compile(r"\b(BUG|DEBT|DESIGN)-\d{3,}\b")
LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)]+)\)")
CODE_SPAN_RE = re.compile(r"`[^`]*`")
HTML_ANCHOR_RE = re.compile(r"<a\s+[^>]*(?:id|name)=[\"']([^\"']+)[\"']", re.I)


def _normalise_key(key):
	return re.sub(r"\s+", " ", key.strip().lower())


def _entry_heading(line):
	match = ENTRY_HEADING_RE.match(line.rstrip("\n"))
	if not match:
		return None
	hashes, identifier, prefix, rest = match.groups()
	if not re.match(r"^\s*(?:—|–|-)\s+\S", rest):
		return None
	return identifier, prefix, hashes


def _parse_entries(text, relpath):
	entries = []
	lines = text.splitlines()
	index = 0
	while index < len(lines):
		heading = _entry_heading(lines[index])
		if not heading:
			index += 1
			continue
		identifier, prefix, _hashes = heading
		start_line = index + 1
		body_start = index + 1
		index = body_start
		while index < len(lines) and not ANY_HEADING_RE.match(lines[index]):
			index += 1
		body_lines = lines[body_start:index]
		fields = {}
		current = None
		for offset, line in enumerate(body_lines):
			field = FIELD_RE.match(line)
			if field:
				current = _normalise_key(field.group(1))
				fields.setdefault(current, [])
				fields[current].append(field.group(2).strip())
			elif current is not None and line.strip():
				fields[current].append(line.strip())
		joined = {key: " ".join(value for value in values if value).strip()
				  for key, values in fields.items()}
		entries.append({
			"file": relpath,
			"line": start_line,
			"id": identifier,
			"prefix": prefix,
			"fields": joined,
			"body": "\n".join(body_lines),
		})
	return entries


def _status_token(value, kind):
	value = value.strip()
	for token in sorted(ALLOWED_STATUSES[kind], key=len, reverse=True):
		lower = value.lower()
		token_lower = token.lower()
		if lower == token_lower:
			return token
		if lower.startswith(token_lower):
			rest = value[len(token):]
			if rest and rest[0] in " \t—–-;,(:|\n":
				return token
	return None


def _has_link(text):
	return bool(re.search(r"\[[^\]]+\]\([^)]+\)", text or ""))


def _check_entry(entry, kind, errors):
	identifier, line, relpath = entry["id"], entry["line"], entry["file"]
	fields = entry["fields"]
	def fail(message):
		errors.append(f"{relpath}:{line}: {identifier}: {message}")
	for required in ("component", "status", "where", "impact"):
		if not fields.get(required):
			fail(f"missing required field **{required.title()}:**")
	if not (fields.get("evidence") or fields.get("reproducer")):
		fail("missing required field **Evidence:** or **Reproducer:**")
	next_keys = ("next decision / missing proof", "next decision", "missing proof")
	if not any(fields.get(key) for key in next_keys):
		fail("missing required field **Next decision / missing proof:**")
	status_value = fields.get("status", "")
	if kind == "bugs_open" and re.match(r"(?i)^fixed(?:\b|[^a-z])", status_value):
		fail("Fixed entries belong in BUGS_FIXED.md (open register only keeps open/pending statuses)")
		return
	status = _status_token(status_value, kind) if status_value else None
	if not status:
		fail(f"invalid status {status_value!r} for {kind}")
		return
	if kind == "bugs_fixed" and status != "Fixed":
		fail(f"BUGS_FIXED.md entries must have status Fixed, not {status!r}")
	if status in ("Quirk", "Intentional") and not fields.get("rationale"):
		fail(f"{status} entries require a non-empty **Rationale:**")
	if status in CLOSED_STATUSES:
		if kind in ("bugs_open", "bugs_fixed"):
			if not fields.get("test"):
				fail("fixed/closed claim missing **Test:**")
			if not fields.get("commit"):
				fail("fixed/closed claim missing **Commit:**")
		elif kind in ("debt", "debt_archive"):
			resolution = fields.get("resolution", "")
			if not resolution:
				fail("resolved/closed debt claim missing **Resolution:**")
			elif not _has_link(resolution):
				fail("resolved/closed debt claim requires a Markdown link in **Resolution:**")
		elif kind in ("design", "design_archive"):
			decision = fields.get("decision", "")
			rationale = fields.get("rationale", "")
			design_link = fields.get("design", "")
			approved_by = fields.get("approved by", "")
			if not decision:
				fail("resolved/closed design claim missing **Decision:**")
			if not rationale:
				fail("resolved/closed design claim missing **Rationale:**")
			if not design_link or not _has_link(design_link):
				fail("resolved/closed design claim requires a Markdown link in **Design:**")
			if not approved_by:
				fail("resolved/closed design claim missing **Approved by:**")
			elif any(word in approved_by.lower() for word in ("agent", "claude")):
				fail("an agent cannot record a design decision as approved")


def _headings_and_anchors(path):
	anchors = set()
	seen = {}
	in_fence = False
	for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
		stripped = line.lstrip()
		if stripped.startswith("```") or stripped.startswith("~~~"):
			in_fence = not in_fence
			continue
		if in_fence:
			continue
		for match in HTML_ANCHOR_RE.finditer(line):
			anchors.add(match.group(1))
		heading = re.match(r"^#{1,6}\s+(.*?)\s*#*\s*$", line)
		if not heading:
			continue
		text = heading.group(1).strip()
		text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
		text = text.replace("`", "").lower()
		slug = "".join(ch for ch in text if ch.isalnum() or ch in " -_")
		slug = slug.replace(" ", "-")
		if not slug:
			continue
		count = seen.get(slug, 0)
		seen[slug] = count + 1
		anchors.add(slug if count == 0 else f"{slug}-{count}")
	return anchors


def _target_path(raw):
	target = raw.strip()
	if target.startswith("<") and target.endswith(">"):
		target = target[1:-1].strip()
	if " " in target:
		target = target.split(" ", 1)[0]
	return target


def _should_check(target):
	if not target:
		return False
	if "{{" in target or "{%" in target:
		return False
	if target.startswith(("#", "http://", "https://", "mailto:", "data:", "//")):
		return target.startswith("#")
	return True


def _check_links(root, errors):
	anchor_cache = {}
	for relpath in LINK_FILES:
		path = root / relpath
		if not path.is_file():
			continue
		lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
		in_fence = False
		for lineno, line in enumerate(lines, 1):
			stripped = line.lstrip()
			if stripped.startswith("```") or stripped.startswith("~~~"):
				in_fence = not in_fence
				continue
			if in_fence:
				continue
			clean = CODE_SPAN_RE.sub("", line)
			for match in LINK_RE.finditer(clean):
				target = _target_path(match.group(1))
				if not _should_check(target):
					continue
				parsed = urlparse(target)
				fragment = unquote(parsed.fragment)
				if parsed.path:
					raw_path = unquote(parsed.path)
					if raw_path.startswith("/"):
						resolved = root / raw_path.lstrip("/")
					else:
						resolved = (path.parent / raw_path).resolve()
					if not resolved.exists():
						if resolved.suffix == ".html" and resolved.with_suffix(".md").exists():
							resolved = resolved.with_suffix(".md")
						else:
							errors.append(f"{relpath}:{lineno}: broken Markdown link {target!r}")
							continue
				else:
					resolved = path
				if fragment:
					if resolved.suffix != ".md":
						continue
					resolved = resolved.resolve()
					if resolved not in anchor_cache:
						anchor_cache[resolved] = _headings_and_anchors(resolved)
					if fragment not in anchor_cache[resolved]:
						errors.append(f"{relpath}:{lineno}: missing Markdown anchor #{fragment} in {target!r}")


def check_registers(root="."):
	root = Path(root).resolve()
	errors = []
	defined = {}
	entries = []
	for relpath in REGISTER_FILES:
		path = root / relpath
		if not path.is_file():
			if relpath in REQUIRED_REGISTER_FILES:
				errors.append(f"{relpath}: missing register file")
			continue
		prefix, kind = KINDS[relpath]
		for entry in _parse_entries(path.read_text(encoding="utf-8", errors="replace"), relpath):
			if entry["prefix"] != prefix:
				errors.append(f"{relpath}:{entry['line']}: {entry['id']}: prefix does not match this register ({prefix}- expected)")
			if entry["id"] in defined:
				prior = defined[entry["id"]]
				errors.append(f"{relpath}:{entry['line']}: duplicate ID {entry['id']} (first defined at {prior})")
			else:
				defined[entry["id"]] = f"{relpath}:{entry['line']}"
			entries.append((entry, kind))
	all_ids = set(defined)
	for entry, kind in entries:
		_check_entry(entry, kind, errors)
		for match in ID_TOKEN_RE.finditer(entry["body"]):
			ref = match.group(0)
			if ref == entry["id"]:
				continue
			if ref not in all_ids:
				errors.append(f"{entry['file']}:{entry['line']}: {entry['id']}: dangling cross-reference {ref}")
	_check_links(root, errors)
	return errors


def main(argv=None):
	parser = argparse.ArgumentParser(description=__doc__)
	parser.add_argument("--root", default=".", help="repository root (default: .)")
	args = parser.parse_args(argv)
	errors = check_registers(args.root)
	if errors:
		for error in errors:
			print(error)
		print(f"register check failed: {len(errors)} error(s)")
		return 1
	print("register check passed")
	return 0


if __name__ == "__main__":
	sys.exit(main())
