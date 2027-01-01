# Derived layout cache: dependency identity, compact records and bounded decoding

This record documents the derived-layout direction approved for Stage 3E.3B.4
(DESIGN-013, BUG-065, BUG-066). The layout page index (`reportIndexes`) and page
placements (`reportLayout`) remain disposable `.madac` SQLite caches; published
rows, publication receipts, definitions and exports are unchanged.

## Dependency identity

`MADReportFormatter` derives a canonical 64-character lowercase hexadecimal
SHA-256 digest (`layoutDependencyDigest`) from the versioned domain
`MAD-LAYOUT-DEPENDENCY-V2`. A layout is reused only under the same digest; a
different digest is a different derived namespace. Length-prefixed, tagged,
big-endian canonical records make the serialization unambiguous. Credentials
are not part of the store-graph serialization. The digest is cached against the
store context and edit revision and recomputed after an edit (including unsaved
edits, undo and redo, which mutate the live backing objects).

The V1 domain described below was introduced by PR #133 and included the
pinned result generation/row count but no row content or per-node consumption.
V2 keeps every pagination input below and adds the verification class and the
canonical consumed-entry digest described in "Verified dependency identity v2";
because the domain is part of the digest, V1 namespaces are never accepted as
V2 hits and are rebuilt as disposable derived data.

| Pagination input | Canonical source in the digest | Notes |
|---|---|---|
| Format/engine revision | `engine-revision-1`, platform (`apple`/`windows`/`linux`), OS version and runtime locale identifier | Conservative local invalidation when an engine or platform metric may change. |
| Document context | `filename` or file path, document URL canonical path, scratch override identifier (for example `madpreview`, `madpreview-qN`, `madprinter`) | Same-named documents in different locations differ; scratch preview/export stores remain isolated. |
| Render node | render query identifier, document model id, root query id, default database/query ids, database class | Keeps composed/non-root node layouts separate. |
| Pinned result | pinned result identifier and row count | Refresh changes the generation identifier and therefore the layout namespace. |
| Result schema | ordered column keys plus each column's identifier, field name, type, native type, precision/scale and length | Column order, type and identity changes invalidate. |
| Formatter geometry | formatter options, layout size, margins, paper size | Page size and margin changes derive a new namespace. |
| Effective definition | SHA-256 of the canonical store graph over the 23 owner entities, including unsaved edits | Sorted entities/attributes; ordered relationships preserved, unordered relationships sorted. Grouping, detail order, sections, band/row/element frames, visibility, typography, numeric formats, locale, font/style attributes and formulas are included. |
| Runtime presentation | Current locale where it affects formatting | Locale change invalidates conservatively. |
| MADQL relational grouping | Query group/sort descriptors are part of the effective definition graph and result schema/query context | Relational MADQL grouping is never rewritten as Designer report bands. |

### Verified dependency identity v2

R1.0D5 adds two framed inputs to the V2 digest after the existing pagination
inputs (tag `0x4d` verification class, tag `0x4e` consumed-entry digest):

- **Verification class:** `content-verified` only when the active render
  binding belongs to a live verified-result handle whose metadata is validated,
  whose entry structure is valid and whose row content was freshly verified for
  this operation. Shipping v1/v2, legacy, session, preview, unbound and
  historical render paths use `unbound` and cannot acquire `content-verified`
  status because there is no verified render binding.
- **Consumed-entry digest:** `MADLayoutDependencyConsumedEntriesDigestV1`
  (domain `MAD-LAYOUT-CONSUMED-ENTRIES-V1`) canonicalizes the consumed entries
  in ascending decimal query-identifier order and frames every value with an
  explicit length/absence marker. Each consumed `MADVerifiedEntryIdentity`
  contributes role/`queryIdentifier`, generation, row-file SHA-256 and byte
  length, retained column-map SHA-256 and byte length, publication identity,
  metadata SHA-256, row storage format/version, sorted required capabilities,
  column-contract tokens, parameter declaration digest and parameter value
  fingerprint digest. No credentials, raw parameter values or private context
  keys enter the identity; opaque digests are hashed into the final layout
  digest, never persisted in layout records. An empty/absent list and nil
  fields have deterministic framed encodings. The digest is independent of
  receipt, page-record, document and protocol format versions.

