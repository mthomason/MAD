#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Tests for the local engineering-register checker.

Run with: python3 -I scripts/docs/check_registers_test.py
"""
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import check_registers

VALID_FIELDS = """- **Component:** MAD example
- **Status:** {status}
- **Where:** `MAD/Source/Example.m -example`
- **Evidence:** a reproducible test or source walk
- **Impact:** concrete consequence
- **Next decision / missing proof:** missing proof or owner decision
"""


class CheckRegistersTest(unittest.TestCase):
	def setUp(self):
		self._tmp = tempfile.TemporaryDirectory()
		self.root = Path(self._tmp.name)
		self.write("docs/project/registers/BUGS.md", "# BUGS.md\n\nStatus key:\n")
		self.write("docs/project/registers/BUGS_FIXED.md", "# BUGS_FIXED.md\n")
		self.write("docs/project/registers/TECHNICAL_DEBT.md", "# TECHNICAL_DEBT.md\n")
		self.write("docs/project/registers/DESIGN_ISSUES.md", "# DESIGN_ISSUES.md\n")

	def tearDown(self):
		self._tmp.cleanup()

	def write(self, relpath, text):
		path = self.root / relpath
		path.parent.mkdir(parents=True, exist_ok=True)
		path.write_text(text, encoding="utf-8")

	def append(self, relpath, text):
		path = self.root / relpath
		path.parent.mkdir(parents=True, exist_ok=True)
		with path.open("a", encoding="utf-8") as handle:
			handle.write(text)

	def errors(self):
		return check_registers.check_registers(str(self.root))

	def structured(self, identifier, title="Example", status="Confirmed", kind="BUG", extra=""):
		return f"\n### {identifier} — {title}\n" + VALID_FIELDS.format(status=status) + extra

	# --- valid text -----------------------------------------------------
	def test_valid_legacy_text_is_untouched(self):
		self.write("docs/project/registers/BUGS.md", """# BUGS.md

Status key:

### Legacy suspicious heading with no ID
- **Status:** Open -- old text with a different shape.
- **Why:** retained verbatim, no structured fields required.

## MADFoundation
### Another legacy entry
- **Status:** Investigate -- legacy wording.
""")
		self.write("docs/project/registers/BUGS_FIXED.md", """# BUGS_FIXED.md

