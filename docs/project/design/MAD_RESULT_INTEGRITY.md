# Authoritative result integrity — approved directions and finding traceability

**Status:** internal design and continuity record. Records owner-approved
directions from Stage R1.0G (2026-12-21) separately from pending implementation
decisions. Does not authorize implementation, format changes, UI work or test
changes by itself.

**Source revision reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`
(2026-12-21).

**Related records:** [`../registers/BUGS.md`](../registers/BUGS.md) (BUG-073 to
BUG-080), [`../registers/TECHNICAL_DEBT.md`](../registers/TECHNICAL_DEBT.md)
(DEBT-016, DEBT-017), [`../registers/DESIGN_ISSUES.md`](../registers/DESIGN_ISSUES.md)
(DESIGN-014 to DESIGN-016), [`../registers/UI_COVERAGE.md`](../registers/UI_COVERAGE.md)
(UI-104 and others), [`../STATUS.md`](../STATUS.md),
[`../registers/ROADMAP.md`](../registers/ROADMAP.md),
[`../ENGINEERING_PRINCIPLES.md`](../ENGINEERING_PRINCIPLES.md) ("Report
Integrity"), [`MAD_REFRESH_PUBLICATION.md`](MAD_REFRESH_PUBLICATION.md) §6.

---

## 0. Context

The R1.0 Authoritative Result Integrity Assessment (private evidence, 2026-12-21,
assessed revision `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`) confirmed that a
publication receipt establishes generation identity, definition/parameter
binding, declared column metadata, a recorded row count and the existence and
non-zero size of the row database, but does not bind or verify the SQLite row
content. Warm-cache synthetic-fixture experiments demonstrated silent incorrect
success on macOS, Linux and Windows for same-count content changes, truncation
that SQLite reports as malformed, incomplete databases and stripped-publication
fallbacks, and showed that a reviewed pinned generation can change after
selection.

R1.0 was an experimental investigation: no production source, test, format or
register was changed by it. Stage R1.0G records the findings in the engineering
registers (see §5) and records the owner-approved directions below.

The approved directions are **principles and scope decisions**. They do not
choose receipt fields, encoding, algorithms, verification frequency, performance
budgets, UI layouts, file formats or implementation order; those remain pending
owner decisions recorded in `DESIGN_ISSUES.md` and §"Pending decisions".

---

## 1. D1 — Graceful failure on confirmed invalid data (owner-approved)

When data is *confirmed invalid* (for example, a verification failure under an
approved integrity contract, a failed SQLite read or a count/schema disagreement),
the affected operation must fail safely and the native application must remain
responsive and usable.

Requirements:

- Do not display confirmed invalid result data.
- Withdraw affected displayed results when invalidity is discovered.
- Preserve healthy unrelated documents and operations.
- Preserve the report definition and user edits.
- Explain the failure in actionable, understandable language.
- Offer appropriate actions such as refresh, return to design, select another
  result or close the affected report.
- Never automatically reconnect during an offline operation.
- Never silently substitute another generation.
- Preserve existing export destinations on failure.
- Preserve evidence and avoid destructive automatic recovery where practical.
- Rebuild disposable derived caches from healthy authoritative results when the
  contract permits.

The exact application UI (dialogs, banners, status-line wording, page
withdrawal, which actions are offered on each platform) remains a design and
implementation task. `UI_COVERAGE.md` records where native workflows for
verification state and failure handling are incomplete today (for example
UI-104, UI-103, UI-097). Implementing any part of this direction is subject to
the normal approval and sequencing rules.

**Boundary:** This direction describes required behavior once invalidity is
confirmed. It does not define how invalidity is detected; detection scope and
mechanisms are pending under D3 and DESIGN-014.

## 2. D2 — Compatibility baseline (owner-approved deferral)

The owner does not require permanent support for every intermediate
development-era cache and storage representation.

- Preserve existing behavior where practical.
- Avoid silent reinterpretation or destruction of historical data.
- Explicitly defer the formal compatibility baseline until the storage and
  field-type architecture is sufficiently stable.
- A future compatibility commitment must identify the supported:
  - container formats;
  - document store revisions;
  - publication receipt versions;
  - logical field-type contracts;
  - historical snapshot representations;
  - migration and refusal behavior.
- Do not designate MAD 1.0 or any specific current revision as the approved
  baseline.
- No new legacy readers or migration infrastructure are introduced by this
  direction.

**Current behavior remains as implemented:** existing legacy compatibility reads
(where present), strict receipt validation and "a modern cache failure never
falls back to legacy" remain in force. The confirmed ambiguity where a stripped
modern cache looks like a legacy cache is recorded as BUG-079; the surface
policy for legacy/unverified reads is part of pending decision D5 in
DESIGN-014, not decided by D2.

## 3. D3 — Integrity objective (owner-approved scope)

The initial integrity objective covers:

- accidental storage corruption;
- incomplete operations;
- unintended result modifications;
- publication and metadata inconsistencies;
- incorrect generation substitution;
- preservation of reviewed result identity.

Authentication against deliberate replacement of both data and verification
metadata is **outside** the initial guarantee.

- Ordinary content verification must not be presented as proof of authenticity.
- If the threat model later includes malicious local modification, a keyed
  mechanism (or the accepted residual risk) must be explicitly decided; see
  DESIGN-014.

The exact receipt fields, encoding choices, algorithm implementation,
verification frequency and performance budgets remain pending decisions
(DESIGN-014). Measurements from R1.0 prototypes (whole-file hashing and
canonical/segment digests at small/medium/large sizes) are retained in the
private assessment for that decision; they are not production estimates.

## 4. D4 — Historical report snapshots (owner-approved future product proposal)

A future product direction makes report data transparent and explicitly
preservable by users. It is recorded as a proposal; it does not authorize a new
file extension, persistent format, UI implementation or any change to current
default save behavior.

Distinguish these objects:

| Object | Owner and lifetime |
|---|---|
| Portable report definition (`.mad` document) | User-saved definition/layout; never contains credentials or materialized rows. |
| Engine-managed disposable cache | Derived from the definition and sources; purgeable; rebuilt or refused offline. |
| User-managed historical data snapshot | Explicitly saved data chosen by a user; independent of later source/refresh changes. |
| Historical report snapshot | A user-saved snapshot that also preserves the applicable report definitions/layout needed to view it later. |
| Fixed rendered archive (for example PDF) | A rendered artifact; not queryable and not a substitute for the definition or rows. |

Considered future workflows:

- View report data information: display refresh date, source identity, size,
  record count and verification status.
- Save an explicitly selected historical snapshot.
- Open a compatible historical snapshot.
- Save a portable report with an explicitly selected data snapshot.
- Manage historical snapshots.
- Clear eligible disposable cache data.
- Review and export historical results offline.

Design questions that must be answered before implementation:

- Definition compatibility: what happens when the snapshot's layout/definition
  no longer matches the current format or app version?
- Field-type compatibility: how are logical types, decimals, temporals, NULLs
  and binary values preserved and interpreted?
- Composition: does a snapshot capture the root result, contributing node
  results, or both, and how are their identities validated?
- Historical calculation and layout semantics: are aggregates/layouts
  recomputed from stored rows under current rules, or frozen as rendered?
- Confidentiality: included business data leaves the engine-managed cache and
  may contain confidential records; what consent, warnings and protection apply?
- Explicit inclusion consent: saving definitions and data together must be an
  explicit user action, never a silent default.
- Backward compatibility and refusal behavior for older/newer snapshots.
- Storage overhead, retention and cleanup ownership.
- Result origin and historical labeling (distinguish a snapshot from a live
  verified publication).
- Credential exclusion: snapshots never carry credentials or decryption keys
  beyond what the approved storage protection requires.

Current portable document and cache separation remains in force. The proposal is
tracked as DESIGN-016.

---

## 5. R1.0 finding traceability

This table is a traceability map, not a reclassification: every experiment's
outcome class is the one recorded in the original R1.0 assessment
(`MAD-R1.0-Result-Integrity-Assessment.md`, private evidence). Experiments that
share an underlying cause map to the same maintained record, but experiments
with different outcomes are listed separately so the record never blurs:

- **Silent incorrect success** — exit 0 and the requested output differs from
  the independent reference or is incomplete (data could be wrong).
- **Inconsistent metadata** — recorded metadata contradicts other evidence
  (receipt/map/files) while returned rows match the reference; no row-content
  error was observed for that experiment.
- **Explicit legacy / unverified path** — the documented compatibility path
  returned healthy rows but did not label the result as unverified, or a
  genuine legacy cache was accepted as documented.
- **Detected and refused / recovered** — a structured error was returned
  without substitution, or a damaged derived cache was rebuilt from pinned rows.
- **Correct control** — matched the reference and the documented contract.

C2-12 preserves the row count and changes the grand total 5284.41→5284.51; the
R1.0 summary's "total unchanged" annotation is superseded by this correct
reading (the assessment's per-case table records the total as 5284.51).

| Outcome class | R1.0 experiments | Observed behavior and finding | Primary record |
|---|---|---|---|
| Silent incorrect success — row content not bound | C2-01…C2-05, C2-08…C2-12, C2-P, C5-01, C5-02, C6-03b, D-02, D-11, D-12, L-02, W-02 | Same-count row edits, swaps, offsetting changes, row replacement, group-membership change, NULL/empty change, late-row change (C2-12: row count preserved, grand total 5284.41→5284.51), parameterized v2 gap (C2-P), root/node row mutation (C5-01/C5-02) and post-pin reviewed-generation mutation (C6-03b) are returned/exported with exit 0. D-02/D-11/D-12 are the Research D surface confirmations of C2-01/C2-12/C2-09; L-02/W-02 are Linux/Windows confirmations of the same-count change. No content binding exists. | **BUG-073** (Confirmed); DESIGN-014; R1.0C/D/E |
| Silent incorrect success — row count not enforced | C2-06, C2-07, C3-07, D-03, D-04 | Deleted row (C2-06/D-03), inserted row (C2-07/D-04) and valid-but-incomplete database with the same schema (C3-07) are accepted with exit 0 after a recount silently replaces the receipt's recorded count (11/13/6) with no disagreement reported. | **BUG-074** (Confirmed); R1.0A |
| Inconsistent metadata — recorded count wrong in both receipt and map, rows correct | C4-02b, C4-02c, D-09 | Receipt and map agree on a row count of 11 (C4-02b/D-09) or 13 (C4-02c) while the file holds 12 rows; exit 0, recount yields 12, summary/inspect report 12; the metadata disagreement is silently ignored and the rows match the reference. Same count-validation gap as BUG-074, but classified **INCONSISTENT_METADATA**, not silent incorrect data. | **BUG-074** (Confirmed); R1.0A |
| Silent incorrect success — SQLite row errors become NULL | C3-03, D-05, L-04, W-04 | Truncated `.maddb` returns 12 all-NULL rows with exit 0 on every data surface (macOS C3-03/D-05, Linux L-04, Windows W-04); SQLite `quick_check` reports malformed/rowid-out-of-order on the same file. | **BUG-075** (Confirmed); R1.0A |
| Silent incorrect success on one surface (HTML); other data surfaces correctly refused | C3-04, C3-05, D-06, D-07 | With corrupted bytes or the result table dropped, `result`, CSV/JSON/json-report exports and `serve` refuse with `E_OUTPUT` (correct), but `mad export --cached --format html` exits 0 with an incomplete 1-page/7-line document (healthy 79 lines/15,210 bytes). The silent outcome is confined to the HTML rendered surface. | **BUG-076** (Confirmed); R1.0B |
| Inconsistent / misleading metadata | C3-04, C3-05, C3-06, D-06, D-07, D-08, L-05, W-05 | `inspect` and `result --summary` report `available:true, rowCount:12` when the row database is structurally damaged, the table is dropped or a column is missing, while row access refuses (`E_OUTPUT`) or, for HTML on C3-04/C3-05/D-06/D-07, succeeds incompletely (BUG-076). D-08 (missing column) and W-05/L-05 are refused by row-consuming surfaces; the misleading metadata is the defect. | **BUG-077** (Confirmed); R1.0B |
| Silent incorrect success — wrong column kind changes CSV representation | C4-03b | Receipt and map both declare the amount column Integer/number while cells are TEXT decimals; exit 0; `result --json` and exact JSON still render `1250.00`, but CSV export emits `1250` (scale lost) with no diagnostic. | **BUG-078** (Confirmed); R1.0B; DESIGN-008 |
| Inconsistent metadata — map scale unvalidated; no observed output change | C4-03c | Changing only the map `dataPercision` 2→0 passes validation (the receipt records no scale); B1 surfaces are unchanged because the document schema scale dominates; map metadata is unvalidated. Same validation gap as BUG-078, classified **INCONSISTENT_METADATA** with no observed output change. | **BUG-078** (Confirmed); R1.0B; DESIGN-008 |
| Explicit legacy / unverified path (healthy rows, unlabeled) | C4-04c | Deleting receipt, committed marker, retained map and telemetry leaves only stable map + `.maddb`; exit 0 returns healthy rows through the documented legacy compatibility path with no unverified label in result/summary JSON. Assessment class EXPLICIT_LEGACY_OR_UNVERIFIED; no incorrect data observed. | **BUG-079** (Confirmed); DESIGN-014; R1.0C/D |
| Silent incorrect success — stripped modern publication returns mutated value | C4-04d, D-10 | The same strip plus row 1001 amount `1250`→`1251` returns `1251.00` with exit 0; summary/inspect report 12; no unverified label. | **BUG-079** (Confirmed); R1.0C/D |
| Silent incorrect success — derived layout reuse | C5-05 | Healthy derived layout cache is reused against damaged authoritative rows; rendered json-report export shows corrupted values and shifted totals for the verified generation. | **BUG-080** (Confirmed); DESIGN-014; R1.0D |
| Inconsistent metadata naming (no new defect) | U1 | Summary reports `Number` while `describe`/receipt report `Decimal` on the healthy baseline. | DESIGN-008 / DESIGN-014 evidence; no new defect |
| Correct refusal under current semantics; decision pending | C5-03 | Missing contributing node row file refuses the root read too (the current receipt validates every node). | DESIGN-014 (invariant semantics decision); no new defect |
| Explicit legacy path — documented supported behavior | C4-07 | Genuine legacy zero-row cache (stable map rowCounter 0 + zero-length row file, no modern metadata) is accepted with exit 0 and no unverified label. | DESIGN-014 (legacy labelling policy); verified control |
| Correctly refused controls | C3-01, C3-02, C4-01, C4-02a, C4-03a, C4-04a, C4-04b, C4-05a, C4-05b, C4-06, C5-06b, C6-03a, L-03, L-06, W-03, W-06 | Missing/zero-length row database, missing/malformed/renamed receipt-and-map, receipt-only row-count mismatch (C4-02a: exit 4 `E_GENERATION` "row count does not match its column map", no fallback), receipt-only type mismatch (C4-03a), missing modern receipt/marker/retained map, pinned-generation removal, and missing `.maddb` during render are refused with `E_GENERATION`; no legacy fallback or substitution; destination sentinels preserved. C4-02a is a verified control, not a BUG-074 failure. | Verified controls; no defect |
| Detected and recovered controls | C5-04a, C5-04b, C5-06a | Damaged or deleted derived `.madac` caches are detected and rebuilt once from pinned rows with identical page structure; authoritative files unchanged. | Verified controls; `MAD_LAYOUT_CACHE.md`, DESIGN-013 |
| Correct controls — generation ownership and pinning | C6-01, C6-02 | Generation ownership, retained/pruned selection, pinning, reviewed selection and explicit refusal without substitution behave as documented; sentinels preserved. | Verified controls; no defect |
| Correct controls — healthy, offline, stable publication | C1-01, C1-04, C1-05, C1-06, D-01, F-01, F-02, T-01, L-01, L-07, W-01, W-07 | Healthy baseline, zero-row publication, repeat-generation byte identity, legitimate source change, byte-stable reads with no SQLite sidecars, lock/pin markers, and zero provider contact on cached reads behave as documented. | Verified controls; evidence for DESIGN-014 |
| Detected and recovered — injected failures and process termination (tested bounds only) | E-01…E-06 | Injected refresh/receipt/retained-map failures, rollback, and interrupted/failed writer/serve/export processes leave prior publications and destinations intact and are reclaimed; **process-termination tests only** (no power-loss/crash/ENOSPC/Windows-handle coverage). | **DEBT-016**; no defect in tested bounds |
| Performance and measurement data | W-08; E/F prototype measurements | Byte stability, deterministic refresh row bytes and prototype verification costs at small/medium/large sizes. | DESIGN-014 (verification timing/performance pending); private R1.0 evidence |
| Research D surface matrix (68 silent successes) and platform confirmations | D-01…D-12; L-01…L-07; W-01…W-08 | Surface-by-surface distribution of the classes above: silent incorrect success on data surfaces, HTML-only success on structural failures (D-06/D-07), inconsistent metadata (D-09), explicit legacy (C4-04), and correct refusals (D-08). Linux and Windows confirm the same classes: L-02/W-02 (content), L-04/W-04 (NULL rows), L-05/W-05 (metadata misleading; row access refused), L-03/W-03 and L-06/W-06 (correct refusals), L-01/W-01 and L-07/W-07 (controls), W-08 (performance). HTML was the only rendered exporter that succeeded on structural failure. | BUG-073…BUG-080 (mapped by class above) |

Additional debt records:

- **DEBT-016** — durability and fault-injection verification stops at
  process-termination and single-filesystem assumptions; OS crash/power-loss,
  ENOSPC/EIO/permission failures, deterministic syscall-boundary crash windows
  (stable map → receipt → marker, prune interruption) and Windows open-handle
  races remain unexercised.
- **DEBT-017** — the repository has no permanent automated acceptance tests for
  published-result content integrity, row-count enforcement, SQLite row-read
  error propagation or rendered-exporter failure completeness; the R1.0
  experiments are private evidence until ported to permanent tests (proposed
  permanent acceptance tests in R1.0 §14).

## 6. Approved directions versus pending decisions

**Owner-approved in R1.0G (this record):**

- D1 graceful failure on confirmed invalid data (§1).
- D2 deferral of the formal compatibility baseline; no baseline designation; no
  new legacy readers/migration infrastructure (§2).
- D3 integrity objective covering accidental corruption, incomplete operations,
  unintended modifications, metadata/publication inconsistencies, generation
  substitution and reviewed identity; authenticity against deliberate
  replacement of data and metadata outside the initial guarantee (§3).
- D4 historical report snapshots recorded as a future product proposal only (§4).

**Pending owner decisions (tracked in `DESIGN_ISSUES.md`):**

- DESIGN-014: receipt v3 field set and version compatibility; canonical logical
  row encoding and its tie to DESIGN-008; cryptographic primitive/dependency
  stance (`MADSHA256` vs accelerated); verification timing/frequency and
  performance budgets; TOCTOU/immutability assumptions and verified-segment
  caching; legacy/unverified surface policy and machine contracts; derived
  layout content-identity policy; authenticity/keying if later in scope; node
  invalidation semantics (root vs node reads); error code/capability additions.
- DESIGN-015: when the storage/field-type architecture is stable enough to
  commit a compatibility baseline, and the supported container/store/receipt/
  field-type/snapshot/migration matrix.
- DESIGN-016: whether and how to pursue user-managed historical report snapshots
  and their format/consent/confidentiality/compatibility rules.
- Existing DESIGN-003, DESIGN-004, DESIGN-005, DESIGN-006, DESIGN-007,
  DESIGN-008, DESIGN-009, DESIGN-010, DESIGN-011, DESIGN-012 remain pending.

**Intended engineering sequence (not blanket authorization):**

1. R1.0A — SQLite read failures and row-count integrity.
2. R1.0B — Schema validation and complete error propagation.
3. R1.0C — Receipt v3 architecture and compatibility specification.
4. R1.0D — Publication content integrity implementation.
5. R1.0E — Pinned verification and durability/performance acceptance.
6. R1.1 — Independent numerical verification.
7. R1.2 — Relational and reporting correctness.
8. R1.3 — Expanded fault injection and recovery.
9. 3E.3C — Field-type and storage architecture.

This sequence is an intended direction recorded by the owner; each stage requires
its own assignment and approvals.

## 7. Non-authorization

Recording D1–D4 and the R1.0 findings does not authorize:

- production source, test, format, UI or script changes;
- a new file extension, persistent format or change to default save behavior;
- new legacy readers, migration infrastructure or compatibility commitments;
- implementation of R1.0A–R1.0E or later stages;
- automatic remediation of any recorded BUG, DEBT or DESIGN entry.