The render operation resolves the verified result before accepting any layout
hit: `MADVerifiedResultDelivery -newRenderBindingForQueryIdentifier:document:query:error:`
requires an active delivery/handle and query-to-entry agreement, performs a
fresh `ConsumeRows` whole-entry verification over the authorized descriptor or
private snapshot, creates a verified table bound to that verification epoch,
checks the retained column contract against the document declaration and
records the content-verified entry identity. The binding installs a verified
render result on `MADDocumentRenderDataSource`; the datasource returns that
result/table for rows, grouping and aggregates, and clears aggregate and
column caches on install/uninstall. The formatter refuses layout cache lookup
and page validation if the binding is missing, inactive, mismatched to the
render node or stale; page building revalidates lifetime at page boundaries
without re-hashing rows. Print and rendered export (`json-report`, HTML,
HTML-flow, PDF) consume the same bound operation, and node-scoped exports
require the binding's query identifier to match the exported node. Unsupported
node/format combinations remain explicit refusals (for example node-scoped
`json-report`).

Dependencies are therefore never discovered lazily from layout pages: every
consumed entry is freshly authorized before the layout identity is computed,
so a late/random page request cannot skip verification of an earlier page's
rows. A warm layout hit still pays one fresh whole-entry verification per
operation (descriptor hash and map validation bounded by the entry bytes, with
at most one private snapshot copy), amortized across all pages and aggregates in
that operation; no full-result hash or copy is repeated per page. Each later
operation independently verifies its inputs instead of trusting a prior epoch.

Unbound/session preview layouts remain separate namespaces and cannot match a
content-verified digest. Seeded old-identity files are ignored and preserved.
When a render operation is active, preview/export scratch isolation and explicit
pins keep their previous semantics while the verified binding owns the result
and table lease; unbinding restores prior state and closes the lease exactly
once. The test-only harness adds layout trace/rebuild-failure/cancellation hooks
only under `MAD_TEST_HOOKS`; shipping builds expose no selector, environment
switch or test API for v3 activation.

**One-query-per-binding assumption (R1.0D5 corrective clarification).** A
verified render binding authorizes rendering of exactly one verified publication
entry: the render node's own query entry (`"0"` for the report root, otherwise
the node's decimal query identifier). Every row, group-key, formula, aggregate
and First/Last value read by a supported render is served from that bound
entry's verified table; a composition joins its upstream child data during
refresh and materializes the joined result into the rendering node's own entry,
and MAD has no subreport element that reads a second independent entry while
rendering. End to end, `consumedEntryIdentities` therefore contains exactly that
one identity (root renders bind `"0"`, node-scoped renders bind the node's own
identifier), and a binding used with a different render role is refused with
`render_dependency_mismatch`. `MADLayoutDependencyConsumedEntriesDigestV1`
accepts a deterministic array and its shared unit test exercises synthetic
multi-entry arrays; those are digest-framing checks only, not an end-to-end
multi-entry render. A future feature that consumes another entry must extend the
binding to verify and bind every consumed entry or refuse the unsupported mix.