### Legacy fixed entry
- **Status:** Fixed 2026-01-01 (commit `abcdef`).
- **Test:** old test name.
""")
		self.assertEqual(self.errors(), [])

	def test_valid_structured_entries_and_cross_references(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "First", "Confirmed") + "\nSee `BUG-002`.\n")
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-002", "Second", "Investigate"))
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured("DEBT-001", "Debt", "Open", "DEBT"))
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured("DESIGN-001", "Decision", "Pending owner decision", "DESIGN") + "\nPrimary evidence is `BUG-001`.\n")
		self.assertEqual(self.errors(), [])

	def test_valid_fixed_debt_and_design_claims(self):
		self.append("docs/project/registers/BUGS_FIXED.md", self.structured(
			"BUG-001", "Fixed", "Fixed", "BUG",
			"- **Test:** `ExampleTests testFixed`\n- **Commit:** `1234567890abcdef`\n"))
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured(
			"DEBT-001", "Resolved", "Resolved", "DEBT",
			"- **Resolution:** fixed in [design](../design/EXAMPLE.md)\n"))
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured(
			"DESIGN-001", "Decided", "Resolved", "DESIGN",
			"- **Decision:** keep the documented behavior\n"
			"- **Rationale:** owner accepted the trade-off\n"
			"- **Design:** [design note](../design/EXAMPLE.md)\n"
			"- **Approved by:** Owner\n"))
		self.write("docs/project/design/EXAMPLE.md", "# Design\n")
		self.assertEqual(self.errors(), [])

	def test_debt_and_design_archives_accept_resolved_entries_and_cross_references(self):
		self.write("docs/project/design/EXAMPLE.md", "# Design\n")
		self.write("docs/project/registers/TECHNICAL_DEBT_ARCHIVE.md",
			"# TECHNICAL_DEBT_ARCHIVE.md\n" + self.structured(
				"DEBT-001", "Archived debt", "Resolved", "DEBT",
				"- **Resolution:** fixed in [design](../design/EXAMPLE.md)\n"))
		self.write("docs/project/registers/DESIGN_ISSUES_ARCHIVE.md",
			"# DESIGN_ISSUES_ARCHIVE.md\n" + self.structured(
				"DESIGN-001", "Archived decision", "Resolved", "DESIGN",
				"- **Decision:** keep the documented behavior\n"
				"- **Rationale:** owner accepted the trade-off\n"
				"- **Design:** [design note](../design/EXAMPLE.md)\n"
				"- **Approved by:** Owner\n"))
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured(
			"DEBT-002", "Active debt", "Open", "DEBT") + "\nResolved sibling is `DEBT-001`.\n")
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured(
			"DESIGN-002", "Active decision", "Pending owner decision", "DESIGN") + "\nArchived decision is `DESIGN-001`.\n")
		self.assertEqual(self.errors(), [])

	def test_archives_reject_unfinished_or_unproved_claims(self):
		self.write("docs/project/registers/TECHNICAL_DEBT_ARCHIVE.md",
			"# TECHNICAL_DEBT_ARCHIVE.md\n" + self.structured("DEBT-001", "Open debt", "Open", "DEBT"))
		self.write("docs/project/registers/DESIGN_ISSUES_ARCHIVE.md",
			"# DESIGN_ISSUES_ARCHIVE.md\n" + self.structured("DESIGN-001", "Unproved decision", "Resolved", "DESIGN"))
		errors = self.errors()
		self.assertTrue(any("invalid status 'Open' for debt_archive" in error for error in errors), errors)
		self.assertTrue(any("missing **Decision:**" in error for error in errors), errors)

	def test_archives_participate_in_duplicate_ids_and_link_checks(self):
		self.write("docs/project/design/EXAMPLE.md", "# Example\n")
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured("DEBT-001", "Active debt", "Open", "DEBT"))
		self.write("docs/project/registers/TECHNICAL_DEBT_ARCHIVE.md",
			"# TECHNICAL_DEBT_ARCHIVE.md\n" + self.structured(
				"DEBT-001", "Duplicate archived debt", "Resolved", "DEBT",
				"- **Resolution:** [missing](../design/MISSING.md) [bad anchor](../design/EXAMPLE.md#missing)\n"))
		errors = self.errors()
		self.assertTrue(any("duplicate ID DEBT-001" in error for error in errors), errors)
		self.assertTrue(any("broken Markdown link '../design/MISSING.md'" in error for error in errors), errors)
		self.assertTrue(any("missing Markdown anchor #missing" in error for error in errors), errors)

	# --- IDs and cross-references --------------------------------------
	def test_duplicate_id_across_registers_is_rejected(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "One"))
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "Two"))
		errors = self.errors()
		self.assertTrue(any("duplicate ID BUG-001" in error for error in errors), errors)

	def test_wrong_register_prefix_is_rejected(self):
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured("BUG-001", "Wrong prefix"))
		errors = self.errors()
		self.assertTrue(any("prefix does not match" in error for error in errors), errors)

	def test_dangling_cross_reference_is_rejected(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "One") + "\nSee `BUG-999` and `DESIGN-004`.\n")
		errors = self.errors()
		self.assertTrue(any("dangling cross-reference BUG-999" in error for error in errors), errors)
		self.assertTrue(any("dangling cross-reference DESIGN-004" in error for error in errors), errors)

	# --- statuses and evidence -----------------------------------------
	def test_invalid_status_is_rejected(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "Bad status", "Banana"))
		errors = self.errors()
		self.assertTrue(any("invalid status" in error for error in errors), errors)

	def test_quirk_and_intentional_require_rationale(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "Quirk", "Quirk"))
		errors = self.errors()
		self.assertTrue(any("require a non-empty **Rationale:**" in error for error in errors), errors)

	def test_missing_required_fields_are_rejected(self):
		self.append("docs/project/registers/BUGS.md", "\n### BUG-001 — Missing fields\n- **Status:** Confirmed\n")
		errors = self.errors()
		self.assertTrue(any("missing required field **Component:**" in error for error in errors), errors)
		self.assertTrue(any("missing required field **Evidence:** or **Reproducer:**" in error for error in errors), errors)

	def test_fixed_bug_in_open_register_is_rejected(self):
		self.append("docs/project/registers/BUGS.md", self.structured("BUG-001", "Fixed wrong place", "Fixed"))
		errors = self.errors()
		self.assertTrue(any("Fixed entries belong in BUGS_FIXED.md" in error for error in errors), errors)

	def test_false_fixed_bug_claim_missing_evidence_is_rejected(self):
		self.append("docs/project/registers/BUGS_FIXED.md", self.structured("BUG-001", "Fixed no proof", "Fixed"))
		errors = self.errors()
		self.assertTrue(any("missing **Test:**" in error for error in errors), errors)
		self.assertTrue(any("missing **Commit:**" in error for error in errors), errors)

	def test_false_debt_resolution_missing_link_is_rejected(self):
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured("DEBT-001", "Resolved no link", "Resolved", "DEBT"))
		errors = self.errors()
		self.assertTrue(any("missing **Resolution:**" in error for error in errors), errors)
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured(
			"DEBT-002", "Resolved no link", "Resolved", "DEBT", "- **Resolution:** fixed somewhere\n"))
		errors = self.errors()
		self.assertTrue(any("requires a Markdown link in **Resolution:**" in error for error in errors), errors)

	def test_false_closed_debt_and_design_claims_missing_evidence_are_rejected(self):
		self.append("docs/project/registers/TECHNICAL_DEBT.md", self.structured(
			"DEBT-003", "Closed without proof", "Closed", "DEBT"))
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured(
			"DESIGN-003", "Closed without proof", "Closed", "DESIGN"))
		errors = self.errors()
		self.assertTrue(any("resolved/closed debt claim missing **Resolution:**" in error for error in errors), errors)
		self.assertTrue(any("resolved/closed design claim missing **Decision:**" in error for error in errors), errors)

	def test_false_design_resolution_missing_evidence_or_owner_is_rejected(self):
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured("DESIGN-001", "Resolved no proof", "Resolved", "DESIGN"))
		errors = self.errors()
		self.assertTrue(any("missing **Decision:**" in error for error in errors), errors)
		self.assertTrue(any("missing **Rationale:**" in error for error in errors), errors)
		self.assertTrue(any("Markdown link in **Design:**" in error for error in errors), errors)
		self.assertTrue(any("missing **Approved by:**" in error for error in errors), errors)
		self.append("docs/project/registers/DESIGN_ISSUES.md", self.structured(
			"DESIGN-002", "Agent approval", "Resolved", "DESIGN",
			"- **Decision:** chosen\n- **Rationale:** preferred\n- **Design:** [design](../design/EXAMPLE.md)\n- **Approved by:** Claude agent\n"))
		errors = self.errors()
		self.assertTrue(any("an agent cannot record a design decision as approved" in error for error in errors), errors)

	# --- links and anchors ---------------------------------------------
	def test_markdown_links_and_anchors_are_checked(self):
		self.write("docs/project/design/EXAMPLE.md", "# Example\n\n## Repeated\n\n## Repeated\n")
		self.append("docs/project/registers/BUGS.md",
			"\nSee [design](../design/EXAMPLE.md#repeated-1), [same](#bugsmd) and [broken](missing.md).\n"
			"Also [bad anchor](../design/EXAMPLE.md#missing).\n")
		errors = self.errors()
		self.assertTrue(any("broken Markdown link 'missing.md'" in error for error in errors), errors)
		self.assertTrue(any("missing Markdown anchor #missing" in error for error in errors), errors)
		self.assertFalse(any("repeated-1" in error for error in errors), errors)
		self.assertFalse(any("#bugsmd" in error for error in errors), errors)

	def test_valid_links_inside_code_are_ignored(self):
		self.append("docs/project/registers/TECHNICAL_DEBT.md", "\n```\n[x](missing.md)\n```\n`[y](also-missing.md)`\n")
		self.assertEqual(self.errors(), [])


if __name__ == "__main__":
	unittest.main()
