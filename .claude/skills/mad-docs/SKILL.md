---
name: mad-docs
description: Maintain MAD documentation, site exclusion boundaries, translations, reference facts, bug and task registers and documentation checks. Use when editing docs, README, contributing/security/conduct pages, localization, Jekyll configuration, roadmap or tracking records, or when locating project architecture references.
---

# MAD documentation and records

Follow the root `AGENTS.md`, including scope, approval and protected instruction files. Documentation changes that alter architecture, security policy or acceptance criteria are not routine editorial changes. A documentation task does not authorize acting on a roadmap or bug entry.

For an extension guide, follow one real implementation from discovery to failure. Include a positive test, a refusal, affected targets and unsupported surfaces. Verify example commands on the intended executable. Keep stable identifiers and placeholders consistent across translated pages and distinguish product UI strings from developer diagnostics.

## Public documentation and localization

- `https://docs.everydayapps.com` is served by GitHub Pages/Jekyll from `docs/`; inspect `_config.yml`, `docs/CNAME` and `docs/robots.txt` as applicable. `docs/project/`, `docs/archive/`, `docs/superpowers/` are excluded from the built site. They are working records, archived designs, and plans/specs respectively, **not private storage** in this public repository. Public pages must not link to these trees. `scripts/docs/check_site_facts.py` enforces site facts and exclusions.
- Follow `docs/project/localization/LOCALIZATION.md` as the localization contract. All required translations of public documents must remain consistent. A rewrite of `README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `docs/index.md`, or `docs/developers/index.md` must update the five other language versions in the same change; a new public page must be translated into all five other languages at once under the current six-language contract. Verify the current required languages and document inventory against the contract and validation tools, not historical page counts. Follow the front matter, naming and language-switcher requirements. Never treat outdated translations as finished.
- Keep public claims grounded in actual supported behavior and current source. `Versions.yml` and `scripts/dev/versions.py check` govern intended versions. Verify command examples against the authoritative CLI registry/help and actual build paths. Do not copy volatile counts, dependency versions or release dates unnecessarily.
- Keep repository root limited to project/tooling files (e.g., `README.md`, `LICENSE`, `NOTICE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `AGENTS.md` and required configuration). Use `docs/` for documentation and the designated working/archive trees for records. Do not add temporary evidence to tracked docs.

## Tracking files: maintain, do not act on

- `docs/project/registers/BUGS.md`, `TECHNICAL_DEBT.md`, `DESIGN_ISSUES.md` and `TASKS.md` are records. Use the `mad-engineering-review` skill for recording rules, statuses, stable IDs, handoff reporting and archive splitting. Add new evidence, record a fix and re-status work within the authorized task; recording an issue never authorizes remediation or starts queued work. Do not start an entry unless the user authorizes that task by name/number or an explicitly scoped instruction.
- `BUGS.md` is the open record for observed wrong or suspicious behavior: distinguish **Confirmed** (reproducible proof), **Investigate** (missing evidence) and **Quirk**/**Intentional** (rationale). When fully fixed, move the entire entry verbatim (including its `Now:` line, test and commit hash) to `BUGS_FIXED.md`. Leave a one-line index under the same framework heading in `BUGS.md`, so existing references still land. Older “Already fixed (for reference)” entries live in the archive. Archiving is a move, never a rewrite. Partly fixed entries remain open until the remaining defect is closed, and a pending PR issue moves to fixed only when the target revision supports it.
- `TECHNICAL_DEBT.md` records maintainability, resource-cost, duplication and test-divergence findings with a concrete consequence (no style-only complaints). `DESIGN_ISSUES.md` records unanswered decisions, affected contracts, options, costs and owner, and records approved decisions only with rationale and a link to the authoritative design. New structured entries use unique stable `BUG-`, `DEBT-` and `DESIGN-` IDs with a documented collision check, required fields and one primary cross-link for overlaps. Keep completed debt/design items in the concise resolved section and follow `mad-engineering-review` when to split archives. `TASKS.md` cross-links rather than copying findings. Run `python3 -I scripts/docs/check_registers.py` for these records and policies; keep legacy headings/anchors and avoid wholesale migration of legacy entries.
- Never edit `docs/project/registers/TODO.md` (user wishlist). `ROADMAP.md` establishes planning order, not autonomous authorization. Do not rewrite historical evidence to make a change appear successful.

## Verification and references

Use `mad-verify` Tier 0 for documentation-only changes, including links, site facts, localization audit/catalog/translation checks as applicable. CI requires translation completeness; temporary local in-progress allowances are not PR readiness. Run a site build for applicable Jekyll/template changes and the appropriate code verification if executable samples or code changed. Report failures and incomplete translations truthfully. Follow `mad-pr-workflow` for PR evidence.

See [project map](references/project-map.md) for repository entry points, framework roles, development guidance and authoritative design references. If a path or claim is stale, locate the current source and correct the reference within scope rather than guessing.