**Formatter pass authority (R1.0D5 corrective).** Each formatter format/load
pass records whether it ran under a verified render binding (and which binding)
or ordinary unbound rows. Page and cached row-ID requests revalidate that same
recorded pass authority: after unbind (which restores the previous ordinary
result), handle close/invalidation, rebinding or a same-role generation swap,
a stale page or cached row-ID request is refused (`render_pass_stale` or the
binding's inactive/revalidation error) instead of pairing the recorded layout
and index with restored ordinary rows or another operation's rows. An ordinary
pass likewise refuses if a verified binding appears before a new format. A later
format pass records its own authority; nothing is inherited implicitly. A newly
authorized format for the same content-verified identity still gets a normal
warm layout hit, and plain unbound rendering is unchanged.

**Internal control boundary (R1.0D5 corrective).** The render binding,
installation surface, exporter capability and host-inspection declarations are
engine-internal in `MAD/Source/MADVerifiedRenderingInternal.h`; they are not in
the distributed `MAD/MADVerifiedResultDelivery.h` public header. The verified
stream fresh-epoch reuse control is not a public `MADDataTableFast` property: the
table declares it privately and exposes only the engine-internal,
operation-scoped `-adoptFreshEpochForVerifiedEntryGeneration:`, which accepts
only the table's own verified binding entry generation. A normal external
consumer compiling against installed framework headers cannot select the reuse
shortcut or construct a render binding.
pagination may cause one local reformat, but no stale layout can be reused
without an identity match. Existing result receipts, legacy-result policy,
`E_STALE` export checks and provider SQL are unchanged. CLI export continues to
reject a changed definition with `E_STALE` before rendering; the formatter
identity protects direct document, Viewer, print and non-CLI paths where
`contentChanged:NO` used to reuse a same-name, same-generation layout
(BUG-065). `E_STALE` remains the export verification boundary, not a substitute
for the cache identity.

## Record format (MADPG001, version 1)

Records are fixed little-endian; there are no native struct dumps, pointers or
lossy number conversions. All multi-byte integers are checked before
allocation, indexing or length arithmetic.

Header (40 bytes):

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | ASCII magic `MADPG001` |
| 8 | 1 | format version (`1`) |
| 9 | 1 | kind (`1` row-ID index, `2` section layout) |
| 10 | 2 | flags (must be `0`) |
| 12 | 4 | entry count (`uint32`) |
| 16 | 8 | page index (`uint64`, zero-based) |
| 24 | 8 | identity hash (FNV-1a-64 of the 64-byte UTF-8 dependency digest) |
| 32 | 8 | checksum (FNV-1a-64 over header bytes 8..31 followed by the payload) |
| 40 | ... | payload, `count` entries |

Row-ID entry (8 bytes): exact two's-complement signed 64-bit row-ID bit
pattern, little-endian. Negative SQLite row IDs round-trip unchanged.

Section entry (20 bytes): `sectionType` signed `int16` (v1 accepts
`MADDocumentSectionType` 0..7); `reserved` `uint16` (must be 0); `groupLevel`
`uint64` (`UINT64_MAX` is the non-group sentinel); `rowID` signed 64-bit bit
pattern of the section's `detailRowId`.

Text encoding in records: the dependency digest is lowercase UTF-8 hex stored in
the manifest; record payloads contain no text. Geometry is not stored in page
records: page size, margins, typography and metrics are pagination inputs in the
dependency identity and placements are recomputed from the definition. A record
is at most 64 MiB (`MADLayoutRecordMaximumBytes`): at most 8,388,603 row-ID
entries or 3,355,442 section entries. Golden records and malformed-record cases
are pinned in `MADDatabaseSqlite3DatabaseTests` and ported to Linux and Windows.

## Versioned namespace, publication and legacy behavior

The compact stores use an isolated filename namespace:
`<legacyIdentifier>_v2_<identityDigest>.madac`. Legacy readers look only for
the unversioned `<legacyIdentifier>.madac` filename, so they cannot interpret
modern records as legacy archives; old readers rebuild their own legacy cache.
The v2 reader never reads legacy tables or archives. Legacy validity and
dependency identity cannot be established from an NSKeyedArchiver archive, so
legacy derived layout is not reused as if it belonged to the new identity;
verified pinned rows rebuild it offline. The legacy generic `MADArrayCaching`
path remains for existing callers/tests and refuses modern magic records rather
than unarchiving them as legacy blobs.

Each v2 store has two tables:

- `layout_pages_v1(page_index INTEGER PRIMARY KEY NOT NULL, kind INTEGER NOT NULL, record BLOB NOT NULL)`
- `layout_manifest_v1(id INTEGER PRIMARY KEY CHECK(id=1), format_version INTEGER, kind INTEGER, identity_digest TEXT, page_count INTEGER, completed INTEGER, manifest_checksum INTEGER)`

`manifest_checksum` is FNV-1a-64 over `MAD-LAYOUT-MANIFEST-V1`, fixed
version/kind/pageCount words and the UTF-8 digest. Publication is one
`BEGIN IMMEDIATE` transaction: clear prior v2 rows for this identity, insert
all `kind=1` and `kind=2` pages, write manifest fields with `completed=1` only
when every page was encoded and inserted, then `COMMIT`. Any missing directory,
encode failure, SQLite failure or write error rolls back to the previous valid
publication (or leaves the new store absent); closing before commit rolls back.
A pinned old reader of another generation/namespace is unaffected, and a
same-namespace reader sees either the complete prior publication or the
complete replacement, never a mix. SQLite journal/WAL/SHM sidecars are removed
only with the affected namespace during recovery. Derived namespaces are
disposable; publication and receipt files are never touched.

Downgrade/mixed-version behavior: an older MAD binary ignores `*_v2_*.madac`
and creates its own legacy `.madac`; the new binary ignores legacy `.madac`
for layout reuse and rebuilds from verified rows. A later upgrade back to the
new binary sees any existing v2 namespace for the matching identity only if its
manifest and records validate. Unsupported versions/kinds/schema fail open
validation and are discarded and rebuilt once when permitted.

## Validation: open versus access

Opening a warm layout store checks only bounded metadata, not every page
payload:

- required tables and expected columns/schema;
- a single manifest row with expected version, kind, digest, integer page
  count and checksum; `completed == 1`;
- coverage for both kinds: `COUNT`, `MIN/MAX(page_index)` equal the expected
  contiguous `0..pageCount-1`, no duplicate page index (primary key), matching
  kind, `typeof(record) = 'blob'`, and blob length within 40 bytes..64 MiB;
- reported page count agrees between the two caches.

Payloads are validated before consumption on every read, including lazy page
reads: magic, version, kind, flags, checked count/length arithmetic, exact byte
length, page index, identity hash, FNV-1a checksum, section type/reserved
fields and allocation success. The formatter then validates page-to-record
correspondence before page construction: row-ID records produce a contiguous
page membership and section `detailRowId` values match the row-ID sequence in
order. This detects truncation, bad lengths, checksum corruption, missing or
duplicate pages, swapped page records, mismatched index/layout pairs,
unsupported versions and damaged manifests. A warm open does not scan every
page's payload; reading a page validates that page.

## Recovery and failure

On open validation or cache initialization failure in the shared namespace, the
formatter discards only this identity's v2 files (and their SQLite sidecars)
and creates/rebuilds once from the pinned verified rows, with zero provider
opens. Override/scratch failures retain existing scratch-unavailable error
behavior so a failed override never falls back to the shared cache. On an access
or correspondence failure during page construction or a data-source read
(report/page first/last, validated layout/row IDs), the formatter finalizes the
cache handles, discards only this identity's v2 namespace (using the remembered
delegate and base identifier, so export/preview scratch state restored after
format is still handled), reopens the caches and runs one rebuild from the
pinned rows; the rebuilt page count must equal the expected count. A second
failure returns `MADReportRenderErrorDerivedLayoutCorrupt` (domain
`com.everydayapps.mad.render`, code 7) with the localized "The report could not
be rendered." message and the underlying details; the operation fails as a
whole. There are no retry loops, omitted sections, mixed generations, blank
successes or partial exports. The last valid result, receipt, timestamps and
existing output destination are preserved (export writes only after successful
rendering, and the failure test verifies a sentinel destination is unchanged).
For a verified render operation, authoritative refusal precedes derived-layout
recovery: damaged rows/maps stop the operation without rebuilding or deleting a
healthy layout namespace. Cancellation during a layout rebuild propagates the
cancellation rather than derived-corruption wrapping, leaves no completed
`completed=1` layout publication, and a clean retry rebuilds the same identity
from verified rows. A real integrated provider run exercises open-validation
failure (incomplete manifest), damaged decoded layout/index pages, sibling
layout isolation in composed documents, one maintained rebuild, cancelled
rebuild and persistent rebuild failure (`MADReportRenderErrorDerivedLayoutCorrupt`)
without changing authoritative receipt/map/row bytes.
PageBuilder returns the validated layout/error; all page views/export formats
see the same failure path.

Stream destinations follow the shared `MADReportExportWriter` contract: a file
URL is staged beside the destination and atomically replaces it only after the
whole export (including rendering) succeeds, while a nil URL (standard output)
spools to a private temporary file and copies only after successful finish, so
a renderer or data failure emits no bytes. Once the final copy to a
non-seekable consumer has begun, bytes already accepted by that consumer cannot
be retracted; a write failure (for example EPIPE after the consumer closes)
makes the export return NO with an observable error, and callers that need
all-or-nothing delivery must use a file URL. See
`testFailedStdoutExportEmitsNothingAndBrokenConsumerReportsFailure`.

## Decoded-page LRU

Only v2 stores use the decoded-page cache; legacy mode keeps its historical
unbounded cached-elements behavior for compatibility tests. The v2 cache is
owned by one `MADArrayCaching` instance (one owner, one identity digest and
kind) and bounded by `decodedByteBudget`:

- estimated cost per decoded page: `64` bytes container + `128` bytes per-entry
  metadata + `40` bytes per row-ID or `48` bytes per section, with checked
  arithmetic; arrays, `MADSectionRepresentation` objects and metadata are
  accounted as estimates, not measured heap size;
- LRU eviction under `@synchronized(self)`; zero budget or a page larger than
  the budget skips admission (and is never evicted into the cache); repeated
  access promotes; a replaced key updates cost; `purgeDecodedCache` clears all
  entries and accounting; teardown releases all entries;
- indexes remain disk-backed in SQLite; transient record buffers are bounded by
  the 64 MiB record limit and checked before copying; no decoded page is retained
  by the formatter beyond the active validated page/revision or by page builder
  render objects/lines (lines hold text/element objects, not layout arrays);
  `MADViewerController didReceiveMemoryWarning` purges decoded layout caches;
- the formatter exposes `decodedLayoutByteBudget` (default
  `MADArrayCachingDefaultDecodedByteBudget`); setting it updates live caches and
  evicts excess decoded pages immediately, and `0` disables admission/retention.
  The `MAD_TEST_LAYOUT_DECODED_BUDGET` environment override exists only when
  compiled with `MAD_TEST_HOOKS`. Aggregate memory across simultaneous readers
  scales with the number of live owner/generation caches, each bounded
  independently.

The default budget is **64 KiB per cache** (`65536`), selected from the
corrected Stage 3E.3B.4 access-pattern and memory measurements on clean and
diagnostic Release builds (seven fixtures: 5k base/dense/sparse/decimals, 5k
high-page, 331,603-row ledger and 500k base; seeded random permutation, forward,
reverse, near-end, alternating and working-set revisit sequences). Every
measured 16-page working set fitted in 64 KiB with no oversized-page skips
(observed estimated peak 5,424–62,352 bytes across both caches), giving the
same 224 hits/32 misses and p50 0.001 ms as 1 MiB and 8 MiB; 0 disables the
cache and gave 0 hits/p50 0.009–0.015 ms. Full one-pass scans gain no hits at
any budget: 64 KiB added ≤0.006 ms median p50 over 0 (eviction bookkeeping),
while 8 MiB raised peak footprint by up to ~9.6 MiB (34.5 MB vs 24.9 MB maximum
observed) and its eviction spikes reached 1.4 ms vs 0.063 ms at 0. Actual page
builds were unaffected (p50 ~1.37 ms base5k, ~0.06 ms high-page across
budgets). Simultaneous reader memory (base500k, 1/2/4 readers) grew linearly
with readers (physical footprint ~43/61/98 MB, of which decoded usage was
~35 KB per reader at 8 accessed pages; decoded cache is bounded separately per
owner/generation); after release all retained owner references returned to 0
and five open/format/access/close cycles settled at ~26.3 MB footprint /
~2.2 MB live heap with no retained owner references. Full raw samples,
sequences, seeds and summaries are in the Stage 3E.3B.4 evidence. No
entry-count limit is treated as a memory bound.

## Tests and portability

Portable implementation: `MADSqlite3/Source/MADLayoutRecord.{h,m}` and
`MADSqlite3/Source/MADArrayCaching.{h,m}` with no Apple-only Foundation/Core
Graphics APIs; the formatter identity uses `NSOperatingSystemVersion` on Apple
and `operatingSystemVersionString` on GNUstep/Windows. Source inventories
include the new files (`Linux/cmake/MADSqlite3Sources.cmake`,
`Windows/Engine/cmake/MADSqlite3Sources.cmake`, Xcode project). Tests cover
golden bytes, malformed records, namespace isolation, atomic rollback,
manifest/coverage damage, budget zero/oversize/eviction/purge/concurrency,
dependency identity invalidation/reuse, offline corruption recovery matching a
clean rebuild, and unrecoverable failure preserving the destination; Linux and
Windows ports and the Stage 3E.3B.4 evidence record platform results.

Correction verification (Stage 3E.3B.4 corrective pass) adds: the checked-in
independent correctness oracle `MAD/MADTests/MADCorrectnessOracleTests.m` with
compact fixtures (`MAD/MADTests/CorrectnessOracle/`), exact scaled-decimal
expectations and negative controls covering twins, tiny decimals, page/report/
group scopes, NULL/empty/zero, folded and nested groups, headers/footers,
repeated details, currency/locale, signed 64-bit and 2^53+1 IDs, duplicates,
descending membership, definition/result swaps, unsaved edits/undo/redo, saved
replacement, offline reopen, failed refresh and retry, pinned old generation
while newer publishes, cancellation and revision-5 MADQL parameter binding; store
stress tests for missing/truncated/duplicated/reordered/swapped/foreign page
records, mismatched index/layout pairs, corrupt late pages, missing schema/file,
legacy isolation and modern isolation; receipt/generation/result preservation with
a single offline recovery attempt; concurrent offline exports/page reads and
HTML-flow destination preservation; and the stdout non-seekable failure contract.
ASan+UBSan runs of the layout store/codec tests and in-process MAD corruption,
concurrency, recovery and stdout tests passed with no sanitizer report (the
fresh-process xctest child is incompatible with ASan interceptor startup and is
recorded as a harness limitation). TSan runs of the layout codec concurrency
test (after making the test's worker context block-free) and the concurrent
offline exports/page reads test passed with no race report.

## R1.0C proposal: authoritative content identity (BUG-080, not implemented)

The R1.0C architecture proposal
([`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md)
§9.1) records the design response to BUG-080. The implemented `V1` identity above
is unchanged; the proposal is not approved and no code changed.

- **Verified rows are the primary control.** Rendering, printing and export
  would obtain rows through the shared verified-reader contract; a healthy
  derived layout would never authorize consumption of unverified or corrupted
  authoritative rows.
- **Layout identity v2 (independent-review revision 2).** A new
  `MAD-LAYOUT-DEPENDENCY-V2` digest would bind the **actual authoritative
  result entries consumed by the layout, including non-root node entries**
  (subreports/nested/composed nodes/formula/aggregate inputs), not only the
  root render result. For each consumed entry it includes role/`queryIdentifier`,
  generation UUID, receipt/generation content identity (for v3: row-file
  SHA-256/byte length, retained-map SHA-256/byte length, storage/column contract
  and capability/version tokens) and verification class (`content-verified`
  vs `unbound`/session/historical for v1/v2/legacy); root-only content binding
  must not authorize reuse of a layout whose inputs include changed/unverified
  node entries. Existing definition/schema/platform/locale/geometry/render-node
  inputs remain; old v1 identities are not reused and derived caches are
  disposable. A layout built from unverified/historical/session rows records
  `unbound` and never acquires verified status; if later rendered for a
  verified result it is rebuilt with verified consumed-entry binding. The
  proposal is not approved or implemented.
- **Invalidation and recovery.** Identity/content/definition/schema changes,
  failed or cancelled verification and damaged derived records discard only that
  identity's derived namespace and rebuild once from verified rows; a second
  failure returns the existing corruption error and preserves the destination.
  Partial builds roll back and never commit `completed=1` from unverified rows.
