# BUGS.md

A running triage list of defects, quirks, and suspicious behavior surfaced by the
unit-testing effort. Each entry is locked down by a characterization test so the
behavior is documented even before it is fixed.

**Fixed defects are archived.** An entry whose defect is fixed moves -- full text,
commit hashes, tests and all -- to [`BUGS_FIXED.md`](BUGS_FIXED.md), and a one-line
index of it stays below its framework heading here, so a reference to "BUGS.md, the X
entry" still lands. This file is the open record: what is still wrong, still
suspicious, or deliberately left as it is.

Status key:

- **Confirmed** -- reproducible proof (test, command or source-level reproducer)
  shows the behavior is wrong; treat as a defect.
- **Investigate** -- suspicious but missing evidence or a needed decision; record
  what proof is missing.
- **Quirk** -- odd implementation detail that happens to produce correct output;
  state the rationale.
- **Intentional** -- deliberate behavior; state the rationale and authority.
- **Open** -- legacy status for known, unfixed entries.
- **Fixed** -- corrected; the complete entry has been moved to `BUGS_FIXED.md`.

New structured entries use stable `BUG-NNN` identifiers and the fields required by
`mad-engineering-review` (component, status, source path/symbol, evidence or reproducer,
impact, next decision or missing proof). Cross-links name one primary entry. Legacy
entries without an ID remain valid legacy text and are not rewritten. Partly fixed
entries stay open, and a pending PR issue stays open until the target revision supports
the fix; only then is the complete entry moved to `BUGS_FIXED.md`.

## MADAPI

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADDatabaseConnection` subclasses do not survive the base class's `NSCopying` / `NSCoding`
- `MADDatabase` is NSCoding-only, so secure archiving rejects it
- `MADConnectionViewController` / `MADConnectionSQLGenericViewController` `-databaseConnection` threw an NSString
- `MADDatabaseDataBinding`: `nil` vs `[NSNull null]` handled inconsistently
- `MADDatabaseDataBinding` turned malformed, empty or out-of-range Decimal values into SQL NULL
- `NSStringFromMADQueryType`: "TypeCache" missing for `MADQueryTypeCacheIndexDropParameters`
- `NSStringFromMADQueryType`: `MADQueryTypeSampleDataTableRange` unmapped

## MADDataStructures

*Archived (fixed; full text and tests in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The linked list and queue leaked their node chains on deallocation
- `MTEdge`'s convenience initializer dropped its object
- `MTGraph -removeVertex:` left edges that name the removed vertex

## MAD (framework)

* BUG-056 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-057 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-058 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-059 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-060 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-061 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-065 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-066 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-067 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-068 — fixed 2026-12-21: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-069 — fixed 2026-12-21: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-070 — fixed 2026-12-21: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-072 — fixed 2026-12-21: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-074 — fixed 2026-12-26: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-075 — fixed 2026-12-26: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-076 — fixed 2026-12-26: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-077 — fixed 2026-12-26: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-078 — fixed 2026-12-26: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-083 — fixed 2026-12-27: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-087 — fixed 2026-12-29: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-088 — fixed 2026-12-29: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

### BUG-071 — GNUstep libobjc2 @synchronized publishes its hidden class before initializing the associated mutex
- **Component:** GNUstep libobjc2 runtime (`@synchronized` / `objc_sync_enter`, pinned headless Linux/Windows toolchain)
- **Status:** Confirmed (pre-existing runtime finding; minimal TSan probe and source-level ordering; separate runtime/toolchain decision outside PR #137)
- **Where:** Pinned libobjc2 `associate.m:285-324` (`referenceListForObject`, `initHiddenClassForObject`) and `lock.h`/`spinlock.h`; installed `libobjc.so.4.6` `objc_sync_enter` (`objc_sync_enter+0x20` calls `pthread_mutex_lock`) and `referenceListForObject` (`calloc` hidden-class allocation / `pthread_mutex_init`). `findHiddenClass` reads `object->isa` without the pointer spinlock; `initHiddenClassForObject` assigns `object->isa = hiddenClass` before `referenceListForObject` calls `INIT_LOCK(list->lock)`.
- **Evidence:** Minimal private probe `sync_probe.m` (two pthreads synchronize on the same fresh `NSObject` with `@synchronized` behind a barrier, 200 rounds) under TSan reports an atomic read of size 1 in `pthread_mutex_lock` from `objc_sync_enter` racing with the other thread's 440-byte hidden-class/reference-list allocation in `referenceListForObject` (`sanitizers/sync-probe-tsan.log`). The three MAD test warnings with this stack shape (candidate reports 12, 13, 19; baseline run 1 report 13 and run 2 report 13) occur because both test harnesses make the main thread lock only after `dispatch_group_wait`, while GNUstep/libdispatch synchronization is uninstrumented by TSan; those tests do not exercise concurrent first-use. The runtime publication window is nevertheless a latent risk for any GNUstep code that first-enters `@synchronized` on the same object from multiple threads without external ordering. Stage 3E.3B.6 candidate TSan observations (base `74f93529d` vs branch commit `f051d7aaa`) still show warnings with this stack shape in the existing concurrent test harnesses (3 baseline / 2 candidate); no runtime or harness behavior changed and this entry remains open.
- **Impact:** On headless Linux/Windows GNUstep builds, concurrent first use of `@synchronized` on one object can race hidden-class `isa` publication against mutex initialization and lock an uninitialized mutex. MAD test harnesses do not trigger that concurrent-first-use window, and no MAD runtime failure was observed; the defect is in the pinned runtime, not introduced by PR #137.
- **Next decision / missing proof:** Runtime/toolchain owner decides whether to update/pin a GNUstep libobjc2 revision that initializes the hidden-class mutex before publishing it (or reorder `referenceListForObject`), or to adopt an external synchronization convention for new code; requires separate runtime reproduction/patch and approval. No runtime remediation is included in PR #137.

### BUG-073 — Published SQLite row content is not bound to the generation receipt, so same-count modifications are returned as successful results
- **Component:** MAD publication receipt/read path (`MADPublicationReceipt`, `MADDocumentExecution`, `MADReportExportSource`, `MADDataTableFast`) and every reader/exporter (CLI, `serve`, native apps)
- **Status:** Confirmed (reproduced on master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` on macOS, Linux and Windows in the R1.0 Result Integrity Assessment; the read path has no content digest, SQLite integrity check, schema check or observed-row-count comparison)
- **Where:** `MAD/Source/MADPublicationReceipt.m` (`MADReceiptValidateEntry`, `MADReceiptValidateColumn`, `MADPublicationVerifyGeneration` at `:2631-2669` validate identity, definition/parameter binding, map agreement and row-file existence/non-zero size only), `MADSqlite3/Source/MADDataTableFast.m:569-657` (`loadWithPlist:`, `recountRows`), `MAD/Source/MADReportExportSource.m:280-319, 743-779` (pin and row reader, no content check), `CLI/Source/Commands/MADCLIReportCommands.m:3186-3535` (`result`), `CLI/Source/MADCLIServe.m` (`node-result`, reviewed export).
- **Evidence:** R1.0 experiments (synthetic B1/B2/B3 fixtures; raw observations retained in the private R1.0 evidence package): C2-01 row 1001 amount `1250`→`1251` returned `1251.00` with exit 0 by `mad result --json`, `result --format csv`, cached CSV, exact JSON, HTML, json-report and `serve` node-result/export (independent reference `1250.00`; grand total 5285.41 vs 5284.41). C2-02…C2-05, C2-08…C2-10 label/note/NULL/entry-id/replacement and value-swap/offsetting changes (C2-09 swaps amounts with grand and group totals unchanged; C2-10 offsetting +10/−10 with grand total unchanged and shifted group totals); C2-11 group membership change; C2-12 late row `640.1`→`640.2` (row count preserved; grand total changes 5284.41→5284.51); C2-06/C2-07 row deletion/insertion map to BUG-074; C2-P parameterized receipt v2 shows the same gap. C5-01 mutating the composition root `.maddb` and C5-02 mutating node 1 `.maddb` return the mutated value (`-4.50` / `121.00`) with exit 0. C6-03b: a `serve` session pinned reviewed generation A after validation; mutating A's row database same-count (`1250`→`1249`) after a healthy B published made `serve export` for generation A succeed and overwrite a destination sentinel with CSV containing `1249.00`; `node-result` still returned A (pin prevents prune, not mutation). Linux L-02 and Windows W-02 confirm the same-count amount change returns `1251.00` with exit 0 and CSV contains it. D-02/D-11/D-12 are the Research D surface confirmations of C2-01/C2-12/C2-09; the Research D matrix's 68 silent-incorrect-success surface outcomes distribute across BUG-073…BUG-080 by outcome class (see `docs/project/design/MAD_RESULT_INTEGRITY.md` §5). All these are **silent incorrect success** outcomes. Healthy controls C1-01/D-01 match the independent reference; F-01/F-02/T-01 confirm stable publication bytes on legitimate reads and zero provider contact offline.
- **Impact:** Any same-count modification of the authoritative `.maddb` (single value, swap, offsetting change, group membership, NULL/empty, late row) is indistinguishable from legitimate data to every reader, exporter, CLI script and native viewer. Count- or total-only checks can pass while rows are wrong; reviewed/pinned generations can change after selection and still export successfully. This directly violates the report integrity principle that MAD must never silently present corrupted results as successful.
- **Next decision / missing proof:** Owner decisions on receipt v3 fields and older-reader compatibility, canonical row encoding (`DESIGN-008`), verification timing/frequency and performance budgets, pinned-verification/TOCTOU policy, legacy policy and error/machine contracts are recorded in `DESIGN-014` (approved boundaries D1/D3 in `docs/project/design/MAD_RESULT_INTEGRITY.md`); intended stages R1.0C–R1.0E. Permanent acceptance tests are proposed in `DEBT-017`. Related: `BUG-080` (derived layout reuse against damaged rows).
- **R1.0C design note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` proposes receipt v3 with whole-file SHA-256 binding of the finalized row database and retained column map, a shared verified-reader contract and verification-state policy, and per-operation re-verification boundaries (including post-pin), with bounded cross-platform measurements. **Independent-review reconciliation revision 2** adds the engine-owned verified-result lifetime/connection contract (`§3.4–§3.6`; no uncontrolled pathname reopen inherits verified status; map parsed from verified bytes; independent-review experiments reproduced pathname replacement on macOS/Linux and recorded Windows sharing/in-place behavior), explicit states/availability/delivery guarantees (`§6`), and repaired metadata hash bindings; it does not implement a fix. Receipt v3, verified-result ownership, backend stance and verification timing remain proposals awaiting owner approval; the defect remains open.

- **R1.0D2B implementation note (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, commit `8cbe0f9f1`, in review):** the internal engine verified-result path now verifies retained-map and row bytes against receipt v3 digests/lengths, parses maps from verified bytes, and binds new SQLite connections/enumerators to verified descriptor/snapshot bytes; deterministic replacement/damage/fresh-boundary/cancellation and concurrency tests pass on Apple/Linux/Windows. This does not close BUG-073 because existing writers still emit v1/v2, ordinary readers still refuse v3, and no delivered CLI/`serve`/native consumer activates the verified path yet (D3/D4); the reported behavior remains unchanged until that integration is assigned and verified. Correction `2674c5029` (2026-12-28, tested source, in review) confirms the Engineering Director SQLite open-binding finding on MAD's linked SQLite 3.53.3: the test-only forwarding VFS proves Linux unix VFS `xFullPathname` resolves `/dev/fd/N` and `/proc/self/fd/N` to ordinary pathnames before `xOpen`, so raw and new MAD verified connections/enumerators read swapped B after rename exchange, while Apple `/dev/fd` preserves descriptor binding and reads A. Linux explicit descriptor now fails closed (`adapter_unavailable`/`descriptor_path_unavailable`) and automatic mode uses the existing owner-private verified snapshot (original-source replacement after snapshot reads A; snapshot-object substitution refused before SQLite with `content_digest_mismatch`/`snapshot_path_changed` and zero B); Windows share-protected snapshot plus expected Win32 32/5 denial and unlocked controls are preserved. It also distinguishes short leaf `lease.isValid`/`failureError` `_leaseLock` checks under reader locks from full revalidation outside them. Cost/functionality change for owner: Linux automatic loses descriptor path and pays snapshot copy, finalized-snapshot 2× row-byte hash and small reuse overhead versus descriptor (paired Release measurements in PR); `DESIGN-014` automatic adapter policy and snapshot cost acceptance remain with Michael, and no new production VFS, dependency, architecture or owner policy is adopted. BUG-073 remains open.
- **R1.0D3A internal progress note (2026-12-28, branch `feat/r10d3a-result-availability`, implementation/test commit `781f0d837`, base `6412be583`, merged in PR #151 at `bfae2a299`; tested source `74bbd9308`):** the internal verified-result handle (D2B merged in PR #148 at `301be271e`) now has a shared internal observation/consumption consumer: `MADVerifiedResultObservation` separates metadata validation, receipt/map/SQLite structural agreement (declared versus observed count, ordinary table kind, ordered schema/types; not every cell), internal digest facts and row-consumption readiness, with metadata-only open depth and real verified table/enumerator/export-source consumption. Confirmed structural/binding failures (for example matching byte digest with wrong count/schema) invalidate the affected entry and preserve error categories instead of leaving a stale content-verified success; same-count changed bytes, substitution, missing/sidecar inputs, cancellation, contention and resource failures are permanently tested. This does not close BUG-073: existing writers still emit v1/v2, ordinary readers still refuse v3 and no CLI/`serve`/native delivery consumes the observation/verified path (D3/D4 remain pending). PR #151 correction (tested source `74bbd9308`) adds immutable canonical selection/ordered validation, non-damaging lazy map/capacity classification, terminal-damage preservation, operation-local completed work accounting and test-only SQL check counters; BUG-073 remains open (no delivered consumer/writer).

### BUG-079 — A modern publication stripped to legacy files is accepted without an unverified label and can return corrupted values
- **Component:** Publication compatibility read path (`MADDocumentExecution`, CLI `result`/`export`, `serve` publication load, headless document used by Windows)
- **Status:** Confirmed (R1.0 explicit legacy/unverified path with healthy rows: C4-04c; silent incorrect success: C4-04d, D-10)
- **Where:** `MAD/Source/MADDocumentExecution.m:779-976` (Legacy outcome loads the stable map and rows), `MAD/Source/MADPublicationReceipt.m` (`MADPublicationReadReceiptWithParameters` returns Legacy when receipt, marker and retained map are absent), `CLI/Source/Commands/MADCLIReportCommands.m` result/inspect output (no unverified field), `CLI/Source/MADCLIServe.m` (`open`/publication load and `node-result`).
- **Evidence:** C4-04c (**EXPLICIT_LEGACY_OR_UNVERIFIED** in the R1.0 assessment; healthy rows, no incorrect data observed): deleting `generation.json`, `publication-format.json`, retained `<gen>.mdcache` and telemetry while leaving stable `<hash>.mdcache` + `.maddb` returns healthy rows with exit 0 through the legacy compatibility path and no explicit unverified label in result/summary JSON. C4-04d/D-10 (**silent incorrect success**): the same strip plus row 1001 amount `1250`→`1251` returns `1251.00` with exit 0; summary/inspect report 12; no unverified label. C4-04a (committed marker, no receipt) and C4-04b (retained modern generation, no receipt) are **correctly refused controls** (`E_GENERATION`). C4-07 genuine legacy zero-row cache is accepted as documented legacy behavior (also EXPLICIT_LEGACY_OR_UNVERIFIED). iOS strict reads refuse legacy; macOS refuses unverified exports.
- **Impact:** Deleting all modern metadata produces a result that looks like an ordinary (and in practice unverified) legacy cache; in C4-04c healthy rows are returned without any unverified label, and in C4-04d/D-10 a modified value is then returned with exit 0. Because stripping removes every marker of modern publication, the legacy path cannot distinguish a stripped modern cache from a genuine old cache, so CLI/serve/Windows cannot signal trustworthiness.
- **R1.0B progress (partial, open):** Metadata-oriented CLI/serve outputs now carry the additive `verification` object; a stripped modern cache that loads through the pre-receipt compatibility path is labelled `structure:"legacy"` with `rows:"not-read"` in `inspect`/`result --summary` and `rows:"read"`/`"not-read"` in `serve node-result`, and `content:"not-checked"`. This makes the unverified compatibility read explicit on those surfaces (R1.0 C4-04c healthy rows are no longer unlabelled in metadata JSON), but full result/export outputs remain unchanged, a stripped modern cache is still indistinguishable from a genuine legacy cache, and owner decision D5/DESIGN-014 has not defined whether to refuse or label legacy reads on every surface. The defect remains open.
- **Next decision / missing proof:** Owner decision D5 in `DESIGN-014` (legacy/unverified surface contract: explicit capability-negotiated label or refusal in verified contexts; stripped-modern residue policy; zero-row legacy handling) and stages R1.0C/D; tests in `DEBT-017`. Related: `BUG-073`.
- **R1.0C design note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §6/§8 proposes (pending owner D5) explicit states including `unverified_historical`, availability/rowCount honesty, explicit opt-in or refusal for full legacy data/export/print, unattended refusal, non-overridable confirmed invalidity, and a v3 `madPublication` marker (with publicationId/entryGeneration/queryIdentifier) in the stable/retained column map so accidental stripping of receipt/marker/retained files is detected as incomplete modern publication rather than legacy. It also explicitly records that stripping every modern marker (including the map marker) remains indistinguishable from genuine legacy storage. Independent-review revision 2 separates working/session, managed published and explicitly preserved historical snapshot categories (§8.2–§8.4) and records the marker-association and metadata-integrity cases; no implementation exists and the defect remains open.

- **R1.0D2B implementation note (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, commit `8cbe0f9f1`, in review):** the internal verified-result handle refuses legacy/unversioned/v1/v2 receipts as unverified historical and never falls back to legacy or substitutes a later generation; public legacy policy and stripping behavior remain unchanged, so BUG-079 remains open pending D5/D3 and owner decisions.
- **R1.0D3A internal progress note (2026-12-28, branch `feat/r10d3a-result-availability`, implementation/test commit `781f0d837`, base `6412be583`, merged in PR #151 at `bfae2a299`; tested source `74bbd9308`):** the internal observation/consumption path retains the D2B unverified-historical refusal for v1/v2/unversioned receipts and performs no legacy or later-generation fallback; public legacy/unverified labelling and D5 policy remain unchanged, so BUG-079 remains open. PR #151 correction (tested source `74bbd9308`) preserves this boundary; BUG-079 remains open.

### BUG-080 — A healthy derived layout cache is reused against damaged authoritative rows and renders corrupted values
- **Component:** MAD derived layout cache (`.madac`) reuse and rendering row reads (`MADReportFormatter`, `MADDocumentRenderDataSource`, `MADArrayCaching`)
- **Status:** Confirmed (R1.0 silent incorrect success: C5-05)
- **Where:** `MAD/Source/MADReportFormatter.m`, `MAD/Source/MADDocumentRenderDataSource.m` (layout reuse and row reads), `MADSqlite3/Source/MADArrayCaching.m` (layout identity/records); design `docs/project/design/MAD_LAYOUT_CACHE.md` (dependency identity excludes row values; DESIGN-013).
- **Evidence:** Healthy B2 shared `.madac` cache (4 pages, 7 groups, 11 aggregate placements); authoritative `.maddb` row sale_id 2001 amount `30.37`→`99.99`; next probe reuses `.madac` files unchanged (no rebuild); `mad export --cached --format json-report` exits 0 rendering `99.99` with shifted group/report totals (grand total 1155.36 expected); an independent rendered check fails. Concurrent reference controls: damaged/deleted derived caches (C5-04a/b, C5-06a) are detected and rebuilt once from pinned rows; deleting `.maddb` refuses with `E_GENERATION` (C5-06b). C5-01/C5-02 root/node row mutations are recorded under `BUG-073`.
- **Impact:** A derived cache masks damage to authoritative rows, so a rendered export presents corrupted values and wrong aggregates as a successful verified report even though derived caches are supposed to be disposable, never authoritative.
- **Next decision / missing proof:** `DESIGN-014` decision D6 (bind layout reuse to authoritative content identity and/or always verify authoritative rows used for rendering; root-vs-node invalidation semantics) and stage R1.0D; tests in `DEBT-017`. Related: `BUG-073`.
- **R1.0C design note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §9.1 proposes verified authoritative reads as the primary control plus a `MAD-LAYOUT-DEPENDENCY-V2` identity bound to the **actual authoritative entries consumed by the layout, including non-root node entries**, with each consumed entry's receipt-v3 content identity and an explicit verification class (verified vs unbound/session/historical) so root-only binding cannot authorize unrelated node-layout reuse and unverified layouts never acquire verified status. Independent-review revision 2 supersedes the earlier root-only wording and adds separate envelope/storage/field/layout/snapshot version boundaries (§9.2). The proposal is not approved or implemented; the defect remains open.

- **R1.0D2B implementation note (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, commit `8cbe0f9f1`, in review):** verified-result ownership covers authoritative row/map consumption for the internal path; derived layout cache identity remains unbound and no production consumer activates the path, so BUG-080 remains open pending D5/D3.
- **R1.0D3A internal progress note (2026-12-28, branch `feat/r10d3a-result-availability`, implementation/test commit `781f0d837`, base `6412be583`, merged in PR #151 at `bfae2a299`; tested source `74bbd9308`):** derived-layout identity and renderer reuse are out of D3A scope and unchanged; per-consumed-entry layout binding remains D5, so BUG-080 remains open. PR #151 correction (tested source `74bbd9308`) leaves this boundary unchanged; BUG-080 remains open.
- **R1.0D5 internal verified-rendering progress note (2026-12-31, branch `feat/r10d5-verified-rendering`, initial base master `d83d45b382266a863db311011884bd71691fea9e` (PR #164), integrated with merged master `abcea462891bbc6308b2502c2f2646129f23fe01` (PR #166), in review; not merged):** internal verified rendering and the V2 derived-layout identity are implemented behind the existing test-only trusted provider and `MAD_TEST_HOOKS` harness, with no production v3 activation, shipping selector or public test API. A render operation obtains a fresh `ConsumeRows` verification for every consumed entry before layout lookup/acceptance, installs a verified render result/table on `MADDocumentRenderDataSource` (rows, grouping, formulas, aggregates and children share those inputs), revalidates binding lifetime at page/print boundaries without re-hashing rows, and binds `MAD-LAYOUT-DEPENDENCY-V2` to the verification class plus canonical consumed-entry digest (role/query, generation, row/map SHA-256 and bytes, publication/metadata identity, storage/capability/column/parameter-contract tokens); identity is independent of receipt/page-record/document/protocol versions and excludes credentials, raw parameter values and private context keys. BUG-080's reproduction (sale 2001 amount 30.37→99.99, same-length mutation with receipt/map/size unchanged and healthy layout reused, corrupted detail/group/page/report totals) is retained in the private D5 evidence; the new verified path refuses the mutated entry even with a healthy layout, while derived-only damage recovers once from verified rows without touching authoritative bytes. CLI/serve rendered routes (`json-report`, HTML, HTML-flow, PDF) and print callbacks use the bound operation with sticky failures and preserved destinations; unsupported node combinations remain refused. **Internal evidence only:** shipping `mad`/apps still use v1/v2 and refuse v3 without fallback, `DESIGN-014` public activation and native withdrawal/context/legacy policy remain pending, and BUG-080 remains open for shipping exposure until this work is independently reviewed/merged and production activation requirements are satisfied.

### BUG-081 — Cache namespace case-probe instability after atomic document replacement splits one cache across two directories on Docker Desktop host-mounted filesystems
- **Component:** MAD document store cache namespace canonicalization (`MADDocumentStore` POSIX path canonicalization and volume case probe)
- **Status:** Confirmed (bounded environment: Docker Desktop host-mounted APFS view through its FUSE layer; not reproduced on native macOS APFS, Windows NTFS or container-local Linux ext4/overlay; the same CLI suite passed 457/0 after moving the work directory to container-local storage)
- **Where:** `MAD/Source/MADDocumentStore.m:163-223` (`MADDocumentStoreVolumeIsCaseInsensitive`, `MADDocumentStoreCanonicalPosixPath`), called from `-cacheNamespace` (`:247`); cache namespace hash used by CLI/serve documents.
- **Evidence:** R1.0B independent-review Linux runtime acceptance mounted the work directory from the macOS host into Docker (`/work`): the suite recorded 456 passed, 1 failed (`FAIL S promoted preview becomes a verified publication without misclassifying it`; private R1.0B evidence `logs/final-corr-linux-r10b-cli.log`). Investigation (`logs/review-promo-linux*.py`, `logs/final-corr-linux-promo-probe*.log`, hash probe) showed: Docker Desktop's host-mounted APFS view is case-insensitive, so the probe normally lowercases the canonical path; after `mad serve write` atomically replaced the document, `stat` on the alternate-case spelling returned stale inode 11260 while the new file was inode 11321, so the inode comparison concluded case-sensitive and stopped folding case. A standalone GNUstep hash probe confirmed `235231185` is the hash of the lowercase path and `14056369` of the original-case path; before/after write `inspect` therefore moved the cache namespace directory from `235231185` (containing `235231185.mdcache`) to `14056369` (containing stable map `235231185.mdcache`). The test helper's cached pre-write cache path then read the old receipt directory while serve correctly wrote the promoted receipt in the new directory. Re-running the identical suite on container-local Linux storage (`--work /tmp/mad-r10b-work`) passed 457/0 (`logs/final-corr-linux-r10b-cli-cleanfs.log`); native macOS APFS and Windows NTFS runs also passed. The heuristic code was not changed in R1.0B; the failed log is retained.
- **Impact:** On a filesystem where alternate-case stat can return a stale inode after atomic replacement (observed with Docker Desktop host bind mounts), saving/replacing a document can split one document's cache namespace into two directories, leaving one directory with the old stable map/receipt and another with the promoted publication. Reads through the older namespace then appear stale or missing; cached generation retention, pins and prune operate on separate namespaces. This is an environment-sensitive namespace defect, not a fault in the promotion state logic.
- **Next decision / missing proof:** Determine whether the case-sensitivity probe can be made stable for FUSE/host-mounted views (for example avoiding repeated inode comparison, caching the volume result for the document's lifetime, or a filesystem-identity-based rule) or whether Docker Desktop host-mount paths should be documented as unsupported for cache namespaces; reproduce on a supported native filesystem before changing heuristic code. Preserve the failed experiment and the environment distinction. No production change is authorized by this entry. Related: `DEBT-017`, R1.0B engineering review §4 finding 5.


### BUG-084 — Same-path save restamp mutates a committed receipt definition binding and relies on incomplete revision/fingerprint tracking
- **Component:** `MADocument` same-path save/restamp path, `MADDocumentExecution -restampReceiptAfterSaveFromDigest:toDigest:expectedExecutionDefinitionDigest:error:` and shared `MADExecutionDefinition`
- **Status:** Confirmed (reproduced through the real UIKit `MADocument` save API; narrow fixes merged in PR #155 at `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`, tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`; open pending remaining MADQL same-path authoring reachability)
- **Where:** `MAD/Source/MADocument.m` same-path save decision and row-semantics snapshot, `MAD/Source/MADDocumentExecution.{h,m}` restamp gate/candidate validation, `MAD/Source/MADExecutionDefinition.{h,m}`, `MAD/Source/MADPublicationReceipt.{h,m}` legacy parse/validation helpers; previously `RptqStoreContext.m` prefix-only `queryChangeRevision` tracking and `MAD-ROW-SEMANTICS-V2` (omitting selected output fields, MADQL program and resolved relative source).
- **Evidence:** Baseline record: 1 control passed, 2 failing controls (`MADDocumentTests` presentation-only restamp control; field-binding stale restamp; v3/unknown/malformed receipt rewrite).
- **Reproducer:** On iOS Simulator using disposable documents and the real `MADocument` save API, a supported Designer field-binding edit (repointing the `region` label at `entry_id`, changing the classic active-field projection) saved changed bytes and restamped the legacy receipt's `definitionSha256`; `resultVerified` stayed `YES` immediately and after reopening, and export verification succeeded with the old columns/rows. In the same baseline, v3, version 99 and malformed receipts were temporarily replaced by the restamp write and restored after validation failed, changing inode/mtime.
- **D3C branch fix (unmerged):** `MAD-EXECUTION-DEFINITION-V1` is now the shared deterministic projection for classic, MADQL and composed definitions; `MADocument` captures the definition digest with the result and refuses same-path restamp unless the current projection matches; `restampReceiptAfterSaveFromDigest:toDigest:expectedExecutionDefinitionDigest:error:` requires the expected digest, parses legacy receipts strictly, validates version 1/2 and the complete candidate legacy receipt before any write, and never writes v3/unknown/malformed receipts. Controls pass for presentation-only legacy restamp preservation, classic field-binding/filter edits refusing stale reuse and reopening/exporting correctly, and v3/v99/malformed receipts preserving bytes, inode and mtime. Known-authoring-path limit: `madql apply` refuses `--out` equal to `--against`; same-path MADQL predicate edits were tested by applying to a new path and reopening/refreshing that path, not through a shipping same-path MADQL save API. PR #155 correction (tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`, fix commit `a2854e2ee`): the same-path restamp guard also validated `generation` and `definitionSha256` as strings before comparison or mutation; on the reviewed branch a present JSON null or integer in those fields raised `NSInvalidArgumentException` through the real save path. The extended real iOS save/reopen regression covers generation-null, definition-integer and combined variants: no exception, the presentation edit persists, no verified result or stale cached export succeeds, and receipt bytes, inode and modification time stay unchanged.
- **Impact:** An unguarded save path could label old rows as belonging to a changed definition while keeping old `publishedAt` freshness (silent wrong results after reopen/export); temporary replacement of immutable receipts could also touch committed receipt identity/file metadata for unsupported versions. The branch fixes the demonstrated classic stale-rebinding and unsupported-receipt write defects; legacy v1/v2 restamp retention remains a compatibility policy decision.
- **Next decision / missing proof:** Keep the shared projection/guard tests on Apple/Linux/Windows; decide legacy v1/v2 restamp restriction/retirement policy and public v3 activation under `DESIGN-014`/`DESIGN-017`; establish whether any supported surface can persist a same-path MADQL edit (currently `madql apply` only writes a new path and the UIKit save path was exercised on classic documents). Related: `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §7, `ADR-0005`, `BUG-073`, `DESIGN-014`, `DESIGN-017`.

### BUG-089 — D3C definition digest in the row-semantics snapshot breaks UIKit design-preview classification for layout-only field references
- **Component:** UIKit `MADocument` verification/design-preview classification (`MADocumentRowSemanticsSnapshot`, `MADExecutionDefinitionSnapshot`)
- **Status:** Confirmed (observed on merged PR #155 base `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2` after supplying the fixture metadata described in `BUG-090`; fixed on `feat/r10d3d-native-selection-export` at `1e940f149`, pending merge)
- **Where:** `MAD/Source/MADocument.m` `MADocumentRowSemanticsSnapshot` includes `MADExecutionDefinitionSnapshot.digest` (change `a6001d850`); `MAD/Source/MADExecutionDefinition.m` classic `MADEDAAppendQueryProjection` includes the compiler's layout-driven active-field projection.
- **Evidence:** On iOS Simulator 27.3 with Xcode MCP, `MADOrdinaryReportTests/testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification` failed at lines 1063 (`isCurrentResultStaleForQueryChange` false expected, actual true), 1067 (`isDesignPreviewMode` true expected), 1068 (`resultVerified` true expected), 1075 (`MADocumentErrorResultIncomplete` code 8 expected, actual code 4 stale), 1093 (missing-field placeholders 2 expected, actual 0), 1120 (`canDesignPreviewCurrentResult` true expected), 1121/1144 (design preview true expected) and 1156 (projected placeholder expected); `testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview` failed at line 1570 (`isDesignPreviewMode` true expected). Summary/logs: private `platforms/xcode-mcp/ios-MADOrdinaryReportTests-candidate-summary.txt` and `verification/candidate/` logs. After `1e940f149`, the complete `MADDesignerUnitTests` target passes 179 tests (164 passed, 15 skipped, 0 failed; includes the new D3D test) on iOS Simulator, and `MADDocumentTests`/`MADVerifiedResultTests` pass on iOS and native macOS; all existing assertions are preserved.
- **Reproducer:** Open the `MADOrdinaryReportTests` fixture, refresh, then add a label bound to an existing query field that is not yet materialized. The added label changes the classic active-field projection, so the execution-definition digest changes; because the row-semantics snapshot included it, the prior result became stale/unverified and preview mode was disabled instead of the UX.3 incomplete-layout design preview. A label bound to an existing materialized field and pure presentation edits remain accepted.
- **Fix (`1e940f149`):** `MADocument` now tracks the row-semantics fingerprint separately from the captured execution-definition digest. The fingerprint governs query-stale and preview eligibility (`canDesignPreviewCurrentResult`/`isDesignPreviewMode`); exact definition identity separately gates `resultVerified`, export verification and legacy same-path restamp. An incomplete layout that only adds unmaterialized fields retains the prior verified rows under the UX.3 design-preview contract, refuses export as `MADocumentErrorResultIncomplete`, and cannot restamp because exact definition compatibility is still required. Field-binding edits that keep the layout complete remain unverified/stale and refuse export.
- **Impact:** The merged D3C definition identity and the merged UX.3 design-preview contract had disagreed for a layout label that references an unmaterialized existing field: the UI lost design preview and reported a query-stale export refusal instead of an incomplete-layout refusal. Existing committed app tests failed and the merged macOS workflow failed.
- **Next decision / missing proof:** Keep the separation and the existing D3C field-binding/UX.3 preview regressions through merge; related: `BUG-084`, `BUG-090`, `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §7.5, `UI-114`.

### BUG-090 — `MADOrdinaryReportTests` fixture omits driver metadata required by the merged execution-definition snapshot
- **Component:** UIKit `MADOrdinaryReportTests` programmatic fixture (`buildItemsReportInDirectory:rowCount:error:`)
- **Status:** Confirmed (observed on merged base `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`; test-only metadata added on `feat/r10d3d-native-selection-export` in `63d6ddbc3`, pending merge)
- **Where:** `MADDesigner/Targets/MADDesignerUnitTests/MADOrdinaryReportTests.m` `buildItemsReportInDirectory:rowCount:error:` (base sets `databaseDriverType` text and credential dbname/host but not `databaseDriverTypeEnum` or credential `driverID`); merged consumer `MAD/Source/MADExecutionDefinition.m` resolves driver quoting from those fields.
- **Evidence:** On base at `02ac` via Xcode MCP, the complete 178-test unit target had **147 passed, 16 failed, 15 skipped**; `testVerifiedResultReopensOfflineWithOriginalTimestampAndNoSource` failed at 486/509/519 (`resultVerified` false then `MADocumentErrorResultStale` code 4), and 15 other `MADOrdinaryReportTests` failed (e.g., layout lines 956/957/965/985/987 and unbound/invalid 1479/1482/1492/1509). `MADExecutionDefinitionSnapshot snapshotForDocument:error:` returns nil with domain `com.everydayapps.mad.execution-definition` code 2 and `MADExecutionDefinitionReason=driver_identifier_unavailable` ("The driver for this document cannot provide deterministic identifier quoting."), discarded by `MADocumentExecutionDefinitionDigest` (`error:NULL`), so the row-semantics snapshot is empty and every result is treated as unverified. Pre-155 base `d6867762b` runs the same 178 tests **163 passed, 0 failed, 15 skipped**, establishing causality from PR #155's mandatory definition capture. Checked-in modern `.mad` samples and the converted legacy London sample carry explicit `credential.driverID` (London: `driverType=Sqlite 3 enum=10 driverID=Sqlite 3`) and capture the definition; no shipping document defect was demonstrated.
- **Reproducer:** Run the complete `MADDesignerUnitTests` target on merged base `02ac` without the fixture metadata addition; the missing credential `driverID`/enum yields `driver_identifier_unavailable`. After setting `databaseDriverTypeEnum = MADDatabaseTypeSqlite3` and `credential.driverID = [MADDatabaseConnection Identifier:MADDatabaseTypeSqlite3]` (and fixing `BUG-089`), the same complete target passes 179 tests (164 passed, 15 skipped, 0 failed). The shared engine regression `MADExecutionDefinitionTestBody` now asserts the missing-metadata refusal reason and the identical restored digest; `MADDocumentTests testLegacyLondonDriverMetadataCapturesExecutionDefinition` asserts legacy London captures a 64-character digest.
- **Impact:** The merged iOS unit target could not exercise real verified result, save, or export paths; failures were masked as unrelated fixture errors and the merged macOS workflow failed. No shipping binary defect is implied for complete persisted documents; missing driver metadata remains refused as unavailable evidence, not treated as a SQLite fallback.
- **Next decision / missing proof:** Keep the fixture metadata fix and explicit refusal regression; the pre-existing actual connection resolver behavior for missing/unknown `credential.driverID` is recorded separately in `BUG-093`. Related: `BUG-089`, `BUG-093`.

### BUG-091 — `MADMacDocument -exportToURL:format:error:` validated the selected query but invoked the query-less exporter, writing root rows for a selected leaf
- **Component:** macOS AppKit `MADMacDocument` document-level export helper
- **Status:** Confirmed (reproduced on merged base `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`; fixed on `feat/r10d3d-native-selection-export`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` `-exportToURL:format:error:` (base lines 2933–2971): it calls `resultForQuery:self.selectedQuery` and `isReviewedResult:currentForQuery:` but then calls `[exporter exportDocument:_headlessDocument toURL:url options:... error:error]` without the selected query.
- **Evidence:** Baseline macOS smoke probe inserted into `MADSmokeReviewedExportIdentitySuite` on unmodified production code (`verification/baseline/mac-smoke-probe.log`, line 34470): for a composed fixture with root 5 rows and selected `payments` leaf 4 rows, root control returned `rootOK=1 rootNonEmpty=6 rootHeader=invoice_id,invoice_amount,payment_amount rootFirst=1,1001,2001`; selecting the leaf returned `leafOK=1 leafNonEmpty=6 leafHeader=invoice_id,invoice_amount,payment_amount leafFirst=1,1001,2001` — the root rows/header instead of the leaf.
- **Reproducer:** Build the composed fixture at base, refresh, set `composed.selectedQuery = paymentsQuery`, and call `[composed exportToURL:... format:@"csv" ...]`; inspect the CSV header and row count. The shipping macOS Viewer save-panel path uses `exportQuery:`/`finishReviewedExportForDocument:` and passes the selected query, so this was documented as reachable through tests/payroll tools rather than demonstrated as a shipping Viewer failure; the helper now passes the selected query and refuses non-root selections for root-only exporters (new code 33 error).
- **Impact:** Any direct caller of the public document helper (tests, external automation, payroll check tool) could silently export root rows when a leaf node was selected; the new verified path also refuses to fall back to the root.
- **Next decision / missing proof:** Keep the `exportToURL` query propagation and root-only non-root refusal regression in `Mac/Tests/MADMacSmokeTest.m`; no shipping activation change beyond the ordinary helper fix is requested. Related: `BUG-092`, `Mac/Tests/MADMacSmokeTest.m`.

### BUG-092 — Node-scoped ordinary export dropped declared decimal scale in `MADReportExportSource`
- **Component:** Shared report data export source (`MADReportExportSource +sourceWithDocument:query:error:`)
- **Status:** Confirmed (observed during R1.0D3D candidate fixture export before the fix; fixed on `feat/r10d3d-native-selection-export`, pending merge)
- **Where:** `MAD/Source/MADReportExportSource.m` `+sourceWithDocument:query:error:` built alias-keyed fields without consulting the declared schema field for the selected query's published columns.
- **Evidence:** On the composed fixture with `amount TEXT MAD_DECIMAL(12,2)` and declared schema scale 2, the leaf node CSV emitted `100` where the declared schema and verified export source produce `100.00`; after mapping published column identifiers to declared schema fields the leaf CSV matches the independent oracle exactly (`Mac/Tests/MADMacSmokeTest.m` verified and ordinary v1/v2 node export checks).
- **Reproducer:** Export the `invoices`/`rates` leaf node through `MADReportExportSource sourceWithDocument:query:error:` for a document declaring `Decimal(12,2)` and compare the decimal cell text with the declared schema scale / verified export source. Root exports were unaffected; leaf/node-scoped ordinary export (including Viewer node export) used the unpatched mapping.
- **Impact:** Node-scoped ordinary data exports could lose declared decimal scale/precision formatting while verified exports and declared schema required two fractional digits; this could make ordinary node CSV/JSON/text disagree with verified output and schema semantics.
- **Next decision / missing proof:** Keep the declared schema-field identifier lookup in the shared export source and its ordinary/verified parity smoke checks; no format or public contract change. Related: `BUG-091`.

### BUG-093 — Actual credential connection resolver silently defaults missing or unrecognized driverID to SQLite
- **Component:** Rptq credential connection resolution (`RptqDatabaseCredentals (MADDatabaseConnection) -databaseType`) versus classic execution-definition driver resolution
- **Status:** Confirmed (observed during R1.0D3D CI investigation on merged base `02ac9a19b`; pre-existing, not changed in D3D)
- **Where:** `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m` `-databaseType` checks known credential `driverID` strings and falls through to `MADDatabaseTypeSqlite3` for nil/unknown values; `MAD/Source/MADExecutionDefinition.m` `MADEDAEffectiveDriverTypeForDatabase` uses recognized `credential.driverID` else `databaseDriverTypeEnum` and refuses `driver_identifier_unavailable` when neither identifies a driver.
- **Evidence:** In the merged CI fixture (textual `databaseDriverType = "Sqlite 3"`, credential `driverID = nil`, enum `0`), `mad` refresh succeeded through `MADDatabaseConnection newDatabaseConnection:document:documentURL:` because the resolver defaulted to SQLite, while `MADExecutionDefinitionSnapshot snapshotForDocument:error:` returned `driver_identifier_unavailable` (domain `com.everydayapps.mad.execution-definition`, code 2); `MADDocument` therefore reported `resultVerified = NO` after a successful SQLite refresh. The synthetic fixture was corrected to declare explicit metadata and no SQLite fallback was added to definition validation (`BUG-090`).
- **Reproducer:** Construct or mutate a classic document credential with no `driverID`/numeric enum and a SQLite source, then refresh (`MADHeadlessDocument`/UIKit `MADocument`): actual connection construction opens SQLite, while the execution-definition snapshot refuses. For a non-SQLite textual type with missing driverID, the actual resolver would likewise attempt SQLite; no shipping document with that shape was found in the checked-in modern or legacy samples.
- **Impact:** Malformed or legacy documents missing explicit credential driver metadata can be refreshed as SQLite even though verified-definition identity refuses them; inconsistent resolver/definition semantics could confuse users and future native verified consumption. This is an existing unrestricted SQLite fallback, not introduced by D3D.
- **Next decision / missing proof:** Decide the compatibility/refusal policy for missing or unknown credential driver metadata across actual connection resolution and execution-definition projection together (for example staged legacy upgrade with explicit driver choice, or fail-closed refusal at both boundaries); do not add an unrestricted SQLite fallback to definition validation. Related: `BUG-084`, `BUG-090`, `DESIGN-014`.

### BUG-094 — Native macOS reviewed export did not bind the exported result to the reviewed identity captured at panel open
- **Component:** macOS AppKit reviewed export path (`MADMacDocument`, `MADMacViewerViewController`)
- **Status:** Confirmed (reproduced on reviewed PR #156 head `0acbf7295c7cd4561e8a51023ed9888f0c73dec3` with test-only provisioning; fixed on `feat/r10d3d-native-selection-export` at `fe239b5ac` with follow-ups `4dd9f1833` and `baa894b58` (second review correction), pending merge)
- **Where:** `Mac/Source/MADMacViewerViewController.m` `presentExportPanel`, `performReviewedExportForDocument`, `finishReviewedExportForDocument`, `reviewedExportRefusalForDocument`; `Mac/Source/MADMacDocument.m` `isReviewedResult:currentForQuery:`, `resolveVerifiedDeliveryIfProvisionedWithError:`, `verifyVerifiedQuery:`, `exportVerifiedQuery:consumeView:cancellation:error:`.
- **Evidence:** Red probes on `0acbf7295` (raw patch and summary in correction evidence `repro-probes-reviewed-0acbf7295.patch` and `repro-probes-reviewed-0acbf7295-summary.txt`): `PROBE1` captured ordinary result A (`100.00`) at panel open, then provisioned verified publication B and attached the provider before acceptance; the export succeeded and wrote exact B bytes (`777.00`), not A. `PROBE2` captured nil ordinary results before attaching a provider; acceptance resolved the provider at completion and exported B (`providerCalls=1`). `PROBE5` detached the viewer during in-flight verification; the late completion still wrote its destination. The pre-existing decoy test recaptured the result/paper at call time and passed ordinary A as reviewed while expecting verified B, so it proved provider preference but not review identity. **Second review correction (reviewed head `9b2e962c8`):** temporary probes on `9b2e962c8` (retained in `correction-2/raw/probes-reviewed-9b2e962c8.patch`) reproduced ordinary A actually displayed (`viewerDisplayIdentity=1 selectedIsRoot=1 displayRow1.id=1 displayRow1.invoice_amount=100 oracleA=1`) while a valid verified B was provisioned/attached before panel open; real readiness stayed nil (`providerCalls=1`), capture inferred verified B (`reviewKind=1 ordinaryResultNil=1`), and capture completion, document helper and Viewer direct export all wrote B (`777.00`) over a sentinel and to absent destinations. No operation selected B independently of provider availability. Fixed at `baa894b58`: `MADMacDocument -selectVerifiedResultForReviewForQuery:owner:publicationId:generation:error:` is the only selection operation; it resolves the delivery, validates the requested publication/generation entry through the shared engine `metadataViewForQueryIdentifier:error:` and binds live owner/query/delivery/handle/provider/publication/generation. A single authoritative `readReviewedSelectionForQuery:` decision is used by capture, readiness, `isResultCurrentForQuery:`, document helper, Viewer direct export and legacy verification; a provisioned verified result with no deliberate selection refuses `reviewed_selection_missing` (never ordinary fallback, never B), while ordinary A before provider resolution still refuses `selection_kind_changed` (`providerCalls=0`). Fixed smoke proves ordinary A display/row/oracle preserved with sentinel and absent outputs untouched on readiness/capture/document-helper/Viewer-direct (`reviewed_selection_missing`) and legacy completion (`selection_kind_changed`); wrong publication/generation/selected-owner refusals (`publication_changed`/`generation_changed`/`owner_changed`); provider-only verified selection without selection refuses `reviewed_selection_missing`; explicit verified-only selection and explicit B selection with ordinary A still cached export exact B offline, including direct helper and Viewer paths; selection never established by provider attach/resolve alone.
- **Reproducer:** On reviewed head, open a composed document with refreshed ordinary A, capture the panel values, provision a synthetic receipt-v3 B (documented test-only) and attach the provider, then accept; or capture nil ordinary results, attach provider at completion, and accept; or detach the viewer during the `row_open_before_hash` barrier. Fixed verification: `Mac/Tests/MADMacSmokeTest.m` captures with `captureReviewedExportWithError:` at panel open and requires agreement at acceptance, on return from async verification and immediately before replacement; ordinary A before B refuses `selection_kind_changed` with `providerCalls=0`; explicit verified B review exports exact B offline with `ordinaryResult=nil`; verified A with distinct same-shape B current exports exact pinned A; fresh B review exports exact B; detached/foreign/replaced reviews refuse `document_changed`.
- **Impact:** A user who reviewed one result (ordinary A or an unavailable/nil state) could receive a different verified publication B or a late output for a detached review; the exported bytes were not bound to the actual reviewed identity, contradicting the core result-integrity guarantee.
- **Next decision / missing proof:** Keep the reviewed-identity capture/validation and split decoy/refusal smoke proofs; public v3 activation, native presentation and provider policy remain owner decisions under `DESIGN-014`/`DESIGN-016`/`DESIGN-017`. Related: `BUG-095`, `BUG-096`, `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §7.6.

### BUG-095 — Existing macOS verified delivery bypassed D3C session-source compatibility after binding
- **Component:** Shared macOS verified delivery context binding (`MADMacDocument` verified delivery resolution, use and commit validation)
- **Status:** Confirmed (reproduced on reviewed PR #156 head `0acbf7295c7cd4561e8a51023ed9888f0c73dec3`; fixed on `feat/r10d3d-native-selection-export` at `fe239b5ac` with follow-ups `4dd9f1833` and `baa894b58` (second review correction), pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` `resolveVerifiedDeliveryIfProvisionedWithError:` (existing-delivery early return), `isVerifiedSelectionCurrentForQuery:`, `exportVerifiedQuery:` final validation; new `verifiedSourceContextRefusalForCapturedSnapshot:` and reviewed-export validation.
- **Evidence:** Red probes on `0acbf7295` (`repro-probes-reviewed-0acbf7295-summary.txt`): `PROBE3-EARLY` installed a session SQLite connection override through `MADHeadlessDocument -setSessionConnection:forQueryIdentifier:` after the delivery was bound, with document bytes and parameters unchanged, and the verified export still succeeded and overwrote a sentinel; `PROBE3-LATE` installed the override at the `mac_verified_export_before_final_validation` interlock and the export still committed. After the fix, both cases refuse with exact `MADMacReviewedExportReason=session_source_override_evidence_unavailable` from `MADExecutionCompatibility evaluateCapturedSourceContext:currentSourceContext:`, preserve sentinel bytes and absent outputs, leave the destination unchanged, create no staging, and keep measured provider calls at 1; removing the override restores export and a newly opened clean control exports exact A.
- **Reproducer:** Provision a test-only verified delivery, capture a review, install `MADDatabaseConnectionSqlite3` through the real headless session API at query identifier 0, then accept (or install it at the late interlock during export). Fixed code checks the stored `MADExecutionSourceContextSnapshot` against the current snapshot at bind, use and commit without provider resolution, credential lookup or ordinary fallback.
- **Impact:** An effective session endpoint override that cannot be represented by stored source configuration could allow a verified export whose context is unverifiable; the refusal must happen before output replacement rather than relying on stored-definition bytes being unchanged.
- **Next decision / missing proof:** Keep the D3C compatibility checks at use and commit with no new source-identity policy; database-read and credential-lookup calls were not separately instrumented (provider calls were measured; offline fixtures are local SQLite with no live credentials). Related: `BUG-088`, `BUG-094`, `DESIGN-014`.

### BUG-096 — Cancelling an in-flight verified content verification did not stop the scan; open-time cancellation would invalidate the handle
- **Component:** Shared engine verified-result observation cancellation (`MADVerifiedResult`) and macOS Viewer verification token path
- **Status:** Confirmed (reproduced on reviewed PR #156 head `0acbf7295c7cd4561e8a51023ed9888f0c73dec3`; fixed on `feat/r10d3d-native-selection-export` at `517b7ffcd`, `fe239b5ac` and `baa894b58` for the repeated-hash warm path, pending merge)
- **Where:** `MAD/Source/MADVerifiedResult.m` `observeOperation:queryIdentifiers:freshContent:error:`, `loadVerifiedTableForEntryState:...`, `verifyEntryState:fresh:operationCancellation:error:`; previously `Mac/Source/MADMacDocument.m` `verifyVerifiedQuery:completion:` did not install an operation-scoped token, and the open-time `_cancellation` callback calls `markHandleCancelledWithError:` which invalidates the handle.
- **Evidence:** Red probe `PROBE4` on `0acbf7295` installed a deterministic `row_open_before_hash` barrier, cancelled the Viewer's `MADReportExportCancellation` token while the fresh scan was between bounded reads, and recorded `hashedAfterCancel=1` and the row bytes counted as verified despite cancellation; the exporter refused later but the scan had completed. Fixed smoke test `verified export: cancelling an in-flight fresh verification stops the scan without invalidating the handle` records `scanStopped=1`, `rowBytes=0->0`, `handleInvalidated=0`, sentinel preserved, absent output, exact cancellation reason, and a later exact-A retry on the same handle; shared `testVerifiedObservationOperationScopedCancellation` passes on Apple/Linux/Windows (23 tests, 1,486 checks before the second correction). **Second review correction (reviewed head `9b2e962c8`):** a warm-path probe cancelled the operation token at deterministic `row_rehash_before_hash` on an already-open handle; the warm rehash ignored it and completed the whole row hash (`warmView=1 cancelled=0 mayConsume=1 rowBytesHashedDuring=16384`; observed on descriptor and private snapshot runs). Fixed at `baa894b58`: `verifyEntryState` threads `operationCancellation` into `revalidateEntryStateLocked`/`revalidateEntryState` for warm repeated hashes, combines handle and operation cancellation, and only invalidates the handle when the open-time callback requested cancellation; `loadVerifiedTableForEntryState` and non-fresh observation skip `recordStructuralObservation`/`recordStructureFailureForState` for operation-only cancellation so prior valid state and handle epoch are preserved. New shared `testVerifiedObservationWarmRehashOperationScopedCancellation` uses a >2 MiB multi-chunk fixture and cancels at the second bounded chunk boundary (`beforeHash=1 chunkPolls=2`, cancelled without rows, no completed bytes counted, prior observation remains valid, sibling entry usable, full fresh retry succeeds) on descriptor and private snapshot; native smoke repeats it with a 3,579,904-byte row file (descriptor `rowBytes=6316032->6316032`, private snapshot `12632064->12632064`, `stoppedBeforeChunk=2`, retry exact bytes, sentinel/staging/teardown clean); test-only follow-up `8f2ffca` adds a second warm cancellation per adapter targeting an absent destination (`absentOutput=0`, sentinel/staging clean, prior observation valid). Shared tests are now 24 tests / 1,515 checks on Apple/Linux Debug and ASan.
- **Reproducer:** Run a metadata-only verified handle through `consumeViewForQueryIdentifier:freshContent:YES` on the queue while pushing an uncancelled `MADReportExportCancellation`; cancel the token at the `row_open_before_hash` interlock. The fixed observation polls the thread-local token between bounded reads, returns a cancelled view without marking the handle invalidated or the entry damaged, and allows retry.
- **Impact:** Cancellation of an in-flight verification wasted the full scan and delayed cancellation/refresh responsiveness; using the handle's open-time callback to stop it would permanently invalidate the delivery and break unrelated operations or retries. Operation-scoped cancellation now stops the scan (measured native cancel latency 1.4–2.5 ms on the 3,500-row fixture) while the open-time callback keeps its invalidating contract.
- **Next decision / missing proof:** Keep the operation-scoped token semantics and shared regression; main-thread streaming exporter/writer work remains synchronous on the main thread as recorded in the correction review; no architectural blocker was found. Related: `BUG-094`, `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §6.6/§7.6.

### BUG-101 — Serve and direct data exports silently succeed empty before any successful execution
- **Component:** Shared export eligibility (`MADReportExportSource`, data and rendered exporters), `serve export`, CLI direct result export
- **Status:** Confirmed (reproduced on merged master `db55984a4` on 2026-12-30; fixed on branch `fix/export-correctness-contract` at `b647e3941d56ee6471828458cbecb48577699fed`, pending merge)
- **Where:** `MAD/Source/MADReportExportSource.m` (`+sourceWithDocument:error:`, `+composedSourceWithDocument:error:`, `-rowReaderFromRow:limit:error:`), `MAD/Source/MADReportExporterCSV.m`, `TSV.m`, `Text.m`, `JSON.m`, `JSONReport.m`, `MAD/Source/MADReportPageBuilder.m` (`+prepareDocumentForRender:error:`), `CLI/Source/MADCLIServe.m` (`MADCLIServeExport`), `CLI/Source/Commands/MADCLIReportCommands.m`, `Windows/Client/Mad.Client/MadEngineClient.cs`
- **Evidence:** On baseline `db55984a4` a freshly authored never-refreshed document answered `serve export` success with zero rows for `csv` (147 bytes), `json` (1094), `text` (145) and `tsv` (146); the CSV was byte-identical to a genuine zero-row refreshed execution and a path export replaced an existing sentinel destination. `html`, `html-flow` and `json-report` refused with `MADReportRenderErrorRowReadFailed` and the incidental reason `File does not exist.`; `mad export --cached` and `mad result` refused `E_NO_RESULT`/`not_refreshed`, so surfaces disagreed. Root cause: `+sourceWithDocument:error:` (and the composed root variant) fell back to `document.dataTable` when `currentResult == nil`; a clean first-use document's table has no columns, yet the source derived `columnKeys` from `mainQuery.fieldKeys` and `-rowReaderFromRow:limit:error:` returned nil with no error when the table lacked columns, so exporters emitted an empty success. Rendered exports failed only when the empty table's absent row file surfaced a row-read error. Confirmed controls: populated and successful zero-row results export identically before and after the fix; synthetic in-memory tables with established columns remain eligible; `describe`, `layout-model` and `serve node-result` first-use probes work; legacy stable-map caches (modern metadata stripped, populated and zero-row) and session-only preview results export; the verified delivery source path is unchanged.
- **Fix (b647e3941d56ee6471828458cbecb48577699fed, branch, unmerged):** `MADReportExportSource` now requires positive evidence of an eligible execution result (`currentResult`, the selected node's retained result, or an established-schema in-memory result table; a known-damaged `publicationLoadStateInvalid` returns the preserved `publicationLoadError`). Every registered data exporter validates before creating its source, and rendered exports validate in `MADReportPageBuilder +prepareDocumentForRender:error:` (an explicit export pin is positive evidence). Refusals carry the stable `MADReportExportReasonErrorKey` tokens (`not_refreshed`, `node_not_refreshed`, `node_unsupported`), error code `MADReportExportErrorNoEligibleResult` (9), and the existing localized message `This report has no result to export. Refresh the report, then export the result you review.`; `serve export` emits the structured `reason` member (code 5) and `MadEngineException.Reason` exposes it. `json-report` on a non-root node keeps `node_unsupported` before missing-result checks. Refusals and direct cache-only exports never refresh implicitly, open a source, request credentials or replace a destination.
- **Test:** `Linux/Tests/MADReportExporterTests.m` and `Windows/Engine/Tests/MADReportExporterTests.m` `testExportEligibilityContract`; `MAD/MADTests/MADReportExporterTests.m` `testExportEligibilityRefusesCleanFirstUseAndExportsZeroAndPopulatedResults`; `CLI/Tests/run-export-eligibility-tests.py` (254 checks: all formats before/after refresh, exact modes, sentinel preservation, staging cleanup, source-access trace with explicit Refresh positive control, composition root/child, session preview, legacy cache, damaged publication, unsupported combinations); Windows `CompositionNodeReportsTests` (`AStandardReportWithALayout_KeepsItsDocumentLayout`, `JsonReport_IsUnavailableForASource_AndAvailableForAStandardReport`, `ZeroRowReport_ExportsNormally_UnlikeACleanFirstUse`, `ExportBeforeRefresh_DoesNotOpenTheSource_AndRefreshIsThePositiveControl`) and `MadEngineClientTests.ResponseParse_ReadsOptionalErrorReason_AndCarriesItOnTheException`.
- **Impact:** `serve`/automation consumers could not distinguish a never-executed report from a genuine zero-row result, and a direct file export could replace an existing destination with an empty "successful" file; rendered formats reported an incidental missing-file error instead of actionable Refresh guidance. Healthy populated/zero-row exports, reviewed generations, legacy caches, session previews and verified delivery are preserved.
- **Next decision / missing proof:** Pending merge. After merge move this entry with its commit and test evidence to `BUGS_FIXED.md`; the Windows CI engine pin is refreshed in the same PR to a tested CI-only prerelease (`ci-windows-engine-758ad693`) built from the branch source commit `758ad6930dd33c25408b84cbfa18ffc8ce685d0c`.

### BUG-102 — Fresh Windows profiles cannot publish results because the GNUstep cache root is not created
- **Component:** Windows private result storage anchor preparation (`MADPrivateStorage`, `MADURLFactory` cache root)
- **Status:** Confirmed (reproduced on clean Windows builds at `b647e394` and by hosted Windows verification run `52856075691`; fixed on branch `fix/export-correctness-contract` at `7ce8b8599ac6aef75cf5284cdb9bf45e330012d4` (short-path follow-up `758ad6930dd33c25408b84cbfa18ffc8ce685d0c`), pending merge)
- **Where:** `MADFoundation/Source/MADPrivateStorage.m` `MADWinResolveParent` / `MADWinPrepareAnchorDirectory` (Windows counterpart of `MADPosixOpenAnchor`); `MADURLFactory +newURLForLocalCacheDirectoryNamed:`
- **Evidence:** With a fresh Windows profile (no `~/GNUstep/Library/Caches`, as on a hosted runner or new user account), `mad refresh` fails before execution with exit 4 `E_SOURCE` `"The MAD result cache directory could not be created privately."` (`MADPrivateStorageErrorDomain` code 8, underlying Win32 error 3) for `C:/Users/<user>/GNUstep/Library/Caches/<hash>`. The hosted Windows run on PR #163 failed the client suite 40/43 (`CompositionRefresh_AcceptsPerSourceCredentials_AndNamesAFailingSource`, `ExportPdf_WritesAPdfFile`, `LondonFixture_OpenDescribeRefreshExport_Completes`) and numerous app refresh/export tests with the same cache-root error; a disposable-profile probe on the Windows workstation reproduced the identical failure after temporarily moving the existing cache root aside, while a pre-created empty root succeeded. POSIX storage already creates a missing per-user root privately (`MADPosixOpenAnchor`); Windows did not, and local workstation tests passed only because an older build had already created the directory.
- **Reproducer:** On Windows, remove or move aside `~/GNUstep/Library/Caches` (or use a fresh profile) and run `mad refresh` on a copy of a report; the old engine fails with `MADPrivateStorageErrorDomain` code 8 / Win32 error 3. Fixed code creates only missing anchor-chain components with the private security descriptor, verifies final path and owner-private state, validates an existing anchor's owner/final path without modifying it, and leaves an existing cache root unchanged. A disposable-profile probe with the rebuilt engine then exercises `mad refresh` and succeeds; hosted Windows verification against the rebuilt CI asset exercises the same fresh-runner condition across both .NET suites.
- **Impact:** Any new Windows user profile (including GitHub-hosted runners) could not refresh or publish results at all, breaking app refresh, viewer, recovery publication and CLI export against the hardened private-storage engine. Existing workstations were masked by a cache root left by earlier builds.
- **Next decision / missing proof:** Pending merge. Keep the Windows fresh-profile check in hosted Windows verification and the disposable-profile probe evidence; add a destructive-on-user-profile unit test only if the cache root becomes a test-injectable anchor under a test hook. The hosted verification of the first fix also exposed a separate 8.3 short-path mismatch in the same Windows path check, recorded and fixed as `BUG-103` at `758ad6930dd33c25408b84cbfa18ffc8ce685d0c`. Related: `BUG-083`, `BUG-101`, `BUG-103`.

### BUG-103 — Windows private-storage final-path check rejects 8.3 short path spellings
- **Component:** Windows private result storage path comparison (`MADPrivateStorage`)
- **Status:** Confirmed (reproduced by hosted Windows verification run `52870650708` after the `BUG-102` fix and by a local short-path TEMP probe; fixed on branch `fix/export-correctness-contract` at `758ad6930dd33c25408b84cbfa18ffc8ce685d0c`, pending merge)
- **Where:** `MADFoundation/Source/MADPrivateStorage.m` `MADWinHandleFinalPathMatches` (new `MADWinLongComparablePath` using `GetLongPathNameW`)
- **Evidence:** Hosted Windows run `52870650708` on the `7ce8b8599` engine failed client 41/43 (`CompositionRefresh_AcceptsPerSourceCredentials_AndNamesAFailingSource`, `ExportPdf_WritesAPdfFile`) and app 376/408 after the missing-root fix; failures were all operations using `NSTemporaryDirectory()`-based private storage (renderer scratch, session cache, MADQL workspace) and reported `"The result cache path resolves through a symbolic link, junction or reparse point; it was refused without following or modifying its target."` Setting the workstation `TEMP`/`TMP` to the 8.3 short path (`C:\dev\LONGTE~1`) reproduced the exact render failure on the `7ce8b8599` engine (`mad export --cached --format html` exit 5, `[error] Report formatter scratch cache unavailable: The result cache path resolves through a symbolic link…`), while refresh under the long cache root succeeded. Root cause: `GetFinalPathNameByHandleW` returns the long path, while the expected path came from GNUstep's `NSTemporaryDirectory()`, which preserved the 8.3 short spelling on the hosted runner; comparison failed even though the path was not a reparse point. The fixed engine succeeded (refresh exit 0, HTML export exit 0) with the same short TEMP path, and the missing cache-root probe still passes.
- **Reproducer:** Set `TEMP`/`TMP` to the 8.3 short name of a directory (or use a profile/volume exposing a short path component) and run a render/export or composed document using `NSTemporaryDirectory()` private storage. Visit attributes/owner checks on components still run; the fixed comparison converts only the expected path spelling with `GetLongPathNameW` before comparing, while handle final-path and reparse-point checks remain in force. The local short-path probe is retained privately in `after/cachefix2/` and hosted Windows verification exercises the fresh runner path spelling.
- **Impact:** Windows profiles, temp directories, or scripted environments using 8.3 short path components failed to render reports, create session caches, or create MADQL temporary workspaces, with an error incorrectly blaming a symbolic link/reparse point. Long-path environments were unaffected.
- **Next decision / missing proof:** Pending merge. Keep the short-path probe and hosted Windows verification; broaden the fixture to other short-path components only if a test-injectable private-storage path is added. Related: `BUG-083`, `BUG-102`, `BUG-101`.

### BUG-040 — Normal text rendering collapses absent fields with SQL NULL and empty text
- **Component:** MAD report element text rendering / design-preview value resolution
- **Status:** Quirk (characterized behavior; design-preview distinction merged in PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`)
- **Rationale:** Existing documents and tests rely on normal rendering leaving an absent field blank; changing final rendering to an error is a product decision recorded for owner review under `DESIGN-010`, while design preview safely distinguishes absence only when row semantics are proven unchanged.
- **Where:** `MAD/Source/MADValueProvider.h`, `MAD/Source/MADDocumentObjectDataReference.m` (`MADResolveRowValue`), `MAD/Source/MADPrintPageElement.m` (`MADPrintPageElementResolveText`), `MADPrintPageRendererDataSource.h` (`isDesignPreviewMode` optional hook), `MADDocumentObjectDataReferenceLabelDynamic`.
- **Evidence:** Characterization tests show dynamic text renders SQL NULL (`NSNull`), empty string and an absent row/key all as empty text with no error in normal mode; read failures produce a structured `MADReportRenderErrorDomain` error. Image elements distinguish absent (`MADFieldImageErrorValueAbsent`), NULL (blank) and zero-length bytes (intentional blank placeholder); barcode slots suppress NULL, refuse absent keys (`MADBarcodePayloadErrorMissingField`) and refuse empty payloads. The existing normal-mode blank behavior is pinned by `MADPrintPageElementTests testDynamicLabelWithoutRowDataFallsBackToEmptyString`, `testDynamicLabelWithNilValueUsesTheEmptyString`, and the new characterization test `testDynamicLabelDistinguishesNullEmptyAbsentFailureAndPreviewPlaceholder`; the latter also proves design preview shows a localized placeholder for an absent field while NULL/empty remain blank and read failures remain errors.
- **Impact:** In normal final rendering a missing field can look identical to a NULL/blank value; users must rely on design preview to see the difference. Changing normal rendering to fail would alter existing documents/tests and requires an explicit product decision.
- **Next decision / missing proof:** Owner decides whether final print/export should refuse absent fields (as images/barcodes do) or retain the characterized blank behavior for values in normal mode; the corrective pass now refuses a layout that references an existing query field absent from the materialized result (`MADocumentErrorResultIncomplete`, see `BUG-043`) and renders placeholders only in design preview, while SQL NULL, empty text, zero, empty sections and zero-row results remain legitimate values. Review on `feat/ios-ux3-ordinary-report` branch before merge (commits `b791f424c`, `5b5d0a20e`, `3dfac0b3a`, `8177ecc2f`).

* BUG-041 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-042 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-043 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-044 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

* BUG-045 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD (framework)).

### BUG-028 — MAD result cache and rendering lose temporal type, precision and zone semantics
- **Component:** MADAPI cache binding, MADSqlite3 native cache column types, MAD report value formatting/presentation
- **Status:** Confirmed (fixture/live research 2026-12-18; open; no production type change)
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m` (:146-250, 597-626), `MADSqlite3/Source/MADDatabaseSqlite3.m` (`sqlite3NativeType:` :2604-2614, `bindStatement:` :1130-1138), `MAD/Source/rptq/RptqDocumentElement+Extras.m` (:881-936), `MAD/MADTests/MADTestReportFormatter.m:682-725`, `MAD/MADTests/MADDocumentTests.m:140`.
- **Reproducer:** A temporal-typed MADQL fixture was run through `mad run`/`result`/`export` and inspected in the cache and HTML. `MADDataTypeDate`/`Time`/`DateTime`/`TimeStamp` map cache columns to TEXT affinity, but binding converts values to an epoch `NSNumber` double (`sqlite3_bind_double`), which SQLite stores as decimal text such as `"1710028800.0"`; reopened result/CSV/JSON expose epoch text. Rendering applies a fixed `NSDateFormatterShortStyle` in the process-local time zone (ignoring report/`--time-zone` settings), shifts `Time` through the host zone, renders `MADDataTypeTimeStamp` with the date-only formatter and truncates fractional epoch values with `longLongValue`. UX.2B live probes reproduced MySQL/PostgreSQL rendered times differing from provider values and confirmed same-instant offsets collapse to one epoch text.
- **Impact:** Typed temporal values, comparisons, grouping, sorting and projections across providers/caches/compositions do not preserve the source logical kind, precision or zone; display/locale changes alone cannot recover discarded source values. Changing formatting strings must never be used as a substitute for typed values.
- **Next decision / missing proof:** Owner decides the versioned logical temporal/cache contract and migration policy in `DESIGN-008`; no temporal conversion or cache migration is allowed in UX.2A. Immediate safe refusal and display-zone fixes can be scoped as follow-up work. Related: `BUG-024`, `DESIGN-003`, `DESIGN-008`.
- **Evidence:** UX.2B private research `TYPE-MATRIX.md` / `TEMPORAL-DESIGN.md` and reproducible probes (`typed-run`, `temporal-out`, live provider comparisons) at base `50e39ca39`; source anchors above. No committed type-contract tests in UX.2A. Stage 3E.3A base `6002a15e1` re-characterization: persisted typed literals render in UTC vs host `TZ=America/New_York` (`3/10/24`→`3/9/24`, `3:04 AM`→`10:04 PM`, `11/3/24`→`11/2/24`), `--time-zone UTC` accepted but ignored by renderer, non-UTC refused (`E_USAGE`), CSV host-zone independent; live MySQL TIME `-01:30:00.500000`→`01:30:00`, `838:59:58.123456`→`22:59:58`, DATETIME fraction dropped, TIMESTAMP(6) returned NULL, SQL Server `datetimeoffset` converted to wall-clock+`Z` (wrong instant), `datetime2` fraction dropped, PG microsecond/offset text preserved; see `REPORT.md` §3 and `out-live/live-results.json`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-014 — Apple print path swallows report render errors (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-017 — Incremental store writes omit a cleared to-one relationship (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-051 — Revision-5 MADQL document schema writes exact Decimal fields as Number and renderer/aggregates lose final digits (fixed on PR head `23e93f1ad`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-052 — Report JSON and serve node-result lose exact decimals/64-bit integers and crash on binary values (fixed on PR head `a48d1da2e`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-053 — Group-scoped aggregate and group-key lookups use SQLite binary equality instead of the report group collation (fixed on PR head `8213a0601`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))



*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-006 — SIGINT during a Cairo PDF export leaves a `.mad-pdf-*.part` staging file (fixed in merged PR #121; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-009 — Concurrent cached exports of the same document crash or fail intermittently (fixed in merged PR #121; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

- `+[MADDatabaseConnection newDatabaseConnection:documentURL:]` recursed until the stack ended for every non-SQLite driver
- `MADStore` opened and migrated a newer store revision, and the container reader ignored the header's version words
- The Apple print page walk's node substitution is inside a block comment
- `MADAlignment`'s coder read decoded bytes without checking the pointer or length
- BUG-001 — Cairo PDF image drawing scales image pixels by the frame size instead of contain-fit (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-002 — Apple byte-consuming exports omit static images because `renderedImageData` returns nil (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-003 — Malformed present static-image bytes silently degrade instead of failing explicitly (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

### The document thumbnail uses the deprecated QuickLook file-attribute keys
- **Status:** Open -- kept deliberately, behind a scoped pragma.
- **What:** `MAD/Source/MADocument.m -fileAttributesToWriteToURL:forSaveOperation:error:`
  writes the document's thumbnail with `NSThumbnail1024x1024SizeKey` and
  `NSURLThumbnailDictionaryKey` (`:667`, `:671`), both deprecated in iOS 15 in favour of
  QuickLookThumbnailing.
- **Why it is not changed here:** there is no drop-in replacement.  The modern route is a
  QuickLook thumbnail extension target that renders the icon on demand; deleting this
  code without it would silently drop the custom document icon.  The build warning is
  suppressed locally with a `#pragma clang diagnostic` pair and a pointer to this entry.
- **Where:** `MAD/Source/MADocument.m:661-676`.
- **Follow-up:** decide whether the app wants a thumbnail extension; if not, the code can
  go entirely and the pragma with it.
- **Update (2026-10-17):** the attribute is now populated from the cached thumbnail PNG
  when the old `-thumbnail` property is empty
  (`MADocument.m -fileAttributesToWriteToURL:...`), so the Files-app icon gets the
  report's first page on the next save.  The keys are still deprecated; the QuickLook
  extension remains the follow-up.  Pinned by
  `MADDocumentTests testFileAttributesUseTheCachedThumbnailWhenThePropertyIsNil`
  (commit `8254c7264`).

### PDF exports and thumbnails have no paper margin
- **Status:** Recorded limitation -- not a defect; there is no user-facing margin setting.
- **What:** The geometry the PDF exporters and thumbnails draw into is the paper bounds
  with at most a one-point trim.  `+[MADReportPageBuilder pageTrimBoxForDocument:]` insets
  by 1 pt (`MADReportPageBuilder.m:116-117`), and both PDF paths draw
  `-drawPageAtIndex:inRect:trimBox` (`MADReportExporterPDF.m:264,279`;
  `MADReportExporterPDFCairo.m:831`).  The share-sheet export's `PdfTrimBox` is also 1 pt:
  `PdfBorder()` uses `halfinch()`, which is `72.0 / 72.0`
  (`MADActivityItemProviderPdf.m:42-45`).  The thumbnail factory passes the full paper
  rect (`MADImageThumbnail.m:37-45`).  A page's content therefore reaches the paper edge,
  and a thumbnail has no margin inside the page rectangle.
- **Where margins do exist:** `MADPageOptions.margins` (`MADPageOptions.h:24`) is used by
  pagination (`PrintableHeightForPage`, `MADReportFormatter.m:71`, and
  `machineState.cumulativePageHeight += self.page.margins.top`, `:681`); the formatter
  fills it from a printable rect (`-setMarginUsingPrintableRect:`, `:464`), and UIKit
  printing supplies the printer's own `printableRect` (`MADocument.m:849`).  A
  quarter-inch default exists behind `MADReportFormatterOptionsMargin`
  (`MADReportFormatter.m:142`).  The page builder receives a rect and lays sections out
  from its origin; it does not inset by the formatter's margins.
- **Why record it:** the behaviour is correct for the current design -- the page is the
  paper -- but a user cannot set a margin, and the PDF and thumbnail paths do not use the
  quarter-inch option.  `halfinch()` returning 1 pt is a separate naming question, not a
  regression: the one-point trim is deliberate in the page builder and the exporter.
- **Follow-up:** choose the margin's source (a document setting, or a default), pass the
  inset rect to the renderer, the exporters and the thumbnail factory, and keep pagination
  and drawing in agreement.  The quarter-inch option is a ready default.
- **Test:** none; `MADImageThumbnailTests` pins the current full-paper/1-pt geometry.

### The renderer's page representation keeps only the last page it built
- **Status:** Quirk (inert -- nothing reads it)
- **Where:** `MAD/Source/MADPrintPageRenderer.m:300-301`
  (`-buildPageAtIndex:context:inPageRect:`), `MAD/Source/MADReportTextRepresentation.m`
  (`-removeAllPages`, `-setPage:forPageIndex:`).
- **Behavior:** Every page build clears the renderer's `textRepresentation` and then
  stores the page it just built, so after a full run of page 0 to page N-1 the
  representation holds page N-1 alone -- not every page, which is what a "text
  representation of the report" sounds like.  The call is `removeAllPages` *before*
  the walk, so it is a per-build reset, not a bug in the dictionary.
- **Why it does not bite:** the only reader is `-debugQuickLookObject`
  (`MADPrintPageRenderer.m:351`), which is a debugging view of the last page built;
  nothing else in the tree asks the representation for a page (`-pageIndex:` has no
  caller).  The headers' promise -- "the page is also recorded in -textRepresentation
  either way" -- is true per page.  A caller that wants all pages would get one.
- **Left as is** when the walk moved to `MADReportPageBuilder`
  (2026-10-16): the reset stayed with the renderer, where it was, so the behaviour
  the PDF and thumbnail paths see is unchanged.  If something ever needs the whole
  report's text, the reset belongs after the page loop (or in `-textRepresentation`'s
  owner), not inside `-buildPageAtIndex:`.
- **Test:** none -- there is no caller to characterize.  Recorded so the next reader
  does not mistake the one-page result for a lost page.

### MADMySQLFetch passes an uninitialized value to a function
- **Status:** Open -- documented from the analyzer run.
- **What:** `core.CallAndMessage` reports that the first argument of a function call at
  `MADMySQLFetch+DataTable.m:668` is uninitialized on some paths.
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m:668`.

### The nullability analyzer reports nil crossing nonnull boundaries
- **Status:** Open -- documented from the analyzer run; each site is a crash risk if its
  value is ever nil.
- **What:** `xcodebuild analyze` reports fourteen sites where nil crosses a boundary the
  declarations call non-null.  The return sites (the method promises non-nil and then
  `return nil` on a guard path): `MADDocumentObjectDataReference.m:219,225,231,243,253,258`,
  `MADocument.m:978`, `MADStoreGraph.m:65`.  The argument sites (a possibly-nil value
  passed to a non-null parameter): `MADModelQuery.m:462,483` (a nil table into a
  dictionary), `MADPrintPageElement.m:222`, `RptqDocument+Extras.m:610`
  (`[hasObjects insertObject:reportObject atIndex:0]` with a possibly-nil object).
- **Note:** `MADocument.m:598,624` used to appear here too, covered by the
  `writeContents:` entry above; those two are gone with that entry's fix.
- **Where:** the file:line list above.
- **Evidence:** `nullability.NullReturnedFromNonnull` and
  `nullability.NullPassedToNonnull` in `xcodebuild analyze`.

### The store's per-column read loop relies on schema names being non-nil
- **Status:** Invariant, not a defect -- recorded so the next reader knows.
- **What:** `MADStore.m`'s row loop passes `column.attribute.name` (and
  `column.relationship.name`) to `setAttributeValue:forName:`, whose implementation does
  `self.values[name] = value`.  A nil key throws, but the schema always names its
  attributes, so the call sites carry an explicit `(NSString *)` cast rather than a
  guard: this is the per-column, per-row loop that fills every document, and a branch
  there buys nothing when a nil name would mean a malformed schema.
- **Where:** `MAD/Source/rptq/store/MADStore.m:273-278`.

### `MADOperationCreateDocumentAddConnection` reports success without a document
- **Status:** Confirmed (latent -- only reached when the queue is mis-wired)
- **Where:** `MAD/Source/MADOperationCreateDocumentAddConnection.m:38-58`
- **Behavior:** `-execute` scans its dependencies for a
  `MADOperationCreateDocumentProtocol`, leaves `document` nil when none matches, sends
  `[document activeDocumentModel]` (a message to nil, so a no-op), then sets
  `self.success = YES` and finishes -- no error, no document.  Its siblings
  (`MADOperationCreateDocumentImportSchema`, `...SaveAndCloseNewDocument`) finish with
  an error in the same situation, and `MADOperationCreateDocumentFirstTimeSetup` trips
  `RptqDocument`'s nil-context `NSAssert` instead, so the family has three different
  answers to the same missing dependency.
- **Why it matters:** `success` is the only signal the queued consumer gets; a queue
  assembled in the wrong order reports "connection added" for work that never happened.
- **Test:** `MADOperationCreateDocumentAddConnectionTests
  testExecuteWithoutADocumentDependencyStillReportsSuccess`.

### `MADOperationKeyChainDeletePassword`'s `success` never leaves NO
- **Status:** Confirmed (latent -- nothing reads the property in-tree today)
- **Where:** `MAD/Source/MADOperationKeyChainDeletePassword.m:19,36-50`
- **Behavior:** The initializer sets `_success = NO`, and `-execute` never assigns it:
  a delete MADKeyChain reports as clean still finishes with `success == NO`.  The error
  path is also silent -- a failed delete carries the error through
  `-finishWithError:` but leaves the flag at NO too, so the two outcomes are
  indistinguishable from the property.
- **Why it matters:** Any future consumer that reads `success` instead of checking
  `errors` will treat every successful delete as a failure.
- **Test:** `MADOperationKeyChainDeletePasswordTests
  testExecuteWithAMissingKeyFinishesWithoutError`.

### `MADOperationDeleteFile`'s dependency scan is order-dependent and can coordinate a nil URL
- **Status:** Confirmed (nil-URL path fixed; order-dependent scan remains)
- **Where:** `MAD/Source/MADOperationDeleteFile.m:34-60`
- **Behavior:** Two separate hazards in the same loop:
  1. The scan `break`s as soon as it sees a `MADOperationCreateDocumentProtocol`
     dependency, so a `MADOperationTestResults` dependency that happens to appear later
     in `-dependencies` (whose order is undefined) is never consulted: `deleteFile`
     stays NO and the failed create's file is left on disk, even though a unique URL
     was reserved for it.
  2. When `deleteFile` is YES but no `MADOperationUniqueUrlForFilenameProtocol`
     dependency was seen, the local `fileURL` is nil and is handed to
     `MADFileUtilities -removeFileAtURL:completion:`, which passes it to
     `NSFileAccessIntent`/`NSFileCoordinator` -- a likely invalid-argument crash.
- **Why it matters:** The order-dependent path is unreachable deterministically, and
  the nil-URL path crashed rather than failing the operation.  The nil URL is now
  guarded; splitting the scan loop remains open.
- **Fix (2026-11-28):** `MADFileUtilities -removeFileAtURL:completion:` checks the URL
  before entering `NSFileCoordinator`: a nil or missing URL answers an
  `NSCocoaErrorDomain`/`NSFileNoSuchFileError` error without coordinating.  That removes
  the nil-URL hazard and fixes the macOS-runner hang where the coordinator never called
  back for a missing file (`MADOperationDeleteFileTests
  testExecuteWithFailingResultsOnAMissingFileFinishesWithAnError`).  The order-dependent
  scan in the operation itself is unchanged.
- **Test:** `MADOperationDeleteFileTests` pins the three deterministic paths
  (`testExecuteWithFailingResultsDeletesTheFile`,
  `testExecuteWithSuccessfulResultsLeavesTheFile`,
  `testExecuteWithOnlyADocumentDependencyDoesNotDelete`), and
  `MADFileUtilitiesTests testRemoveMissingFileReportsAnError` /
  `testRemoveNilFileReportsAnError` pin the guard on both Apple and Linux.  The
  order-dependent combination still cannot be pinned.

### `MADOperationDocumentCloseDocument` treats "no document" as a successful close
- **Status:** Quirk (hazard -- documented, not changed)
- **Where:** `MAD/Source/MADOperationDocumentCloseDocument.m:30-52`
- **Behavior:** With no `MADOperationCreateDocumentProtocol` dependency, `doc` is nil;
  `(doc.documentState & UIDocumentStateClosed)` is 0 and `doc.storeContext == nil` is
  true, so the guard falls through to `[MADocument close:nil completion:]`, which reads
  nil as "already closed" and reports success.  Nothing distinguishes closing a
  document from having none -- the same shape as the AddConnection entry above.
- **Test:** `MADOperationDocumentCloseDocumentTests
  testExecuteWithoutDependencyFinishes`.

### `MADReportSection -identifier` recurses forever when its section is unwired
- **Status:** Confirmed (latent)
- **Where:** `MAD/Source/MADReportSection.m:109-120` (`-documentSection`) and
  `:122` (`-identifier`)
- **Behavior:** `-identifier` reads `self.documentSection.identifier`.  The lazy
  `-documentSection` getter, when `_documentSection` is nil, builds one with
  `newDocumentSectionWithIdentifier:self.identifier` -- which re-enters `-identifier`
  before the getter can store anything: unbounded recursion (stack overflow), not a
  nil answer.  `-type`, `-height`, `-isVisible` go through the same getter and would
  recurse the same way on an unwired section.  Related: `+initWithReportSection:`
  returns nil for `MADDocumentSectionTypeUnknown` (the switch's default leaves the
  strong local zero-initialised), so an unknown row is silently dropped rather than
  surfaced.
- **Test:** none -- exercising the recursion would take the process down; recorded
  from reading.  The Unknown-type nil is pinned by
  `MADReportSectionTests testInitWithAnUnknownTypeReturnsNil` (added with this entry).

### `RptqDocumentSectionEnumerator`'s two enumerators disagree with their own counts
- **Status:** Confirmed (latent -- the enumerators have no callers in-tree)
- **Where:** `MAD/Source/rptq/RptqDocumentSectionEnumerator.m:58-61` (the type
  enumerator's `-nextObject`) and `:102-106` (the row enumerator's)
- **Behavior:** The *type* enumerator pre-increments the row
  (`getSectionTypeforRow:++_current`), so the first call skips row 0 (the report
  header) and no call ever terminates -- past the last row it keeps answering
  `GroupFooter`.  The *row* enumerator ignores its `_total`: with no query it answers
  row 0 anyway (a `MADReportSection` that does not exist), and it never ends either.
- **Why it matters:** Both are `NSFastEnumeration` sources; anything that iterates one
  gets an endless stream with the first row missing (or a phantom row).
- **Test:** `RptqDocumentSectionEnumeratorTests
  testTypeEnumeratorNextObjectSkipsRowZeroAndHasNoEnd` and
  `testNextObjectIgnoresTheCountWhenThereIsNoQuery`.

### `MADQueryFullTableEnumerator` overrides no enumeration method
- **Status:** Quirk (dead class -- left as is)
- **Where:** `MAD/Source/MADQueryFullTableEnumerator.m`
- **Behavior:** It subclasses `NSEnumerator` and stores a document identifier and
  context, but never overrides `-nextObject`; enumerating it raises
  `NSInvalidArgumentException` from `NSEnumerator`'s abstract implementation.  Nothing
  in the tree instantiates it.
- **Test:** `MADQueryFullTableEnumeratorTests
  testNextObjectIsStillNSEnumeratorsAbstractImplementation`, which pins the inherited
  IMP rather than calling it.

### `MADModelQueryTable -addField:schemaField:` never wires the field's query table
- **Status:** Quirk (documented, not changed)
- **Where:** `MAD/Source/model/MADModelQueryTable.m:92-105`
- **Behavior:** The field is registered in the table's dictionary under its identifier,
  but its `inQueryTable` back-reference is never set (nothing in the class's own
  initialiser sets it either), so every `MADModelQueryField` reports a nil query table.
- **Why it matters:** Low today -- nothing reads the back-reference -- but it makes the
  registration one-directional and surprises the next reader.
- **Test:** `MADModelQueryTableTests testAddFieldRegistersTheFieldUnderItsIdentifier`.

### `MADDocumentObjectDataReference -copyWithZone:` drops the delegate
- **Status:** Quirk (documented, not changed)
- **Where:** `MAD/Source/MADDocumentObjectDataReference.m:134-144`
- **Behavior:** The copy carries item, page, row and the weak datasource but not the
  delegate, so `-fontAttributes` on a copy is always nil (it is built from the
  delegate).  Note the delegate is a strong property here while the datasource is weak.
- **Test:** `MADDocumentObjectDataReferenceTests
  testCopyCarriesItemAndIndexesButNotTheDelegate`.

### `MADSectionLayoutManager -removeItemWithID:` corrupts indexes for an unknown ID
- **Status:** Confirmed (latent)
- **Where:** `MAD/Source/MADSectionLayoutManager.m:244-263`
- **Behavior:** The lookup for an ID not in `items` answers nil, `pathToRemvoe` is nil,
  and `[nil indexAtPosition:]` reads 0 -- so the "shift later items down" comparison
  passes for *every* item, each index is decremented, the item at index 0 underflows to
  `NSUIntegerMax`, and nothing is removed.  The manager is left with corrupt
  index-paths; `NSIndexPath` tolerates the huge value, so the corruption surfaces later
  (or crashes downstream) rather than in the call.
- **Test:** `MADSectionLayoutManagerTests
  testRemoveWithAnUnknownIDLeavesEveryIndexDecremented`.

### `MADReportSectionRowsRepresentation` declares `itemCount` but implements `isItemCount`
- **Status:** Confirmed (latent -- nothing reads either accessor)
- **Where:** `MAD/Source/MADReportSectionRowsRepresentation.h:20`,
  `MAD/Source/MADReportSectionRowsRepresentation.m:50`
- **Behavior:** The header declares `@property (nonatomic, readonly) NSUInteger itemCount;`.
  The implementation never implements that getter; it implements
  `- (NSUInteger)isItemCount` instead.  The declared property is therefore
  auto-synthesised against an `_itemCount` ivar nothing writes, so `-itemCount` returns
  0 however many lines the container holds, while `-isItemCount` returns the real count.
- **Why it matters:** A caller using the declared API silently sees an empty container.
  No production code reads either selector today (checked: `itemCount` appears only in
  the declaration), so the defect is latent.  The honest fix is to either rename the
  implementation or declare the property `getter=isItemCount` -- a one-line change left
  for a deliberate decision.
- **Test:** `MADReportSectionRepresentationTests testDeclaredItemCountGetterReadsZero`,
  which asserts the declared getter reads 0 and the implemented one reads 2, via the
  test-only bridge the suite already uses for undeclared implementation selectors.

### `RptqQueryTable -isEqualTo:` compares every non-nil table as equal
- **Status:** Confirmed (latent -- conforms to MTProtocolCompare, but no production caller)
- **Where:** `MAD/Source/rptq/RptqQueryTable+Extras.m:97`
- **Behavior:** The first clause is `if ([sender isEqual:sender]) return YES;` -- a
  tautology -- so any non-nil argument compares equal.  The fallback branch is
  unreachable and, if it were reached, compares two uninitialised `NSNumber` locals
  (nil under ARC), yielding `NO`.  The method therefore answers "equal" for every
  non-nil pair and "not equal" only for nil.
- **Why it matters:** Anything treating query tables as graph nodes would see every
  table as the same node.  Today `MADQueryFull`'s graph wraps `NSNumber` identifiers
  (`MADQueryFull.m:176-193`), and `MTVertex`/`MTEdge` equality is by
  `uniqueIdForStructure`, so nothing reaches this method -- checked across MAD,
  MADDataStructures, and MADDesigner.
- **Test:** `MADRptqQueryTests testQueryTableIsEqualToIsDegenerate`.

### `MADReportFormatterCache` is in no target's Sources build phase
- **Status:** Quirk (dead file -- left as is)
- **Where:** `MAD/Source/MADReportFormatterCache.m`
- **Behavior:** The file sits in the MAD project group and its header is in the Headers
  phase, but the `.m` appears in no `Sources` build phase, so the class is in no binary.
  Nothing in the tree references it (checked: the only reference is this test suite,
  which cannot link it).
- **Why it matters:** It looks like a live size-keyed layout cache, so a reader could
  "use" a class that does not exist at link time.  Either wiring it into the framework
  or deleting the file is the real fix; both are project changes, deferred.
- **Test:** none possible -- `MADQuerySimpleTypesTests` records why the class is not
  covered.

### `MADQueryCacheIndexCreateTemplate -parameterCount` is declared nowhere and called nowhere
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MAD/Source/MADQueryCacheIndexCreateTemplate.m:54`
- **Behavior:** `-parameterCount` (`_groupCount * 2 + 2`) is implemented, but no header
  declares it and no code in the tree calls it.  The class's own `-getSql:` template
  emits the same number of `?` placeholders, so the count is presumably meant for the
  statement binder, which today must count placeholders itself (or not at all).
  The class is also absent from the `MADQuery (Extras)` factory switch -- callers
  construct it directly.
- **Why it matters:** Low; it is internal bookkeeping with no consumer.  Recorded so a
  future binder work does not reinvent it without noticing the existing convention.
- **Test:** `MADQuerySimpleTypesTests testIndexCreateTemplateWithGroupCount` and
  `testIndexCreateTemplateWithZeroGroupCount`, through the test-only bridge.

### `MADQueryFull` treats its `error` out-parameter as an input, and drops the sort error
- **Status:** Confirmed (latent -- no test; both paths need inputs the app does not produce yet)
- **Where:** `MAD/Source/MADQueryFull.m:206`, `:260`
- **Behavior:** Three related contracts are broken in
  `-SQLOnlyActiveFields:managedObjectContext:error:`:
  1. `if (*error != NULL)` at `:206` reads the caller's out-parameter as if it were an
     incoming value.  A caller who passes an `NSError **` whose pointee is not nil
     (garbage from an uninitialised local, or a reused variable) takes the "bad
     conditions" branch and gets empty SQL for a perfectly good query.  The topological
     sort's own error is written to the local `sortError` and never read, so a circular
     query -- the one thing that branch exists for -- is silently ignored and the
     generator proceeds.
  2. The same `*error` read crashes outright when the caller passes `NULL`, which both
     this method and `-copySQLWithManagedObjectContext:error:` accept as nullable.  The
     crash happens on every call, before any SQL is built.
  3. The "no active fields" branch writes `*error = ...` (code 5774) at `:260` without
     checking `error != NULL`, a second unguarded write on the same parameter.
- **Why it matters:** Contract violations a caller can trip with ordinary C habits;
  none have bitten yet because the app always passes a live `NSError **` and
  (presumably) never builds a cyclic query.  Fixing means NULL-checking the parameter
  and reading `sortError` in the guard -- a deliberate behaviour change left for the
  queue.
- **Test:** The non-nil error path is pinned by `MADQueryFullTests
  testNoActiveFieldsReportsError` (code 5774, domain `MADQuery`); the NULL and cyclic
  paths are deliberately untested because both currently crash or emit garbage.

### `MADElementStylizedText` accepts a nullable font name that crashes when nil
- **Status:** Confirmed (latent -- callers always pass a font name)
- **Where:** `MAD/Source/MADElementStylizedText.h:21`,
  `MAD/Source/UIFontDescriptor+MADAdditions.m:21-25`
- **Behavior:** `-initWithFontName:fontSize:textStyle:horizontalAlignment:` annotates
  `fontname` (and its return value) nullable, but it hands the name straight to
  `UIFontDescriptorFamilyAttribute` in a dictionary literal.  A nil name throws
  `NSInvalidArgumentException` from `+[NSDictionary dictionaryWithObjects:forKeys:count:]`
  rather than returning nil.
- **Why it matters:** The annotation promises a graceful nil; the caller gets a crash.
  Every current caller passes a name, so it is latent.  Either the annotation or the
  nil handling has to give.
- **Test:** `MADElementStylizedTextTests testNilFontNameThrows` pins the current
  throw.

### `RptqDocumentSection -addDocumentObject:withDropPoint:managedObjectContext:` writes `rect.origin` and leaves `dropPoint` at `(0, 0)`
- **Status:** Quirk / defect (found during the macOS Report Designer implementation)
- **Where:** `MAD/Source/rptq/RptqDocumentSection+Extras.m:472-489`,
  `MAD/Source/rptq/RptqDocumentElement+Extras.m:578-596`
- **Behavior:** Despite the parameter name `withDropPoint:(CGPoint)origin`,
  `-addDocumentObject:withDropPoint:managedObjectContext:` calls
  `[documentObject setOriginPoint:origin]` (`:476`), which writes `self.rect.origin.x`
  and `self.rect.origin.y` (`RptqDocumentElement+Extras.m:593-596`) and leaves
  `documentObject.dropPoint` (`x`, `y`) at `(0, 0)`.  Meanwhile,
  `-[RptqDocumentElement placementPoint]` (`:578-581`) and the commented-out
  `-[RptqDocumentSection layoutHeightCalculated]` (`:503`) read `self.dropPoint`.
- **Why it matters:** Any caller or inspector that reads `element.dropPoint` (or
  `-placementPoint`) while writing element coordinates through `-setOriginPoint:` or
  `-addDocumentObject:withDropPoint:managedObjectContext:` always reads `(0, 0)` back,
  pinning elements to the origin.  In the macOS Report Designer, both `rect.origin` and
  `dropPoint` are now kept synchronized (`MADMacDesignerCanvasView
  -setElement:originInSectionContent:`).

### `RptqDocumentElementAggregate -updateAggregateFunctionWithFunctionType:…` looks up `aggregateObjectID` in `RptqDocumentElement` instead of `RptqQueryField`
- **Status:** Confirmed (found during the macOS Report Designer implementation)
- **Where:** `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m:144-162`
- **Behavior:** Line 144 faults the target of `aggregateObjectID` with:
  ```objc
  RptqObject *object = [storeContext objectForEntity:NSStringFromClass([RptqDocumentElement class])
                                          identifier:aggregateObjectID];
  ```
  and then at `:155-156`, when `inputType == MTAggregateFunctionInputTypeField`, casts
  `object` to `(RptqQueryField *)object` and assigns `self.aggregateField = (RptqQueryField *)object`.
  In the portable store (`MADStoreSchema.m`), `RptqQueryField` and `RptqDocumentElement`
  live in separate tables with independent primary-key sequences (`1, 2, 3…`).  Looking
  up `aggregateObjectID` in `RptqDocumentElement` either returns `nil` (when no document
  element has that identifier, leaving `aggregateField` unbound) or returns an unrelated
  `RptqDocumentElement` that happens to share the same integer identifier.
- **Why it matters:** Binding an aggregate element to a query field through
  `-updateAggregateFunctionWithFunctionType:inputType:groupType:aggregateObjectID:groupNumber:`
  silently corrupts or drops `self.aggregateField`.  The macOS Report Designer assigns
  `agg.functionType`, `agg.groupType`, `agg.groupNumber`, and `agg.aggregateField`
  directly instead of calling this helper.  The iOS designer calls this helper on
  aggregate create/edit (`MADDesignerViewController+ElementSaving.m`
  `-didUpdateggregateFunctionWithType:...` and `-saveAggregateLabel:`, also reached from
  `MTDocumentObjectNewAggregateViewController -updateDisplay` on `viewWillAppear`), so
  the same wrong-entity lookup affects iOS field-input aggregate authoring; see `BUG-011`
  for the separate formula-input loss on that path.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADArchiveManager` kept writing archive members after the archive failed to open
- `RptqDocument -storeDatabaseConnectionDefination:forManagedObjectContext:` dropped `credentals.key`, `databaseDriverTypeEnum`, and TDS `host`, and `MADMacDocument` refresh neither supplied server credentials nor surfaced refresh errors
- `MADDesignerLayout` multi-selection undo clobbers per-element previous values with a single scalar
- `MADSQLParser` rejects schema-qualified table names (`schema.table`) in `FROM`, `JOIN`, and three-part column references
- `MADSectionLayout` reads CFNumbers at the wrong widths, corrupting adjacent ivars
- `digit_count_*_int`: `INT_MIN` collapsed onto `INT_MAX`
- `MADSectionGroupLayout` segfaults on a group whose field has no query table
- `MADReportFormatter compares untyped values through id`
- Rendered currency depended on the machine, not on the document
- `MADQueryActiveQueryFields`: the SELECT list's order is set order, and set order is not stable
- The same document does not produce the same `.mad` on Linux and on Apple — and on Linux it cannot be written at all
- `objectsForEntity:` missed every subentity row
- Opening a large report and refreshing spikes memory to ~8 GB and never renders a page
- Page draws run one SQLite transaction per cell, so opening a large report pegs the CPU
- `insertObjectForEntity:` mints identifiers per entity, not per table
- The milestone-(a) model rewrites dropped the schema sort orders
- A NULL read from a source database printed as the text `<null>`, or as the epoch
- `MADSectionLayout` computes no element height, so a report piles onto its first pages
- The store's colour columns have no reader, and the model's colour properties have no column
- `MADocument -managedObjectContext` returns a `RptqStoreContext` under a Core Data type
- `MADReportTextRepresentation` `-characterCount` / `-elementCount` crash on non-empty input
- `RptqDirectionalAsymmetry +keyRight` returns `@"left"`
- `MADDatabaseTypeReuseIds` (10) vs `MADDatabaseTypeNames` (9) mismatch
- `MADDataTableFast -allObjects` was unimplemented (FIXME)
- `MADQueryPredicate` and `MADQueryCacheSelectGroupKeys` quote string literals with double quotes
- `MADocument -paperSize` reads the `_paper` ivar the lazy `-paper` accessor builds
- `MTPaper -initWithType:` returned class objects for Legal and Government papers
- `MADArchiveManager -archive:` deleted its backup before it could restore it
- MADocument calls writeContents: with nil contents
- UIManagedDocument's resetPersistentStore is declared but never implemented
- MADModelQuery can insert a nil table into its dictionary
- The installed accessor blocks re-read a weak store context
- MADDataTableFast returns nil from methods declared non-null
- Image elements do not survive a save
- `MADImageThumbnail` draws page 1, so a one-page document's thumbnail is blank
- `MADPrintPageRenderer` ignores `withTransparentBackground:`
- `MADSectionLayoutAttributes +movePlacedItem:` teleports an isolated item to the origin
- MAD's document fixtures shared one store across test runs
- `RptqStoreContext -setRelationship:value:onObject:` does not unlink old inverse targets when replacing or clearing a relationship

### BUG-104 — Cache namespace changes across same-path atomic document replacement on case-insensitive FUSE/host-mounted volumes
- **Component:** MADDocumentStore volume case-sensitivity probe and cache namespace selection (`MADURLFactory`/`MADDocumentStore` path hash)
- **Status:** Confirmed (reproduced on unchanged base `82eb191ad` under Docker host-mount Linux; fixed on branch `feat/r10d4-receipt-v3-writer` at `8dca369d4ba121089cc676edb6d08c8a476bc591`, pending merge)
- **Where:** `MAD/Source/MADDocumentStore.m` `MADDocumentStoreVolumeIsCaseInsensitive` (previously probed the document file and its immediate components via alternate-case `stat`, which on FUSE-style host mounts returned a stale dentry after same-path atomic replacement; the first directory-first fix could still probe a mount point's own spelling through its parent volume)
- **Evidence:** On base `82eb191ad`, the R1.0B suite passed 457/0 on native macOS but failed 456/1 under Docker Desktop host-mount Linux (the preview-promotion assertion near lines 1913–1937). A focused probe recorded GNUstep cache namespace `129526475` before and `170289803` after the same-path atomic save of a fixture document; after the directory-first probe fix, `inspect` kept the fixture namespace stable and folded alternate-case spellings to the same namespace on the case-insensitive host mount. The new `N` regression controls also pass on container-local case-sensitive storage with distinct spellings in distinct namespaces. The unchanged base binary fails the new `N` namespace-stability control (`54202286` → `172377966`), while the fixed binary passes all four `N` controls on both filesystems. **PR #164 corrective pass (`ed9171e4a`):** the probe now compares the target volume device with each lookup parent's device, stops at a mount boundary, and probes only components whose lookup parent is on the target volume, retaining the directory-first and in-volume file fallback behavior. Real privileged Linux fixtures through the shipping CLI prove both directions with reports directly inside the mounted root: under a case-sensitive parent a case-insensitive vfat mount folds alternate spellings to one namespace and keeps atomic same-path identity and exact rows; under a case-insensitive vfat parent a case-sensitive bind mount keeps `CaseDoc.mad`/`caseDoc.mad` in distinct namespaces and keeps atomic same-path identity and exact rows. Host-mount and container-local R1.0B controls remain 457/0.
- **Reproducer:** On a case-insensitive host mount, create a fixture document, run `mad inspect Doc.mad --json` to observe the cache namespace directory, atomically replace `Doc.mad` with identical bytes at the same path, run `inspect` again; base changed the namespace, fixed keeps it stable while preserving case folding on case-insensitive media and distinct spellings on case-sensitive media. At a mount boundary, place the report directly in a mounted volume whose case policy differs from its parent (vfat loop mount and bind mount inside a privileged Linux container); both directions must follow the mounted volume's policy.
- **Impact:** Any same-path atomic save (for example `serve write`/safe archive replacement) on a FUSE-style host mount could switch the document to a new cache namespace, making the previous verified publication appear missing while leaving its namespace orphaned; ordinary case-sensitive volumes were unaffected, masking the defect on native macOS/Linux runs. Probing a mount point through its parent could invert cache namespace folding for a report directly inside a mounted volume.
- **Test:** `CLI/Tests/run-result-integrity-r10d4-tests.py` section `N` (`N shipping inspect...`, `N cache namespace...`, `N case-insensitive...`, `N case-sensitive...`, `N mount boundary: parent case-sensitive...`, `N mount boundary: parent case-insensitive...`); R1.0B re-run 457/0 on host-mount and container-local storage.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. No filesystem policy change beyond probing only same-device lookup components, stopping at mount boundaries, probing stable directory components first and retaining the file-component fallback. Related: R1.0B preview-promotion discrepancy, `BUG-105`, `DESIGN-014`.

### BUG-105 — GNUstep JSON integral numbers treated as non-integers for publication markers and v3 receipt classification
- **Component:** Publication marker/pin/lease parsing (`MADPublication`) and v3 receipt classification (`MADReceiptV3Writer`)
- **Status:** Confirmed (observed in the first Linux GNUstep run of the R1.0D4 acceptance suite; fixed on branch `feat/r10d4-receipt-v3-writer` at `8dca369d4ba121089cc676edb6d08c8a476bc591`, pending merge)
- **Where:** `MAD/Source/MADPublication.m` `MADPublicationJSONIntegerValue`; `MAD/Source/MADReceiptV3Writer.m` `MADV3ClassifyReceiptData`
- **Evidence:** GNUstep's `NSJSONSerialization` decoded integral JSON numbers as floating `NSNumber` values (`objCType` `d`) while Apple decoded them as integer `NSNumber` values. On Linux, a receipt committed by the writer was classified `invalid_modern` with `failureReason=unsupported_version`; maintenance re-read classified the just-committed receipt as `maintenance_superseded`, preventing stable-map/format-marker reconciliation, and staging markers were treated as malformed so dead leases persisted through recovery. The same Linux run also showed GNUstep `NSUUID.UUIDString` is not RFC 4122 v4; v3 paths now generate canonical v4 identifiers from platform secure random bytes. After both fixes, Linux host-mount R1.0D4 sections NRMCFSP passed 100/0 and all existing integrity suites passed.
- **Reproducer:** On Linux GNUstep, run the harness writer refresh and immediately `mad-verified-delivery-harness --receipt-v3-inspect`; before the fix the valid receipt reported `unsupported_version` and `maintenance_superseded`. Fixed code accepts only exactly integral floating JSON representations for routing/validation while the strict parser still validates canonical integer syntax from receipt bytes.
- **Impact:** On Linux/Windows GNUstep builds, v3 receipt inspection and post-commit maintenance could fail closed or defer cleanup incorrectly; publication markers (pins/staging leases) written by GNUstep were conservatively treated as unknown/malformed, breaking dead-lease pruning and recovery expectations.
- **Test:** `CLI/Tests/run-result-integrity-r10d4-tests.py` sections `R`, `C`, `F` (including unconfirmed-commit recovery and crash-restart lease cleanup) on Linux; shared `MADReceiptV3Tests` writer configuration/inspection/recovery test on Apple/Linux/Windows.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. Numeric booleans remain rejected and non-integral values still refuse. Related: `BUG-104`, `DESIGN-014`.

### BUG-106 — MADQL source-context identity changes between equivalent Windows path spellings
- **Component:** Execution source-context canonicalization for SQLite paths (`MADExecutionDefinition`) and Windows verified cold reads of parameterized MADQL publications
- **Status:** Confirmed (reproduced on Windows during R1.0D4 verification at `0cdd60777`; fixed on branch `feat/r10d4-receipt-v3-writer` at `b0e9c7f9ea888eb21d392fb624e492c6e1187170`, pending merge)
- **Where:** `MAD/Source/MADExecutionDefinition.m` `MADEDACanonicalClassicSourceData` and `MADEDACanonicalMADQLSourceData` (resolved local SQLite path was appended without normalizing equivalent Windows separators/drive case; new `MADEDACanonicalLocalPath`)
- **Evidence:** On Windows, a parameterized MADQL document opened by the writer through a forward-slash CLI-resolved document URL captured `sourceContextDigest=a9b85b40c983b1b5f1c10a9a9cb48b6440c583c3650021fb4d65682c4fb0b659` and source identity `acf07d94c8bb3d585eecf4f327d961c484be8e665c0a38e098d9d170cfa4452b`; the same document opened through a backslash `document` path (`C:\...`) derived `sourceContextDigest=8f2219d515519d3f10157c89ba1f39fcdcbe4581dd6619aaa5de75648ddcd115` and identity `32ce960394b0ebe9f09a8677230eb9fad20681dfb5c62fc4c2722d3467f9b784`, causing cold verified reads to fail with `source_identity_mismatch` (`E_GENERATION`). Re-running the definition projection with a forward-slash path reproduced the receipt values; a plain classic document was unaffected because its stored absolute SQLite path already resolved identically. After canonicalizing separators and drive-letter case in the canonical local path helper, both spellings produce the same identity and the Windows parameterized cold read succeeds.
- **Reproducer:** On Windows, author a parameterized MADQL document with a relative SQLite binding, publish it through the test-only writer with a forward-slash document URL, then open the same document for cold verified reading using a backslash path (or compare `MADExecutionSourceContextSnapshot` for `C:/...` vs `C:\...` spellings). Before the fix the source digest/identity differ; fixed yields a single identity.
- **Impact:** Equivalent Windows document/source path spellings could change the D3C source-context digest and opaque source identity, breaking verified cold reads, compatibility decisions and future cross-interface identity checks for parameterized MADQL documents. POSIX platforms were unaffected; classic documents with already-absolute stored paths were unaffected.
- **Test:** `CLI/Tests/run-result-integrity-r10d4-tests.py` parameterized `R` cold-read and export checks on Windows; existing D3C `MADExecutionDefinitionTestBody` suites remain green.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. Case-insensitive path equivalence beyond separator/drive-letter normalization (for example 8.3 or symlinked spellings) is not changed here and remains governed by existing storage/path policies. Related: `BUG-104`, `BUG-105`, `DESIGN-014`.

### BUG-107 — Windows rendered export fails under Python 3.13 temporary workspace paths (scratch layout MAX_PATH; narrow OWNER RIGHTS policy)
- **Component:** Windows private result storage DACL validation (`MADPrivateStorage`) and rendered-export scratch/layout cache preparation (`MADReportFormatter` via CLI/`serve`)
- **Status:** Confirmed (reproduced on Windows during R1.0D4 verification at `5d499d6ac`; re-investigated on Windows 2027-01-01: the historical rendered-export failure at the default Python 3.13 temporary-workspace length is a Windows MAX_PATH failure in per-operation scratch layout cache filenames; the authorized narrow `OWNER RIGHTS` policy is also implemented, narrowed to verified current-user ownership in the PR #168 review corrective pass `5b66ccd15`; fixed on branch `feat/fnd-b-storage-privacy` through `5b66ccd15`, the follow-up documentation commit and the second review corrective pass `34b9861da`/`e59650c4a`, pending merge)
- **Where:** `MADFoundation/Source/MADWindowsSecurity.m` `MADWinSidIsAllowedForOwner` (shared by `MADPrivateStorage` result-storage policy; credential stores keep `MADWinSidIsAllowed`) and `MADWinCopyLocalAppDataPath`; `MAD/Source/MADReportFormatter.m` `ensureScratchCacheWithError` / `loadLayoutAndIndexesFromCache`; `MAD/Source/MADDocumentRecoveryStore.m` recovery validation/staging
- **Evidence:** On Windows, `mad export Doc.mad --cached --format html --out dest` failed with exit 5 `E_OUTPUT` `"The report could not be rendered."` (console: `Report formatter layout cache unavailable`) only when the process `TMP`/`TEMP`/`TMPDIR` environment pointed inside a directory tree created by Python 3.13 `tempfile` under `AppData\Local\Temp`. `Get-Acl` showed that directory had only `NT AUTHORITY\SYSTEM`, `BUILTIN\Administrators` and `OWNER RIGHTS` (S-1-3-4) entries, whereas a PowerShell-created `C:\dev\wintmp` and `C:\dev\r10bwork` with standard inherited ACLs succeeded and wrote 15,210-byte HTML. With the default Python temp workspace, Windows R1.0B failed 12 rendered-export checks (`html`, `html-flow`, `pdf`, `json-report`) and crashed parsing the missing json-report payload; with `--work C:\dev\r10bwork` it passed 457/0. Windows export eligibility similarly failed 29 rendered-format checks under the default temp workspace; the same suite was rerun with `--work C:\dev\exportwork` (result recorded in the R1.0D4 review evidence). A proposed change to accept the OWNER RIGHTS SID in `MADWinSidIsAllowed` was not applied because the environment's security review requires explicit owner approval before relaxing an ACL validation allow-list.
- **Reproducer:** On Windows, create a directory with Python 3.13 `tempfile.mkdtemp`, create/export a refreshed document with `TMP`/`TEMP`/`TMPDIR` pointing inside that tree, and run a rendered export (`html`, `html-flow`, `pdf` or `json-report`); it fails with `E_OUTPUT` before writing. Point `TMP`/`TEMP`/`TMPDIR` (or the test `--work` directory) at a normally inherited workspace directory; the same export succeeds. `Get-Acl` confirms the difference is the `OWNER RIGHTS` ACE.
- **Impact:** Windows automation, tests or hardened profiles that create owner-only temporary directories with Python 3.13 or equivalent `OWNER RIGHTS` DACLs cannot render HTML/PDF/JSON-report exports that need private scratch layout caches; data-format exports and native tests using normal workspace directories succeed. Pre-existing; not introduced by R1.0D4.
- **Test:** Observed through Windows R1.0B and export-eligibility runs at `5d499d6ac` (default temp workspace failures and normal-workspace passes; logs retained in private evidence). No permanent product test was added; the proposed fix was not applied.
- **PR #164 corrective baseline comparison (2026-12-31, `ed9171e4a`):** an unchanged base `82eb191ad` engine build and the candidate correction engine, built with the same Windows toolchain and user, were run against identical disposable Python 3.13.17 `tempfile` fixtures. Both failed the identical rendered HTML export with exit 5 and the destination sentinel preserved (8 bytes, `Report formatter layout cache unavailable`); `Get-Acl` recorded the temp fixture DACL with owner `BUILTIN\Administrators` and only `SYSTEM`, `Administrators` and `OWNER RIGHTS` (`S-1-3-4`) full-control ACEs (`OW`). On an identical fixture shape in a normal inherited-ACL short workspace both engines succeeded identically (exit 0, 15,210-byte HTML). Storage permissions were not changed in any run. This confirms `BUG-107` is pre-existing in the unchanged base and not a regression introduced by PR #164; it remains open.
- **Windows re-investigation (2027-01-01, old Track A baseline `f9bea8c19` and Track B before `8cded0f04`):** controlled runs with isolated profile/cache/temp fixtures and identical `OWNER RIGHTS` DACLs showed rendered HTML export succeeding when the `TMP` path length was 71 characters and failing with exit 5 `E_OUTPUT` / `Report formatter layout cache unavailable` at 72 characters (and every longer length tested through 150). The historical default Python workspace path `C:\Users\Michael\AppData\Local\Temp\mad-r10b-xxxxxxxx\A-healthy\home\tmp` is 72 characters; `C:\dev\r10bwork\A-healthy\home\tmp` is 34. Cross-testing the two temp directories between fixtures followed the temp path length, not the ACL: the same short `OWNER RIGHTS` temp directory succeeded and the same long directory failed. An isolated run of the historical R1.0B script against the old baseline reproduced exactly 12 rendered-export failures (html, html-flow, pdf, json-report for healthy and zero-row documents) without touching real profile caches. The versioned scratch filename (layout identifier + page size + publication UUID + `_v2_` + 64-hex digest + `.madac`) under `mad-report-<UUID>` exceeded Windows MAX_PATH. Injecting an `OWNER RIGHTS` DACL into a short existing result cache namespace directory did not fail the old baseline: it tightened/repaired the directory and exported; the narrow policy (current-user owner only after the review corrective pass) accepts the verified current-user case and leaves it intact; an Administrators-owned directory with OWNER RIGHTS is refused after the corrective pass. Thus the historical failure is attributed to the long path, not ACL rejection; the narrow `OWNER RIGHTS` policy was nevertheless implemented and tested as authorized, and remote/temp paths must not be assumed short.
- **Fix (2027-01-01, branch `feat/fnd-b-storage-privacy`, commits `9d8f9a416`, `d2c3acbfc`, `8cded0f04`, review corrective commits through `bc3e53468`, `34b9861da` and `e59650c4a`, and the follow-up documentation commit, pending merge):** (1) The owner-approved narrow policy accepts `OWNER RIGHTS` (`S-1-3-4`) only as an allow ACE on the same object whose verified owner is the **current user** (`MADWinSidIsAllowedForOwner` with `MADWinOwnerIsCurrentUser`). It never accepts an Administrators-owned object merely because the token is an administrator member, never a non-current default owner or foreign owner, is never unconditional and is never equated with the caller. Existing acceptable-owner result-storage policy, explicit SYSTEM/Administrators principal trust rules and credential-specific stricter policy are preserved separately. Directories still require a protected DACL, other non-trusted grants still require repair/refusal, deny ACEs keep denial semantics, and unknown ACE types/null DACLs fail closed. `MADGNUstepCompatTests testOwnerRightsValidationPolicy` covers current-user owner, Administrators owner (including the runtime negative fixture), foreign owner, additional unauthorized grant, inherited/unprotected DACL, deny entries, null DACL, child file and child directory, and the credential policy; `CLI/Tests/run-working-copy-serve-tests.py` verifies the failed-create workspace/sentinel/retry lifecycle. (2) `MADReportFormatter` omits the publication UUID from per-operation override scratch layout base identifiers (the scratch directory is already unique per operation; shared document-cache layout filenames retain the generation identifier), keeping the versioned scratch path below Windows MAX_PATH for default Python 3.13 temporary workspaces. `CLI/Tests/run-scratch-failure-tests.py` renders HTML from a temporary root at least 96 characters long and checks the output, oracle hash and absence of scratch leftovers. (3) The review corrective pass also wired exact/unique reservations and no-replace publication into actual creation, duplicate, rename/move, copy/paste and sample-installation flows and restricted recovery hardening to the managed root and recognized direct UUID session directories with descriptor/handle validation; see [MAD_STORAGE_LAYOUT.md](../design/MAD_STORAGE_LAYOUT.md). The Known Folder helper loads `shell32`/`ole32` with `LoadLibraryW` so console processes (which need not preload them) resolve `LocalAppData`; deep-root checkpoint staging uses the short serialized token so a 36-character session ID plus staging filename remains below `MAX_PATH` under longer isolated temporary roots. Windows fixture runs redirect `USERPROFILE`, `APPDATA`, `LOCALAPPDATA`, `HOMEDRIVE`/`HOMEPATH`, `TMP`/`TEMP`/`TMPDIR` and `MAD_RECOVERY_DIR` and verify effective GNUstep and Known Folder resolution with a non-MAD probe before any MAD binary executes. Windows runtime before/after Python 3.13 reproducer evidence and raw logs are recorded in the PR evidence and private review directory.
- **PR #168 second review corrective pass (2027-01-01, source/test commits `34b9861da` and `e59650c4a`, follow-up documentation commit pending merge):** (1) The review finding that `duplicateFileAtURL:` reserved a destination before opening its source is fixed by `MADFileReservation` in `MADFoundation/Source/MADURLFactory.{h,m}` and rewired `MADFileManager/Source/MADFileUtilities.m`, `MADDesigner/Source/MADExplorerController+DocumentActions.m`, `MADOperationInstallSampleDocument.m` and `MADOperationInstallSampleDatabase.m`. A reservation writes/copies only through a retained private sibling staging handle/descriptor (`.mad-file-stage-<UUID>.tmp`; POSIX `O_CREAT|O_EXCL|O_CLOEXEC, 0600` + `fchmod(0600)`, Windows `CreateFileW(CREATE_NEW, share 0, private security)`), verifies POSIX staging identity before publication/cancellation and uses Windows `FileDispositionInfo` on its own handle, and publishes with an exclusive no-replace move (`renamex_np(RENAME_EXCL)`, `renameat2(RENAME_NOREPLACE)` with identity-checked hard-link/unlink fallback, Windows `SetFileInformationByHandle(FileRenameInfo, ReplaceIfExists=FALSE)`). Exact conflicts and intervening destination replacements are preserved; unique reservations skip occupied candidates and the source pathname. Duplicate opens and validates a regular source first (`O_RDONLY|O_NONBLOCK|O_CLOEXEC` + `fstat`; Windows attributes plus read handle/`GetFileInformationByHandle`), copies from the retained source handle, excludes the removed source pathname and verifies distinct filesystem identities; missing/non-regular/renamed-away sources fail without creating or recreating a source or destination and existing empty sources duplicate as distinct empty files. The Finder hidden-extension attribute is applied to owned staging before publication (`setFileExtensionHiddenWithError:`), not to a published destination pathname. The POSIX exclusive-move hard-link/unlink fallback (`e59650c4a`) verifies the linked destination still matches the source device/inode before removing it on `unlink(from)` failure, so that cleanup cannot delete an intervening replacement either. (2) The Linux hosted `MADGNUstepCompatTests testDataReadingReportsMissingFile` failure was reproduced in fresh containers under parallel startup as the GNUstep `NSTemporaryDirectory()` race creating shared `/tmp/GNUstepSecure<uid>`; Linux CMake now creates a distinct owner-private (`0700`) `TMP`/`TEMP` root per CTest target at configure time (`Linux/cmake/MADLinuxFramework.cmake`, `Linux/CMakeLists.txt`), and direct test binaries atomically prepare the effective GNUstep secure directory before tests (`Linux/Tests/Support/MADTestTemp.h` called by `MADTestSupport.h`/`ToolchainProbe.m`). Expanded `MADFileUtilitiesTests` across Linux/Windows/Apple (17 tests; 96 Linux checks) covers missing source, source renamed before acquisition, source renamed after acquisition, empty-source identity separation, directory source, concurrent duplicates/creates/renames, sibling sentinels, intervening destination replacement before staging write and before publish/cancel cleanup, failure cleanup/retry and staging leftovers; Designer targeted paste/sample-install tests assert no staging leftovers. Evidence: final Linux clean parallel ctest 141/141 (`MADFileUtilitiesTests` 17/96), 640-process direct fresh-`/tmp` stress 0 failures, 40×4 parallel CTest stress 0 failures with no `/tmp/GNUstepSecure` creation, 6 fresh-container 5-test parallel CTest runs 0 failures; Apple MADFileManager 100/0 (FileUtilities 17 tests), MADFoundation 296/2 skipped/0, Designer targeted 4/0; Windows isolated full native build/suite 141 executables/0 failures with focused `MADFileUtilitiesTests` 17/96, `MADURLFactoryTests` 21/72, `MADLocalFileCoordinatorTests` 13/56, `MADGNUstepCompatTests` 12/75; targeted Linux ASan pass; localizable new messages reuse existing keys (localization audit raw UI literals 0; catalog sync/translations clean).
- **Next decision / missing proof:** Pending merge and final Windows verification evidence on the branch head; related `BUG-083`, `DESIGN-017`, `DEBT-022`, `DEBT-023`, R1.0B/export-eligibility verification. The historical note attributing the default-temp failure to `OWNER RIGHTS` is superseded by the 2027-01-01 controlled path-length measurements.



### BUG-108 — Internal writer stale-temporary cleanup mis-parsed the two-UUID stable filename
- **Component:** Internal receipt-v3 writer restart/recovery stale temporary cleanup (`MADReceiptV3Writer.m` `MADV3CleanupDeadTemporaryFiles` and `MADV3ParseOwnedTemporaryPID`)
- **Status:** Confirmed (found and reproduced by the PR #164 corrective test at `ed9171e4a`; fixed on branch `feat/r10d4-receipt-v3-writer`, pending merge). Internal test-only writer scope; not present in shipping builds before PR #164.
- **Where:** `MAD/Source/MADReceiptV3Writer.m` temporary-name parsing
- **Evidence:** Real stable temporary names are `.mad-stable-<publication-uuid>-<pid>-<nonce-uuid>.tmp`. The original parser split on hyphens and read the penultimate segment (part of the nonce UUID) as the PID, so dead stable temporaries were never reclaimed; a first correction that used the last hyphen still read a UUID segment because the nonce itself contains hyphens. The corrective test placed live-owner, dead-owner and malformed temporary files in a published cache with deterministic live/dead PIDs: before the final fixed-offset parser the dead stable temporary survived recovery; after it, live/malformed files survived and dead receipt/stable temporaries were removed without touching the publication.
- **Reproducer:** On macOS or Linux (or Windows), publish a fixture, create `.mad-stable-<uuid>-<dead-pid>-<uuid>.tmp` and `.mad-receipt-<uuid>-<dead-pid>.tmp` plus live-PID equivalents, run `mad-verified-delivery-harness --receipt-v3-recover`; the dead files must be removed and the live files and publication preserved.
- **Impact:** Crash-restart cleanup could leak dead internal stable-map temporary files indefinitely; receipt temporaries were reclaimed. No shipping v3 writer exists yet, so no production behavior is affected.
- **Test:** `CLI/Tests/run-result-integrity-r10d4-tests.py` section `F` (`F recovery temp cleanup parses two-UUID stable names: live owners preserved, dead owners removed`), passing on macOS, Linux and Windows.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. Exact owned-name grammar is validated (canonical UUIDs and decimal PID) and unexpected names are left untouched. Related: `BUG-105`, `DESIGN-014`.

### BUG-109 — Successful receipt-v3 refresh leaked in-process staging protection and kept obsolete generations from pruning
- **Component:** Staging lease ownership across `MADPublication`, `MADReceiptV3Writer`, `MADDocumentExecution` and `MADOperationRefreshComposed` (internal test-only writer scope)
- **Status:** Confirmed (found by the second Engineering Director review of PR #164 at `b7139a179` and reproduced with test-only diagnostics before correction; fixed on branch `feat/r10d4-receipt-v3-writer` at `702cd2c5d1bd053ffffdc19abd59e5b8b7dce110`, pending merge). Internal test-only writer; shipping v1/v2 paths were not affected by the duplicate registration but share the fixed `MADPublicationEndStaging` semantics.
- **Where:** `MAD/Source/MADReceiptV3Writer.m` `MADV3PrepareAttempt`/`MADV3PerformMaintenance`/`MADV3CleanupUncommittedCandidate`; `MAD/Source/MADDocumentExecution.m` `publishPendingResult:`; `MAD/Source/MADPublication.m` `MADPublicationEndStaging`; `MAD/Source/MADOperationRefresh.m` `MADOperationRefreshComposed` commit-failure cleanup
- **Evidence:** Before correction, an ordinary refresh registered the root stage in `MADDocumentExecution`, the writer registered every entry again in both promotion and non-promotion branches, and the writer's single post-commit release returned the count from 2 to 1; the caller's success path never ended its registration, leaving one active count and retained `MADRefreshRetainProtectedGeneration` per generation. In one persistent process, three successive ordinary refreshes reported `activeStageTotal` 1 → 2 → 3, `protectedGenerations` retained all generations, and all obsolete generation files remained. `MADPublicationEndStaging` also removed the physical `.mad-stage-*` marker before checking whether the final registration was released, so the first nested release removed cross-process marker protection while the count remained 1 (no `.mad-stage-*` markers remained after three refreshes). Composed rollback-failed commits additionally discarded node files/leases in `MADOperationRefreshComposed`. After correction, ordinary and composed publications use caller-owned leases, promotion owns target leases with an explicit acquired flag, `MADDocumentExecution` releases root/node staged ownership after confirmed v3 install, composed rollback-failed failures preserve node staging, and `MADPublicationEndStaging` keeps marker/protection until the final release. Six in-process ordinary and composed publications return active registrations to 0 after each commit, prune obsolete root/node generations outside current+previous retention, honor pins until release, and restore the protected baseline after document close; cancellation, failed preparation, failed publication, unconfirmed (ordinary, composed and promotion), same-process recovery during an active writer, nested begin/end ordering, repeated preview promotion and shipping v1/v2 controls were added as section `L` regression checks.
- **Reproducer:** Run a single test-only `mad-verified-delivery-harness --staging-session` process, open a fixture with writer configuration, refresh it three times with source changes, and inspect `diagnostics` plus the cache directory: before the fix active registrations climb 1/2/3 and obsolete files remain; after the fix active count returns to 0 after every publication and obsolete generations are pruned at the third publication unless pinned. Direct registration check: call `stage-begin` twice for one generation, `stage-end` once (marker must remain, count 1), then again (marker removed, count 0).
- **Impact:** In a long-running process (and for repeated preview promotions/composed refreshes), obsolete generations could never be pruned, causing unbounded cache growth and stale in-process protection; the physical staging marker could be lost while another in-process owner was active. No production v3 writer is activated, so no shipping v3 behavior was affected.
- **Test:** `CLI/Tests/run-result-integrity-r10d4-tests.py` section `L` (9 checks) on macOS/Linux/Windows; `MADReceiptV3Tests` 17/4,063/0; shipping v1/v2 controls and platform regression suites.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. Related: `BUG-108`, `DESIGN-014`.

### BUG-110 — Test-hooks build hygiene gaps on Linux reconfigure and Windows object cache reuse
- **Component:** Linux CMake build configuration (`Linux/CMakeLists.txt`) and Windows build script object-cache hygiene (`Windows/Engine/build.ps1`) for the `MAD_TEST_HOOKS` opt-in writer/harness
- **Status:** Confirmed (reproduced during the second PR #164 corrective pass and fixed on branch `feat/r10d4-receipt-v3-writer` at `702cd2c5d1bd053ffffdc19abd59e5b8b7dce110`, pending merge). Build-output hygiene only; shipping library/CLI binaries were rebuilt without writer symbols.
- **Where:** `Linux/CMakeLists.txt` MAD header-shim loop and `MAD_TEST_HOOKS` target/source block; `Windows/Engine/build.ps1` `$hookSensitiveObjects` cleanup list
- **Evidence:** Linux: configuring/building with `-DMAD_TEST_HOOKS=ON` then reconfiguring the same directory with `-DMAD_TEST_HOOKS=OFF` left `shim/MAD/MADReceiptV3Writer.h`/`MADReceiptV3WriterInternal.h` symlinks, `mad-verified-delivery-harness`, `CMakeFiles/mad-verified-delivery-harness.dir`, and writer object files even though rebuilt `libmad.a`/`mad` had 0 writer symbols. After cleanup in `Linux/CMakeLists.txt`, fresh hook build had both symlinks, harness and 124 writer symbol lines; shipping reconfigure/build removed them and produced 0 writer symbols/strings. Windows: after adding test-only staging diagnostics under `MAD_TEST_HOOKS` in `MADPublication.m`, the final shipping build compiled `mad_MADPublication.obj` without hooks; the hook build's `$hookSensitiveObjects` list omitted `mad_MADPublication.obj` (and pre-existing hook-gated `mad_MADReportFormatter.obj`), so the harness link failed with undefined `MADPublicationProtectedGenerationsForTesting`/`MADPublicationActiveStageRegistrationsForTesting` despite fresh source. Adding both objects to the cleanup list removed the stale normal objects and the hook build linked the harness successfully (2330-line hook build log ends `BUILD OK - 1 executable(s), 0 failures`).
- **Reproducer:** Linux: `cmake -S Linux -B /tmp/b -DMAD_TEST_HOOKS=ON && cmake --build /tmp/b --target mad mad-cli mad-verified-delivery-harness`, then reconfigure same dir `-DMAD_TEST_HOOKS=OFF` and build `mad`/`mad-cli`; inspect headers/harness/writer objects/symbols (must be absent). Windows: after a normal shipping build, run `Windows/Engine/build.ps1 -SkipToolchain -NoTest -VerifiedDeliveryHarness` in the same build directory; stale normal `mad_MADPublication.obj` must be removed/recompiled with hooks so the harness links.
- **Impact:** Reused build directories could expose stale test-only writer headers/harness binaries on Linux or fail/stale-link hook harnesses on Windows despite clean source; fresh directories were unaffected.
- **Test:** `linux-switch-before-*.log`, `linux-switch-after-fix.log`, and `windows2-hook-build.log` under private correction evidence `pass2/logs/`.
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after the branch lands. Related: `BUG-109`, `DESIGN-014`.


### BUG-111 — Export eligibility PDF structure assertion expects %PDF-1.4 while current macOS Core Graphics emits %PDF-1.3
- **Component:** CLI/test verification expectation (`CLI/Tests/run-export-eligibility-tests.py`) against Apple PDF exporter output
- **Status:** Confirmed (reproduced on unchanged baseline shipping binary at `d83d45b382266a863db311011884bd71691fea9e` and on candidate shipping binary at `dbb4e7611`, 2026-12-31, macOS arm64)
- **Where:** `CLI/Tests/run-export-eligibility-tests.py` PDF structure assertions for zero-row and populated outputs (`pdf.startswith(b"%PDF-1.4")`), versus `MAD/Source/MADReportExporterPDF.m` drawing through `CGPDFContextCreateWithURL` on the current macOS SDK/OS
- **Evidence:** Running `python3 -I CLI/Tests/run-export-eligibility-tests.py --mad <binary> --work <fresh>` produced 252 passed / 2 failed on both the unchanged baseline binary and the candidate D5 shipping binary; both failures are the same assertions reporting output starting `%PDF-1.3\n%\xc4\xe5\xf2\xe5\xeb\xa7` (the PDFs are otherwise structurally valid and render, and the rest of the eligibility/export matrix passed, including PDF paths and serve parity checks). Logs: `evidence/logs/mac-export-eligibility-1.log` and `evidence/logs/mac-export-eligibility-baseline.log` in the D5 private evidence.
- **Reproducer:** Run the export-eligibility suite with an unchanged base build (`d83d45b38`) and a candidate build on this macOS host; the two PDF-header checks fail identically. On a platform/output configuration that emits `%PDF-1.4` the assertion is expected to pass.
- **Impact:** The macOS export-eligibility regression reports two failures unrelated to product behavior changes; other render/export routes and D5 tests still pass. Not introduced by D5 and not remediated in this assignment.
- **Next decision / missing proof:** Owner/maintainer decides whether the test should accept Core Graphics' generated PDF version (for example `%PDF-1.3`/`%PDF-1.4` or a structural check) or whether the exporter should explicitly request a PDF version through CGPDFContext options; verify on supported macOS versions before changing the assertion. Related: D5 export regression evidence.


### BUG-113 — Single unexplained Windows `mad refresh` hang while staging the D5 counters fixture
- **Component:** Shipping `mad refresh` on Windows (R1.0D5 acceptance section D fixture setup; refresh/publication code is unchanged from baseline `d83d45b38`)
- **Status:** Investigate (single occurrence on Windows 11 native build, 2026-12-31; not reproduced in a fresh section D run or the following full run; underlying wait/stacks not captured)
- **Where:** Windows native shipping `mad.exe refresh Doc.mad --json`, invoked by `d3b.Fixture` setup for `D-counters` in `run-result-integrity-r10d5-tests.py`; the process created cache namespace `189547284` with a `.mad-stage-E4AE8A19-D100-AA0A-6D00-09ADFEA644B0` marker file (251 bytes) and a 0-byte `E4AE8A19-D100-AA0A-6D00-09ADFEA644B0.maddb`, then waited until the test's 180-second subprocess timeout killed it; main thread wait reason was `UserRequest`, no CPU use after startup.
- **Evidence:** Retained run log `evidence/logs/windows-d5-final-2-hung.log` (all 90 checks before section D passed, 0 failures; timeout traceback at `D5Fixture(mad, harness, work, "D-counters")` -> `Fixture.refresh()` -> `mad refresh Doc.mad --json`). A fresh `--sections D` run passed (`d5-d=0`) and the full rerun `--sections ALL` passed 96/0 (`evidence/logs/windows-d5-final-1.log`); the leftover stage directory remained in the Windows test user's GNUstep cache and was recreated fresh by subsequent fixtures.
- **Reproducer:** Attempted on Windows: run full D5 sections ALL; one run hung at section D fixture setup after creating a 0-byte staged row file; immediate fresh section D and full reruns did not recur. No deterministic reproducer yet.
- **Impact:** Potential intermittent Windows refresh hang during publication staging before any generation is committed; observed staging directory is left behind and the command must be killed; source data and prior publication were not modified. No macOS/Linux occurrence.
- **Next decision / missing proof:** Capture a hang with thread stacks/symbols and check the staged-publication commit/open wait path on Windows (lock, file replacement or GNUstep runtime wait) before deciding whether a code fix is required. Related: `BUG-112` (fixed in `BUGS_FIXED.md` by PR #166), D4/D5 Windows evidence.


### BUG-114 — Long Windows customer document/export paths and export staging names remain limited by MAX_PATH
- **Component:** Windows path length handling across CLI export staging and document/export paths (`MADPublication.m` `.mad-export-<uuid>-<pid>-<token>.part` staging sibling; `MADWinWidePath` normal wide paths; application/engine manifests without `longPathAware`)
- **Status:** Confirmed (reproduced on Windows 11 against the final isolated shipping `mad.exe` built from `bc3e53468`, 2027-01-01). Broader long-path work is not part of this corrective pass.
- **Where:** `MAD/Source/MADPublication.m` export staging filename construction (`MADPublicationStagingURL` / `.mad-export-…part`), `MADFoundation/Source/MADWindowsSecurity.m` `MADWinWidePath` (no extended-length prefix), `Windows/package.ps1` and Windows apphost/engine manifests (no `longPathAware` setting). Formatter per-operation scratch layout filename shortening (BUG-107) does not affect these paths.
- **Evidence:** Isolated probe `win_long_path_probe.py` / `win_long_path_probe2.py` against `final-b\mad.exe`: a Unicode customer document path of 180 characters (directory `ü_日本…`) refreshed and exported valid 2,347-byte HTML successfully (export path 181 chars); a document path of 203 characters under the same Unicode layout refreshed successfully (generation published) but `export --cached --format html --out` failed exit 5 `E_OUTPUT` writing its staging sibling (`Windows error 3`, destination absent); a document path of 280 characters failed `refresh` and `export` at open with exit 2 `E_INPUT` (“The document 'Doc.mad' is missing or is not a file”). The 203-character export directory plus `.mad-export-<uuid>-<pid>-<token>.part` exceeds `MAX_PATH` even though the requested destination itself is shorter. Results are retained in `logs/windows-corrective-longpath.json`/`longpath2.json` and remote `fnd-b-corrective-longpath*.json`.
- **Reproducer:** On Windows with an isolated profile/temp/cache/recovery environment, author a `.mad` and refresh it in a directory whose document path is 203 characters with Unicode components, then run `mad export Doc.mad --cached --format html --out <dir>\Out.html --json`; it fails with `E_OUTPUT` (Windows error 3) before writing. Repeat at document path 180 characters: refresh and export succeed. Create a >MAX_PATH directory with a `\?\` prefix and pass its normal path to `mad refresh`; it fails `E_INPUT` at open.
- **Impact:** Customer documents and rendered exports near Windows MAX_PATH can fail even though ordinary 180-character Unicode paths work; where the combined staging path exceeds 260 characters the destination is not created and existing output sentinels are preserved. Packaging-time ZIP layout is relative and unaffected; runtime app-data/scratch paths were the subject of BUG-107, and redirected profiles were used for this probe. No general long-path rewrite, system policy change or packaging change was made.
- **Next decision / missing proof:** Owner decision on broader Windows long-path support (shorter staging names with collision-safe semantics, extended-length path normalization at filesystem boundaries, and/or longPathAware manifests/packaging policy) with regression coverage across document, export and temporary paths. Related: BUG-107 (scratch layout path fix), BUG-113.

### BUG-115 — Hosted Linux Secret Service suite failed with E_INTERNAL when only TMPDIR was set
- **Component:** Shared temporary-root location policy (`MADFoundation/Source/MADURLFactory.m`), `MADPrivateStorage` supported roots, MADQL execution workspace and shared MAD/CLI temporary paths
- **Status:** Confirmed (reproduced in fresh containers at PR #168 reviewed head `ca82bb427` on 2027-01-01; fixed on branch `feat/fnd-b-storage-privacy` at `518ff42ee`, pending merge)
- **Where:** `MAD/Source/MADQL/MADQLExecutor.m` `-openLocalDatabaseWithError:` and shared `NSTemporaryDirectory()` users in `MAD/Source/MADQL/MADQLDocumentAuthoring.m`, `MAD/Source/MADVerifiedResult.m`, `MAD/Source/MADPublication.m`, `MAD/Source/MADReportExportWriter.m`, `MAD/Source/MADReportExporterHTMLFlow.m`, `MADAPI/Source/MADDatabaseConnection.m`, `MAD/Source/MADocument.m` session cache, `CLI/Source/Commands/MADCLIPublication.m`, `CLI/Source/Commands/MADCLIAuthoringCommands.m`, `CLI/Source/MADCLIServe.m`, `CLI/Source/Authoring/MADCLILayoutInterchange.m`, `CLI/Source/Commands/MADCLIQueryCommands.m` and `CLI/Source/Core/MADCLIKit.m`.
- **Evidence:** Hosted `Linux verification` run 53189963645 job 164712808791 (head `ca82bb427`) passed CTest 141/141 but `CLI/Tests/run-secret-service-tests.sh` reported 224 passed / 7 failed: `nobus-demo-run`, `nobus-demo-rows`, `nobus-demo-csv`, `nobus-demo-csv-output`, `nobus-oneuse-connect-refused`, `enabled-protected`, `restart-protected` (exit 9 `E_INTERNAL`). Reproduced in a fresh container built from `ca82bb427`: `mad demo` succeeded; `mad run balance.madql --json` exited 9 with `"Could not create a temporary workspace: The MAD result cache path is not inside a supported MAD-managed cache, temporary or app-group Cache root; it was not modified."` GNUstep's `NSTemporaryDirectory()` reads `TEMP`/`TMP` (ignoring `TMPDIR`) and either uses a private base directly or appends `GNUstepSecure<uid>`; the script exports only `TMPDIR=${WORK}/tmp`, so GNUstep returned `/tmp/GNUstepSecure0` while `MADURLFactory` returned the absolute `TMPDIR` root that `MADPrivateStorage` accepts. The unchanged `MADQLExecutor` created `mad-run-<UUID>` under the GNUstep path, which private storage rejected; session caches, verified snapshots, apply workspaces, export spools and CLI preview/demo paths had the same split. At head the skipped downstream `run-credential-offline-tests.sh` step also failed 25/5 on the four demo checks and `oneuse-connect`.
- **Reproducer:** In a fresh Linux container with isolated `HOME`/XDG roots, `TMPDIR=${WORK}/tmp`, and `TMP`/`TEMP` unset, run `mad demo --out ... --json` then `mad run .../balance.madql --bindings .../sources.json --json`; before the fix it exits 9 `E_INTERNAL` with the unsupported-root message, after it returns 3 rows.
- **Impact:** Every MADQL `mad run` workspace and the other shared temporary workspaces failed whenever an isolated `TMPDIR` differed from GNUstep's `TEMP`/`TMP` root, including the hosted Secret Service suite and credential-offline checks; ordinary document refresh and cached export succeeded because their working copies already used `MADTemporaryWorkspace`.
- **Fix (2027-01-01, branch `feat/fnd-b-storage-privacy`, commit `518ff42ee`):** All shared/CLI temporary workspaces, spools, previews, session caches and verified snapshots resolve the temporary root through `[MADURLFactory newURLLocalTemporaryDirectory]` (the single location policy validated by `MADPrivateStorage`) and fail closed with the existing error domains when it is unavailable; `MADPublicationDirectoryIsUnpublished` compares session cache paths against the same root. The Foundation-only `MADCLIRowOutput` stdout spool retains `NSTemporaryDirectory()` so the standalone output-writer tests keep compiling without the framework.
- **Test:** `Linux/Tests/MADQLTests.m` `testExecutorWorkspaceFollowsLocationPolicyWhenTMPDIRDiffersFromGNUstepTemp` (reproduces the TMPDIR-versus-GNUstep split in-process and checks workspace creation/cleanup under the policy root); `CLI/Tests/run-credential-offline-tests.sh` `demo-run-tmpdir-only`; the hosted Secret Service and credential-offline suites.
- **Verification (2027-01-01, code commits `d79018961`/`518ff42ee`):** Clean-commit Linux image: CTest 141/141, hosted-equivalent Secret Service 231 passed/0 failed, credential-offline 32/0 with and without libsecret, private storage 102/0, scratch failure 27/0, export eligibility 254/0, working-copy serve 9/9, BUG-112 69/0/2 skipped, R1.0B 457/0, MADQLTests 44/1 need/0 failures; Windows isolated full native suite 141 executables/0 failures; Apple iOS Simulator MADFoundation 296 (2 skipped)/0, MADFileManager 100/0, MAD 1101/0, MADExplorer 10/0, Designer 192 (15 skipped)/0; macOS smoke 80 PASS/0 FAIL and native CLI suites (output, localization, CLI 285, MADQL select 188/document 319, payroll 171, contract 63) all passed.
- **Commit:** `518ff42ee` (fixed pending merge).
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after this branch lands. Related: BUG-107 (earlier GNUstep temporary-root race), BUG-116.

### BUG-116 — Designer unit tests crashed with "No documents found" when a foreign store notification arrived before archive extraction
- **Component:** `MAD/Source/MADocument.m` portable-store notification handlers and `-readFromURL:error:` open lifecycle with per-instance private working copies (`MADDocumentStore`)
- **Status:** Confirmed (reproduced on an isolated iOS Simulator at PR #168 reviewed head `ca82bb427` on 2027-01-01; fixed on branch `feat/fnd-b-storage-privacy` at `d79018961`, pending merge)
- **Where:** `MAD/Source/MADocument.m` `-handleManagedObjectContextDidChange:`, `-handleManagedObjectContextDidSave:`, `-handleManagedObjectContextWillSave:`, `-readFromURL:error:`; `RptqStoreContext` deferred `RptqStoreContextObjectsDidChangeNotification`; `MADDocumentStore -storeForDocumentURL:` per-instance `MADTemporaryWorkspace` working copy.
- **Evidence:** Hosted `macOS verification` run 53189963490 job 164712808636 (head `ca82bb427`) failed `MADOrdinaryReportTests testFreshProcessAAACreateVerifiedFixture` and `testSecondDocumentInterleavedRefreshKeepsIdentityIsolated` with `NSInternalInconsistencyException` "No documents found" at `RptqDocument+Extras.m:172` via `-[MADocument activeDocumentModel]` → `MADPublicationRowSemanticsFingerprint` → `prepareForRefreshWithError:`. Reproduced locally: full Designer suite before the fix had three crashes including `testSupersededRefreshCannotPublishOrClearNewerPendingState`. Instrumented evidence showed a pending async change notification from the fixture writer's context ran during `openWithCompletionHandler:`'s run-loop wait; the new document's handler called the lazy `-storeContext` getter, opening an empty `store.sqlite` under its private workspace before UIDocument's background `readFromURL:` extracted the archive. `MADDocumentStore -openWithError:` then returned that cached empty context, so the first refresh found zero `RptqDocument` rows. On master the deterministic shared guts path masked the same latent race.
- **Reproducer:** Run `xcodebuild test -workspace Reports.xcworkspace -scheme 'MAD Designer' -destination 'platform=iOS Simulator,id=<UDID>' -only-testing:MADDesignerUnitTests/MADOrdinaryReportTests/testFreshProcessAAACreateVerifiedFixture` at `ca82bb427` (fails), or run `MADTests/MADDocumentTests/testPendingForeignChangeNotificationDoesNotPreOpenEmptyStore` against unfixed `MADocument.m` (fails with 0 documents and "No documents found").
- **Impact:** Opening a document while another store context posted a change notification could load an empty working-copy stub instead of the archived document, breaking refresh, model access and subsequent publication; latent on master but deterministic with the private per-instance workspaces introduced by this PR.
- **Fix (2027-01-01, branch `feat/fnd-b-storage-privacy`, commits `d79018961` and `518ff42ee`):** Notification handlers compare only against the document's already-open `documentStore.context` and never invoke the lazy `storeContext` getter; `-readFromURL:error:` closes any pre-existing store context and drops cached model objects before extraction so an early open cannot mask the extracted archive.
- **Test:** `MAD/MADTests/MADDocumentTests.m` `testPendingForeignChangeNotificationDoesNotPreOpenEmptyStore` and strengthened `testOpenAndCloseMoveThroughTheUIDocumentStateMachine`; full `MADDesignerUnitTests` suite, repeated failing tests (3 tests × 5 iterations) and separate-process create/reopen controls.
- **Verification (2027-01-01, code commit `d79018961` plus `518ff42ee`):** Isolated iOS Simulator: unfixed head crashed 3 Designer tests; fixed full Designer suite 192 tests (15 skipped)/0 failures; the three failing tests ×5 iterations 15/15; `testFreshProcessAAACreateVerifiedFixture` and `testFreshProcessReopenVerifiedFixtureOffline` in separate processes both passed (reopen no longer skipped); MAD 1101/0 including the new regression, which failed with 0 documents/"No documents found" against unfixed `MADocument.m` as a negative control. macOS smoke 80/0; Windows isolated full native suite 141 executables/0 failures.
- **Commit:** `d79018961` (fix and `MADDocumentTests`), `518ff42ee` (session cache policy follow-up in the same file).
- **Next decision / missing proof:** Pending merge; move to `BUGS_FIXED.md` after this branch lands. Related: BUG-115.

## MADFoundation

* BUG-086 — fixed 2026-12-28: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADFoundation).

### `MADDataTable` supports `NSCoding` but not secure coding
- **Status:** Open -- found while adopting `NSSecureCoding` on `MADDatabase`
  (2026-10-18); deferred as a larger change.
- **Where:** `MADFoundation/Source/MADDataTable.h:90` (`NSCoding`),
  `MADFoundation/Source/MADDataTable.m:73-110` (non-secure `-decodeObjectForKey:`),
  `MADFoundation/Source/MADDataTableVirtual.m:64-88`,
  `MADSqlite3/Source/MADDataTableFast.m:226-260`.
- **Behavior:** The base class declares `NSCoding`, and neither it nor either subclass
  implements `+supportsSecureCoding` or decodes with the class-matching APIs.
  `+[NSKeyedArchiver archivedDataWithRootObject:requiringSecureCoding:YES error:]`
  therefore has no secure codec to run, and
  `+[NSKeyedUnarchiver unarchivedObjectOfClass:fromData:error:]` refuses the result.
  The table's own cache path (`-cacheWithUrl:error:` /
  `-loadFromCacheWithUrl:error:`) uses property lists, not keyed archives; the keyed
  coding is the path `MADDataTableFast` overrides.
- **Why it matters:** A caller that archives a data table through the SDK's
  secure-coding default -- a cache, a document payload, an export -- cannot, and the
  insecure path is the only one that works.
- **Follow-up:** adopt `NSSecureCoding` in the base and both subclasses the way
  `MADDatabase` now does, with decode allowlists for `MADDataColumn`,
  `NSSortDescriptor`, the column keys and the row storage.
- **Test:** none yet; the existing coding tests use the permissive archiver.

### `MADOperation -willEnqueue` advances past `Pending` to `Ready`
- **Status:** Quirk (documented; not a defect)
- **Where:** `MADFoundation/Source/MADOperation.m:163-166`
- **Behavior:** `-willEnqueue` sets `state = Pending`, but because `isReady` is a
  KVO-dependent key of `state` (see `+keyPathsForValuesAffectingValueForKey:`),
  the `didChangeValueForKey:@"state"` notification re-enters `-isReady`, which
  runs `-evaluateConditions` and advances a dependency-free operation straight to
  `Ready`. The operation never observably rests in `Pending`.
- **Why it is not a defect:** That `isReady` → `state` mapping is exactly what
  NSOperation dependency scheduling requires, so removing it is not an option.
  Nothing outside `MADOperation.m` reads `.state`, which makes the skipped
  transition unobservable. Called a defect in an earlier pass; kept here so the
  next reader does not "fix" the mapping and break dependencies.
- **Locked down by:** `MADOperationTests.m` `testWillEnqueueAdvancesPastPendingToReady`
  (comment corrected to record this as intended).

### `MADDataTable`'s caching pair throws an NSError object, not an NSException
- **Status:** Confirmed (left as is -- no changed functionality)
- **Where:** `MADFoundation/Source/MADDataTable.m:139` (`-loadFromCacheWithUrl:error:`,
  code -213) and `:201` (`-cacheWithUrl:error:`, code -22)
- **Behavior:** Both nil-URL guards `@throw` the `NSError` object itself.  The other
  failure paths in the same methods return `NO` with the error handed back through the
  out-parameter.
- **Why it matters:** `@catch (NSException *)` -- the only shape the codebase writes --
  does not catch it, so a caller passing nil (which the signature already forbids: `url`
  is `nonnull`) gets an untyped object thrown past it.  The same shape as the MADAPI
  connection view controllers' `@throw NSInternalInconsistencyException;` (fixed
  2026-10-18).
- **Test:** `MADDataTableBaseTests testCacheWithNilUrlThrowsTheErrorObject` and
  `testLoadFromCacheWithNilUrlThrowsTheErrorObject`, which catch `id` and assert the
  thrown object's class, code and domain.
- **Documented (2026-10-18):** both declarations in `MADDataTable.h` now carry `///`
  comments saying `url` is required and that a nil URL throws the `NSError` object
  rather than filling `error` (commit `e72b1e8df`).  Behaviour is unchanged; the
  convention question is recorded at the bottom of this file.

### `BDHost +ipAddresses` / `+ethernetAddresses` are unchecked walks of `getifaddrs()`
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MADFoundation/Source/BDHost.m:117`, `:140`
- **Behavior:** Both iterate the interface list and read `ifa_addr->sa_family` without
  checking `ifa_addr` for NULL; an interface without an address dereferences NULL.  Both
  methods are also declared in no header and called from nowhere in the tree (checked
  across every framework and the app).
- **Why it matters:** Dead code that crashes on a well-formed input is best wired up or
  deleted; both are changes, so it is recorded instead.
- **Test:** none -- the unchecked walk is exactly why the suite does not call them;
  `BDHostTests`' header records that.

### `MADDataTableVirtual -addRow:error:` lets a short row desynchronize the two views
- **Status:** Quirk (hazard -- documented, not changed)
- **Where:** `MADFoundation/Source/MADDataTableVirtual.m:179-195`
- **Behavior:** The method walks the supplied array positionally and stops when the
  array runs out.  A row shorter than the column list therefore stores the row
  dictionary with only the supplied keys, appends only those values to the column
  objects, and still increments the row counter and appends to the index.  The row
  view and the column view then describe different rows: `-objectAtRow:column:` for
  the missing column indexes an empty `MADDataColumn`, which asserts in Debug
  (`MADDataColumn.m:170`) and reads out of bounds in Release.
- **Why it matters:** Nothing in the app calls `-addRow:error:` with short rows --
  `-addRowWithDataForFieldKeys:`, the path the drivers use, pads missing values with
  `@""` -- so this is latent.  It is the kind of latent that surfaces the first time
  a driver writes a ragged row.
- **Test:** `MADDataTableVirtualTests testShortRowLeavesTheColumnViewDesynchronized`
  pins the stored state; the empty-column read is not exercised because it asserts.

### `MADDataTableVirtual` has undeclared implementation selectors
- **Status:** Quirk (left as is)
- **Where:** `MADFoundation/Source/MADDataTableVirtual.m` (vs `MADDataTableVirtual.h`)
- **Behavior:** `-objectAtIndex:` (`:147`) and `-sortedIndexForIndex:` (`:124`) are
  implemented but declared in no header; the declared surface only carries
  `-objectAtIndexedSubscript:`.  `+keySortIndex` is likewise internal.
- **Why it matters:** Hidden API is easy to break silently; none of it is called from
  outside the class today.  Same shape as `MADFileUtilities`' undeclared helpers and
  `MADQueryCacheIndexCreateTemplate -parameterCount`, both recorded elsewhere in this
  file.
- **Test:** `MADDataTableVirtualTests testObjectAtIndexAndSubscriptAgree`, through the
  test-only category bridge the suite already uses.

### `BDHost +addressesForHostname:`'s synchronous CFHost lookup is an analyzer hang-risk
- **Status:** Investigate -- analyzer finding, left as is (2026-11-28)
- **Where:** `MADFoundation/Source/BDHost.m:66` (`CFHostStartInfoResolution`)
- **Behavior:** The static analyzer's Hang Risk / QoS check reports the synchronous
  CFHost resolution as a User-initiated thread waiting on a lower (Default) QoS resolver
  thread, twice on the same line.  `CFHostStartInfoResolution` blocks the calling thread
  while the name resolves.
- **Call path:** `+addressForHostname:` calls `+addressesForHostname:`.  The only
  production caller is `MADDatabaseSQLServer +IPAddressForServer:`
  (`MADTdsClient/Source/MADDatabaseSQLServer.m:114`), used by
  `-connectWithConnection:` (`:1743`) inside the `MADOperation` connection/refresh paths
  on background operation queues, not the main thread.
- **Why it is not changed:** It is not a crash or a main-thread hang today.  The clean
  fix is an asynchronous resolver (`CFHostSetClient` with a run loop, or a
  completion-based `BDHost` API), which touches the TDS connection path.  A cheaper
  alternative is to use `getaddrinfo` on Apple, as Linux and Windows already do; that
  removes the CFHost internal-QoS inversion but is still a blocking call on the
  operation queue.
- **Reproduction:** Xcode's analyzer reports it; `xcodebuild analyze` on the
  `MADFoundation` and `MAD Designer` schemes did not reproduce it in this environment
  (the IDE checker is stricter than the command-line configuration).

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADURLFactory +newURLForLocalApplicationSupportDirectory` threw `NSInvalidArgumentException` without a bundle identifier, and `+groupRootURLForIdentifier:` targeted `~/Library/Group Containers` on macOS
- `MADDataTable -cacheWithUrl:error:` passed `NSDataWritingFileProtectionCompleteUnlessOpen` on macOS, failing unentitled cache writes
- `MADKeyChain` leaks every `CFDataRef` returned by `SecItemCopyMatching` in existence checks and mutating helpers
- MADDataTable's cache loader dereferenced a null error pointer
- `MADOperationConditionResultTests`: the async-path assertion raced the dispatch_group
- Framework targets dropped `$(inherited)`, so `DEBUG` never reached framework code
- `BDHost +addressForHostname:` crashes when the name resolves to no IPv4 address

## MADCocoaExtensions

### `CGRectAdjustForScale` shrinks regardless of zoom direction
- **Status:** Quirk (load-bearing; do not "fix" one branch)
- **Where:** `MADCocoaExtensions/Source/CGGeometry+Extras.h`
- **Behavior:** For `zoomScale > 1` it multiplies by `1/zoomScale`; for
  `zoomScale < 1` it multiplies by `zoomScale`. Both paths shrink the rect.
- **Why it is intentional:** the two callers split the `zoomScale` domain between
  them. `MADDesignerScrollView.m:30` calls it only on the `zoomScale < 1` path,
  and `:146` only after forcing `zoomScale >= 1` at `:142-144`; the two results are
  then compared with `CGRectContainsRect` at `:150`. Each therefore lands in the
  branch that is correct for its case, and changing one branch without reworking
  both call sites breaks that test — which is exactly what an earlier pass
  suspected. Left as-is, with a comment above the function in the header.
- **Locked down by:** `MADGeometryExtrasTests.m` `testAdjustForScale`.

### `newColorWitColors` misspells "With"
- **Status:** Quirk (deferred)
- **Where:** `MADCocoaExtensions/Source/MADColor.h`
- **Behavior:** The public factory is named `newColorWitColors` (missing the
  "h"). A corrected `newColorWithColorsAlpha` variant already exists.
- **Why it matters:** Cosmetic API typo, consistent with the `TypeCache` typo
  noted under MADAPI. Deferred: the fix is an additive alias
  (`+newColorWithColors:` forwarding to the misspelling) so no caller has to
  change, and that is churn for a cosmetic gain.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADColorEverydayApps` header colors bypass the 8-bit-to-unit conversion

## MADFileManager

### `MADMetaData -initWithURL:` / `-initWithMetadataItem:` are self-replacing factories
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADFileManager/Source/MADMetaData.m`
- **Behavior:** `-initWithURL:` never touches `self`; it allocates a fresh
  `MADMetaDataLocal` and returns that. Same for `-initWithMetadataItem:` (returns
  a `MADMetaDataCloud`). The caller's original `MADMetaData` allocation is dropped.
- **Why it matters:** Works as a class-cluster-style factory, but under ARC the
  original `self` is leaked and the `instancetype` signature lies about the
  concrete class. Callers doing `[[MADMetaData alloc] initWithURL:]` get a
  subclass back.
- **Caller analysis (2026-10-01): load-bearing — do not stop the replacement.**
  Every `MADMetaData` producer depends on the concrete subclass coming back:
  `MADFilesController.m` (`:311,318,325,370,381,396,411,428,439,580`) assigns the
  result to `MADMetaData *` and uses it immediately, and
  `+newMetaDatumForMetadataItems:` requires `MADMetaDataCloud`. The base class
  throws `exceptionNotImplemented` from every accessor, so "initialise and return
  `self`" breaks all of them. The genuine faults are only the ARC leak and the
  type-lie; fixing those means a proper `+allocWithZone:` class cluster that keeps
  the return value identical. An inline comment now records this at the source.

### `MADFileUtilities -removeContentsOfDirectory:` removes the directory itself
- **Status:** Quirk (load-bearing — documented, not changed; retired 2027-01-01 with the dead helper removal in branch `feat/fnd-a-compat-cleanup` at `349ef829b`, pending merge — the method and its callers were removed)
- **Where:** `MADFileManager/Source/MADFileUtilities.m:656`
- **Behavior:** The method removes each child and then removes the directory too,
  despite the name promising to remove only the contents.
- **Caller analysis (2026-10-01): load-bearing — do not stop the directory
  removal.** The only production caller is
  `+removeCachedFileForDocumentUrl:groupIdentifier:` (`.m:645`), which tears down a
  document's whole local cache directory; leaving an empty directory behind is
  exactly what it does not want. The method's name is what is wrong, not its
  behaviour. An inline comment now records this at the source, and the test's
  header comment points at it.

### `MADFileUtilities` has several undeclared public-ish helpers
- **Status:** Quirk (left as is; retired 2027-01-01 — the undeclared helpers and their tests were removed in branch `feat/fnd-a-compat-cleanup` at `349ef829b`, pending merge)
- **Where:** `MADFileManager/Source/MADFileUtilities.m` (vs `.h`)
- **Behavior:** `+createDirectoryForUrlIfItDoesNotExist:`,
  `+contentsOfDirectory:withPathExtension:`, `+removeContentsOfDirectory:`,
  `+removeCachedFileForDocumentUrl:` etc. are implemented but not declared in the
  public header. The tests surface them via a test-only category.
- **Why it matters:** Hidden API is easy to break silently; these are likely
  intended to be either private or public but are currently neither clearly.
- **Left as is (2026-10-01).** Publishing them would widen the framework's public
  surface for no caller's benefit, and making them formally private is a
  declaration move with no behaviour change. The test-only category is the
  deliberate bridge, and the test file's header comment says so.

### `MADMetaDataLocal` reports 100% uploaded/downloaded for a local file
- **Status:** Quirk (left as is — the impact claim was wrong)
- **Where:** `MADFileManager/Source/MADMetaDataLocal.m:130`
- **Behavior:** `-ubiquitousItemPercentUploaded` / `-ubiquitousItemPercentDownloaded`
  return `100.0` for a non-ubiquitous local file.
- **Why it matters:** The earlier "shows a full bar rather than N/A" claim is not
  true. The only production reader is
  `MADCollectionViewCellDocument.m:387-390`, which pairs each percentage with a
  guard — `isUploading` / `isDownloading`, both `NO` for a local item — and
  `+updateProgressView:active:percent:` hides the view and zeroes its progress
  when `active` is `NO` (`.m:60-64`). The value is never displayed.

### `MADFilesController -setFileCoordinator:` hands URLs where metadata is expected — crash
- **Status:** Open (found by test 2026-10-06; not fixed)
- **Where:** `MADFileManager/Source/MADFilesController.m:193-220` (the offending
  value at `:204`, the hand-over at `:208-212`)
- **Behavior:** Swapping coordinators reads the tracked list as
  `allURLs = [self.fileMetaDatum valueForKey:@"URL"]` — an array of `NSURL` — and
  then passes it straight in as `removedMetaDatum:`. Everything downstream of
  `-processContentChangesWithInsertedMetaDatum:removedMetaDatum:updatedMetaDatum:completion:`
  treats that argument as `MADMetaData`, and the first thing it does is build
  `[NSPredicate predicateWithFormat:@"URL in %@.URL", …]` and filter with it
  (`.m:474-478`). `NSURL` has no `URL` key, so the predicate raises
  `NSUnknownKeyException`.
- **Why it matters:** The raise happens on the delegate operation queue, so it is
  uncaught and takes the process down. It fires on any coordinator swap while at
  least one file is tracked (an empty list filters to nothing and survives).
  `-setFileCoordinator:` is called by the app's file-location manager when the
  storage setting changes; an empty list may be why this has not been seen.
- **Reachability (2026-11-28):** unreachable in the shipping build today.
  `+[MADFilesController isCloudDesired]` returns `NO`
  (`MADFilesController.m:96`), so `+isCloudReadilyAvailable` is always `NO`; every
  in-tree `-configureFilesController:storageOptionChangeHandler:` call passes
  `accountChanged = NO` (`MADFileLocationManager.m`), and the setter is only sent on
  `YES`. The populated-list crash is reached only by a direct caller of the public
  setter. It becomes live again when cloud is re-enabled or a caller swaps
  coordinators. Priority: latent, not P1.
- **Pinned by:** `MADFilesControllerTests`
  `-testSettingANewCoordinatorStopsTheOldOneAndStartsTheNewOne`, which can only
  exercise the empty case — the populated case terminates the test process. The
  test's header comment records it.
- **Fix sketch:** map the URLs to `MADMetaData` first
  (`-fileInfosByMappingURLs:` already exists at `.m:584`), or have the method take
  the tracked objects directly.

### `MADFilesController` accepts and ignores `sortComparator`
- **Status:** Quirk (left as is)
- **Where:** `MADFileManager/Source/MADFilesController.m:154-174`
- **Behavior:** `-initWithFileCoordinator:delegateQueue:sortComparator:` never
  stores or calls the block. Both class factories pass a file-static
  `sortComparator` (`.m:53`), and the controller's own ordering is
  `finderSortWithLocale` by `fileSystemName` (`.m:495-501`).
- **Why it matters:** A caller passing a comparator gets no warning and no effect;
  the parameter is a lie in the initializer's signature. The finder ordering is
  what the browser actually wants, so the block is dead weight rather than a wrong
  result.
- **Pinned by:** `MADFilesControllerTests -testTheSortComparatorArgumentIsIgnored`
  (a comparator that would keep the reverse order makes no difference).

### `+[MADFilesController getFileStorageLocationsForUbiquityIdentifier:…]` crosses its two URLs
- **Status:** Open (latent; found by test 2026-10-06)
- **Where:** `MADFileManager/Source/MADFilesController.m:136-137`
- **Behavior:** The completion block's parameters are `(cloudAvailable,
  documents, data)`, but the non-cloud branch answers
  `documents = [MADURLFactory newURLForLocalDataDirectoryForGroupIdentifier:…]`
  (the **Data** directory) and
  `data = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:…]`
  (the **Documents** directory).
- **Why it matters:** Latent today only because the sole caller —
  `MADFileLocationManager -setupFileStorageLocationsForCloud`
  (`MADExplorer/…/MADFileLocationManager.m:223`) — declares both as `__unused`. The
  first caller that trusts the labels gets the wrong directory.
- **Pinned by:** `MADFilesControllerTests
  -testStorageLocationsWithoutCloudAnswerLocalDirectories`.

### `MADLocalFileCoordinator` drops the removal when the last matching file goes away
- **Status:** Quirk (left as is — the guard predates the tests)
- **Where:** `MADFileManager/Source/MADLocalFileCoordinator.m:251`
- **Behavior:** `-processChangeToLocalDocumentsDirectory` wraps the whole
  insert/remove comparison in `if (localListURLs.count > 0)`. With no matching
  files left in the directory, no delegate callback is sent at all — not even for
  the removals that just happened. The coordinator also leaves
  `currentLocalContents` at its old value in that case.
- **Why it matters:** A browser that empties the document store this way is told
  nothing; the next refresh with any file present reports the removals then. It is
  the mirror of the `removeFileAtURL:` swap above: removals are the fragile path.
- **Pinned by:** `MADLocalFileCoordinatorTests
  -testRefreshIsSilentWhenTheLastMatchingFileIsGone`.

### `MADCloudFileCoordinator -init…` writes `_documentsDirectory` through a weak self — SIGSEGV
- **Status:** Open (found by test 2026-10-06; not fixed)
- **Where:** `MADFileManager/Source/MADCloudFileCoordinator.m:74-79`
- **Behavior:** The initializer resolves the iCloud Documents directory
  asynchronously and assigns it with direct ivar access:

  ```objc
  MADCloudFileCoordinator __weak *wself = self;
  dispatch_barrier_async(self.documentsDirectoryQueue, ^{
      MADCloudFileCoordinator *sself = wself;
      sself->_documentsDirectory =            // objc_storeStrong(&nil->_documentsDirectory, …)
          [MADFileUtilities newURLForCloudDocumentsDirectoryForUbiquityID: identifier];
  });
  ```

  There is no nil check, and the assignment is an ARC store through
  `&sself->_documentsDirectory`.
- **Why it matters:** Any `MADCloudFileCoordinator` that is released before the
  queued barrier block runs crashes on that block: `EXC_BAD_ACCESS (SIGSEGV)
  KERN_INVALID_ADDRESS at 0x10` in
  `__80-[MADCloudFileCoordinator initWithPredicate:identifier:firstQueryUpdateHandler:]_block_invoke`.
  Building a cloud coordinator and letting it deallocate promptly — which is what
  the factory does for any short-lived caller — is enough.  The coordinator is
  normally retained by `MADFilesController` for the life of the browser, which
  hides it.
- **Reachability (2026-11-28):** unreachable in the shipping build today.
  `+isCloudDesired` returns `NO`, and `MADFileCoordinator` builds a cloud
  coordinator only for `MADAppStorageCloud` (`MADFileCoordinator.m:54,74`). No
  in-tree path selects cloud storage now: the storage prompt is gated on cloud
  availability, and a persisted Cloud option is demoted to `NotSet` before the
  controller is configured. Only the tests that construct a coordinator directly
  reach the SIGSEGV. Priority: latent, not P1.
- **Fix sketch:** `if (sself == nil) return;`, or capture `self` strongly in the
  init block (the block is a one-shot assignment; there is no cycle to keep).
- **Pinned by:** the crash report above.  `MADCloudFileCoordinatorTests`,
  `MADFileCoordinatorTests`, and `MADFilesControllerTests` all keep every cloud
  coordinator alive and drain `documentsDirectoryQueue` before releasing it
  (`-tearDown`), which is the workaround, not the fix.

### `MADDirectoryMonitor` swallows a failed start, and logs a multi-flag event as untracked
- **Status:** Quirk (left as is — logging and a silent no-op only)
- **Where:** `MADFileManager/Source/MADDirectoryMonitor.m:52`, `:73-96`
- **Behavior:** (1) `-startMonitoring` on a path that cannot be opened
  (`open(2)` fails, `.m:52`) returns without a source or an error — the monitor
  silently never observes anything. (2) The event handler switches on the raw
  `dispatch_source_get_data` bitmask, so an event carrying more than one flag
  (`WRITE|EXTEND`, common) falls through to `default` and logs "Untracked event."
  The delegate is still called.
- **Why it matters:** (1) is a setup error that will look like "the browser does
  not refresh"; (2) only costs a misleading log line.
- **Pinned by:** `MADDirectoryMonitorTests`
  `-testStartMonitoringAMissingDirectoryIsANoOp` and
  `-testObservesAChangeInTheMonitoredDirectory`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADMetaData -fileSystemFileCreationDate` / `-fileSystemContentChangeDate` return `NSData` not `NSDate`
- `MADMetaDataLocal` downloading-status reports "current" but the derived flag says NO
- `MADFileInfo -isEqual:` has no matching `-hash` override
- `MADDirectoryMonitor`'s cancel handler dereferences a nil owner — SIGSEGV on dealloc
- `MADLocalFileCoordinator -removeFileAtURL:` reports the removal as an update
- `MADLocalFileCoordinator -documentsDirectory` has no setter
- `MADFilesController` gates the renaming failure on the removing callback

## MADExplorer

> MADExplorer is almost entirely UI (collection-view cells, data sources, view
> controllers), which a logic test bundle cannot exercise. Its only non-UI logic
> is `MADStandard`, the file-size formatter below.

### `MADStandard -standardStringForFileSize:` uses decimal megabytes
- **Status:** Confirmed (quirk) — **left as is** (decimal MB is the house
  convention; the live tests pin `1.049 MB` for 2^20 bytes)
- **Where:** `MADExplorer/MADExplorerTests/MADStandardTests.m`
- **Behavior:** The scale is `1000000.0` (decimal MB) rather than `1048576.0`
  (binary MiB), so a `2^20`-byte file is reported as `1.049 MB` instead of
  `1.000 MB`.
- **Why it matters:** The number shown next to a file in the explorer won't match
  the binary megabytes that Finder / `NSFileManager` report.

### `MADStandard -standardStringForFileSize:` has no byte/kB fallback
- **Status:** Quirk — **left as is** (a file under ~500 bytes shows `0.000 MB`,
  pinned by `testTinyFileReportsZero`)
- **Where:** `MADExplorer/MADExplorerTests/MADStandardTests.m`
- **Behavior:** Any file under ~500 bytes formats as `0.000 MB`.
- **Why it matters:** Tiny example reports/documents show `0.000 MB` in the
  explorer rather than a byte or kilobyte figure.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The document-browser thumbnail stayed blank after the viewer rewrote it
- `MADStandard -standardStringForFileSize:` has dead code with a latent throw
- `MADStandard` hides `+standardStringForDouble:` / `+standardStringForUnsignedLong:`
- `MADOpenDocumentManager -removeDocumentWithUrl:` removed `self.openUrl` instead of `url`
- `MADThumbnailView` loaded thumbnails at `DISPATCH_QUEUE_PRIORITY_BACKGROUND` and blocked on `dispatch_sync(dispatch_get_main_queue(), …)`

## MADSqlite3

The `MADDataTypeUnknown → String`/`TEXT` coercions in `MADDatabaseSqlite3` are
intentional fallbacks and are covered by tests. One defect in this framework was
found by inspection rather than by a test and is recorded under "Already fixed
(for reference)": eight call sites passed a variable to `sqlite3_mprintf` as the
format string. The first two below were found while writing the write-port test
that proves the driver is decoupled from `MADDataTable`; the third was found by
the ingest benchmark, which is also what measures it. The fourth was found while
inventorying the static-library build for the CLI work, and is the only one here
that changed a file the application writes. The fifth took the application down and
was found from a crash log; it is the one entry here that is a crash rather than a
wrong answer.

### BUG-082 — SQLite table-kind verification fallback conflates arbitrary pragma preparation failure with unsupported runtime and can accept a virtual table
- **Component:** `MADSqlite3` published result-table schema verification (`+verifyResultTableSchema:tableName:columnNames:logicalColumnTypes:error:`)
- **Status:** Investigate (source-level behavior and fallback predicate reproduced with SQLite; no runtime reproducer through MAD on the shipped bundled SQLite 3.53.3, which supports `pragma_table_list`; missing proof includes a MAD-level fault-injected/older-SQLite reproducer)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m:3190-3275` (`SELECT type, wr FROM pragma_table_list ...` prepare failure sets `tableListUnsupported = YES` at `:3222`; fallback at `:3225-3265` queries `sqlite_master` for `type IN ('table','view')` and probes `SELECT rowid FROM "<table>" LIMIT 0` at `:3254`).
- **Evidence:** Source walk: every `sqlite3_prepare_v2` failure for the `pragma_table_list` query (not only a syntax/unknown-pragma error from an older SQLite) sets `tableListUnsupported`; only step/finalize failures return an execute error. The fallback treats `sqlite_master.type = 'table'` as an ordinary table and uses a rowid prepare probe. A Python `sqlite3` predicate check on SQLite 3.55 showed an FTS5 virtual table has `sqlite_master.type='table'` (`CREATE VIRTUAL TABLE ...`) and `SELECT rowid FROM "ft" LIMIT 0` succeeds, while `pragma_table_list` reports `virtual`; `WITHOUT ROWID` is still refused by the rowid probe (no such column). R1.0B recorded that the older-SQLite fallback path is source-reviewed only and the bundled SQLite 3.53.3 exercises the primary path. The primary path refuses virtual, shadow, `WITHOUT ROWID`, generated/hidden and explicit rowid-alias tables.
- **Impact:** If `pragma_table_list` preparation fails for a reason other than an older SQLite (for example a transient prepare failure, OOM or damaged schema), or if a host links a SQLite older than 3.37, the fallback may accept a virtual result table that the primary path refuses, and an arbitrary prepare failure is misclassified as an unsupported feature rather than an execute failure.
- **Next decision / missing proof:** Distinguish genuine unavailability of `pragma_table_list` (older SQLite/`no such table-valued function`) from other prepare failures (return an execute error), and make the old-runtime fallback sound (for example reject `CREATE VIRTUAL TABLE` in `sqlite_master.sql` or refuse unsupported old SQLite); add an explicit runtime/fault-injection test and document the limitation until corrected. Related: `DEBT-017`, `MAD_RESULT_INTEGRITY.md` §6 R1.0B validation architecture.

* BUG-062 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADSqlite3).

* BUG-063 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADSqlite3).

* BUG-112 — fixed 2026-12-31: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADSqlite3).

### `MADDatabaseSqlite3 +databaseResultValueCast:…` frees sqlite's own text pointer
- **Status:** Confirmed (latent -- no callers in-tree)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m:1288` and `:1313`
  (`free((char *)text)` on the pointer `sqlite3_column_text` returned)
- **Behavior:** The pointer sqlite3 hands back belongs to the statement and stays valid
  only until the next step/reset/finalize; freeing it corrupts the allocator (and
  sqlite's own buffer bookkeeping) rather than doing anything useful.  The untyped
  sibling `+databaseResultValue:columnNumber:` -- the hot path -- does not free.
- **Why it matters:** The method is public but has no callers today, so this is latent;
  the first caller that reads a text column through it gets heap corruption.
- **Test:** none for the text-family branches, deliberately: the failure mode is memory
  corruption.  `MADDatabaseSqlite3ResultValueTests` covers the numeric, blob and
  null/unknown branches, which are safe.

### `MADDatabaseResultValue` is a dead near-copy of MADDatabaseSqlite3's factories
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MADSqlite3/Source/MADDatabaseResultValue.m` (in no target's Sources
  phase), versus `MADDatabaseSqlite3.m:1206-1319`
- **Behavior:** The file implements the same two result-value factories as the live
  MADDatabaseSqlite3 class methods (minus the stray `free`), but it is in no target, so
  the class is in no binary -- a test that imports the header fails at link with
  "Undefined symbol: _OBJC_CLASS_$_MADDatabaseResultValue" (verified).  Its
  `-copyWithZone:` also throws unconditionally while the header advertises
  `<NSCopying>`.
- **Why it matters:** A reader can pick the dead file as the place to fix result
  reading and watch their fix never link; the two copies have already drifted (the
  `free`).  Deleting one and keeping the other is the real fix.
- **Test:** none possible -- the class is not linked.  `MADDatabaseSqlite3ResultValueTests`
  covers the live copies.

### `MADArrayCachingEnumerator` is in no target
- **Status:** Quirk (dead file -- left as is)
- **Where:** `MADSqlite3/Source/MADArrayCachingEnumerator.m` (in no Sources phase; the
  header says so itself)
- **Behavior:** The header is in the project and declares an `NSEnumerator` over a cache
  URL; the implementation is not compiled anywhere, so the class is in no binary and
  cannot be linked against.  The header's comment calls it unfinished and asks for
  investigation.
- **Test:** none possible -- like `MADDatabaseResultValue`, the class does not exist at
  link time.  Verified with `MADArrayCachingEnumerator.m in Sources` == 0.


### BUG-024 — SQLite DATE/DATETIME/TIME/TIMESTAMP columns are imported as Number and truncated
- **Component:** MADSqlite3 schema import and value conversion; shared classic cache binding; Viewer/PDF/CSV presentation
- **Status:** Confirmed (open; UX.2B research 2026-12-18; no production type change)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`+dataTypeForNativeType:` :591-634, `databaseResultValue` :135-141/2477-2499, `sqlite3NativeType:` :2604-2614), `MADAPI/Source/MADDatabaseDataBinding.m` (:579-594), `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3Tests.m:105-142`, and `MAD/Source/rptq/RptqDocumentElement+Extras.m` (:881-936).
- **Reproducer:** Chinook `Invoice.InvoiceDate` is declared `DATETIME`; native SQLite returns `2013-03-10 00:00:00` for InvoiceId 348. `+dataTypeForNativeType:` falls through to `MADDataTypeNumber` for declared `DATE`/`DATETIME`/`TIME`/`TIMESTAMP`/`BOOLEAN`/`NUMERIC`/unknown types. On the classic query path the driver reads the TEXT value faithfully, then cache binding coerces the string with `doubleValue` to `2013.0`; the NUMERIC cache column stores integer `2013`, and Viewer, PDF and CSV show `2013`. Native read-only SQLite returns the full timestamp. The same loss occurs on a newly imported schema and a previously saved report; the MADQL flat path refuses the unrepresentable text with `E_UNREPRESENTABLE` instead of truncating (control). Typed `MADDataTypeDate`/`Time`/`DateTime`/`TimeStamp` cache bindings store epoch `NSNumber` doubles as TEXT and reopen as epoch text (see `BUG-028`).
- **Evidence:** UX.1 screenshots/PDF/CSV and read-only SQLite verification; UX.2B fixture probes (`grouped-run`, `temporal-out`, native reference) and source anchors. UX.2B probes also confirmed type loss at schema import, cache write/read, and rendering, and that formatting cannot recover discarded source values. Stage 3E.3A synthetic `sales` fixture at base `6002a15e1` confirmed `DATE`/`DATETIME`/`TIME`/`TIMESTAMP` classic results `2024`, `3`, `23`, `0`, `12` in result and Mac Viewer (`out/ordinary_sales.*`, `native/screenshots/mac-viewer-ordinary-sales.png`), while modern MADQL refuses the same column with `E_UNREPRESENTABLE` (`out/modern_sales.*`), and typed temporal literals persist epochs/epoch text while display changes with host `TZ` (`REPORT.md` §3).
- **Impact:** Silent data loss and wrong displayed/exported dates for SQLite temporal columns; ordering/grouping/join/filter semantics inherited from the stored representation are unreliable.
- **Next decision / missing proof:** Owner decision on the versioned temporal/logical-type contract in `DESIGN-008`; no type conversion or cache migration is performed in UX.2A. Preserve existing documents and caches until an approved migration; safe immediate refusal/display work is scoped there. Related: `DESIGN-003`, `BUG-028`, `BUG-031`.

### BUG-031 — SQLite invalid UTF-8 text becomes NULL and typeless/NUMERIC values are reinterpreted
- **Component:** MADSqlite3 untyped result fetch and SQLite affinity handling
- **Status:** Confirmed (fixture and source inspection; open)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (:135-141 `MADSQLiteResultText`, :608-611 typeless branch, :1543-1557, :2491-2493); `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m:1133-1178`.
- **Reproducer:** A synthetic SQLite fixture row with invalid UTF-8 TEXT (`696E76616C6964FF75746638`) came back as `null` from `mad run` and `mad result` and blank in CSV with no error because `MADSQLiteResultText` returns nil and callers substitute `[NSNull null]`. An empty declared type imports as `MADDataTypeBlob`, so numeric values `5`/`7.5` became binary `"5"`/`"7.5"`; a `NUMERIC`/`DECIMAL` column with a literal larger than binary64 precision was already approximated by SQLite affinity before MAD read it (`1.2345678901234569e+27`). Embedded NUL and empty UTF-8 are preserved by the live SQLite helper; malformed text in a Number column is refused by MADQL flat execution but classic Number binding can coerce non-exact text through `doubleValue`.
- **Evidence:** Stage 3E.3A synthetic fixture at base `6002a15e1` confirmed invalid UTF-8 `a…FF…b` returns historical NULL but embedded NUL and empty text are preserved (`a\0b` distinct from NULL and `""` in SQLite/PG); typeless imports Blob, NUMERIC affinity approximates before MAD, and malformed `12abc` is refused on the modern Decimal path (`E_UNREPRESENTABLE`) while classic Number coercion remains a risk (`out/exact*`, `REPORT.md` §5).
- **Impact:** Invalid UTF-8 is silently lost as SQL NULL; typeless and NUMERIC columns can be mis-typed or approximated; classic and MADQL paths disagree on malformed values.
- **Next decision / missing proof:** Owner chooses refusal versus lossless bytes for invalid UTF-8 and typeless/NUMERIC policy under `DESIGN-003`/`DESIGN-008`; do not infer types from first-row values; add fixture tests before changing behavior. Related: `BUG-024`, `DESIGN-003`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADDatabaseSqlite3` opened source databases with `SQLITE_OPEN_CREATE` and tripped `NSAssert` on a missing directory, or created a 0-byte `.sqlite3` file with no tables
- `MADDatabaseSqlite3` called `-endBulkInsert` unconditionally on zero-row `SELECT`s, raising `cannot commit - no transaction is active`
- `MADArrayCaching` could build a cache URL from an empty identifier
- `MADDataTableFast` passed possibly-nil values into paths that raise
- `MADQueryCacheAddRow` built its placeholder list with `strcat`
- `fieldsForTable:` ran the tables query and returned tables as fields
- `connectWithConnection:credentals:connectionError:` returned nil after connecting
- `MADDataTableFast` stored an absolute cache URL that a container change invalidates
- `MADDataTableFast` left its row counter stale after an in-memory drop or delete
- `MADDataTableFast -deleteAll` built its query with the wrong initializer
- `The cache's ORDER BY ignores column types, so text keys sort binary`
- The bulk-insert row loop held the whole result set in autoreleased memory
- The SQLite engine was compiled with one of the twenty options the build script declared
- `MADArrayCaching -isEmpty` and `-count` were wrong for an empty cache
- `MADDataTableFast`'s read transactions crash without a selects database
- `MADDataTableFast -whereClauseForGroupKeys:` indexes past the sort descriptors

## MADBarcodes

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADBarcode -drawInRect:` doubles `rect.origin` when `self.center` is `YES`
- MADBarcode's type-name dictionary has a duplicate key
- Two symbology classes initialize with another class's type
- `MADBarcodeInternationalStandardBookNumberIsbn +type` calls itself
- `MADBarcode`'s NSCoding round trip loses everything
- `MADBarcode -drawInRect:` copies user input into `primary[128]` unchecked

### `MADBarcodeView` is the framework's one manual-retain-release file
- **Status:** Quirk (left as is)
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcodeView.m` (compiled with
  `-fno-objc-arc`), `MADBarcodeViewTests`
- **Behavior:** The project is ARC, but this one file keeps a `-dealloc` that releases
  `_barcode` and calls `[super dealloc]`, so it must stay `-fno-objc-arc`.  Its
  `-initWithFrame:` asserts "Don't you dare!", and `UIView -init` forwards there, so the
  view is only constructible from a storyboard (`-initWithCoder:`); a logic test cannot
  build one, which is why `MADBarcodeViewTests` pins the constructor contract and the
  property's declared storage instead of behaviour.
- **Test:** `MADBarcodeViewTests testProgrammaticConstructionIsRefused` and
  `testBarcodePropertyIsAnInstanceOfMADBarcode`.

### BUG-004 — Barcode decimal payloads lose scale and vary with locale
- **Component:** MAD / barcode element payload conversion
- **Status:** Confirmed (canonical mode merged in PR #121, base `36e0b2612`; legacy lossy behavior remains intentionally documented in `DESIGN-001` for existing documents)
- **Where:** `MAD/Source/MADDocumentObjectDataReferenceBarcode.m -formattedStringForValue1:`, `-formattedStringForValue2:`, `MAD/Source/MADPrintPageElementBarcode.m`, `Linux/Tests/MADBarcodeExportTests.m` (legacy characterization plus canonical policy tests), `MAD/MADTests/MADBarcodeExportTests.m`, and `CLI/Tests/run-elements-3e2b-tests.py`.
- **Evidence:** Characterization pins a `DECIMAL(38,2)` `NSDecimalNumber` `10.50` reaching the encoder as `11` because conversion calls `formattedString:forValue:` without the source field's scale and the default `decimalCount` 0 rounds at scale 0. String `10.50` and leading zeros (`000123`) survive; NULL/empty produce blank; enabling numeric formatting with `de_DE` puts `1.234,50 €` in the payload while `en_US` yields `$1,234.50`. On `feat/mad-elements-3e2b`, canonical mode (`MADBarcodePayloadModeCanonical`, default for new barcodes created through authoring/factory paths) encodes exact typed values: declared-scale decimals keep scale (`10.50`, `10.500`), exact integers use plain base ten, strings are verbatim including leading zeros/whitespace/non-ASCII, `10.505` at scale 2 refuses as lossy, missing scale/unsupported types/approximate floats refuse with structured errors, configured SQL NULL suppresses the entire symbol, and human-readable labels remain separately formatted. Unmarked legacy elements keep the historical path; upgrade is explicit per element with a warning that `10.50` previously became `11`, Cancel and undo; documents using canonical barcodes carry capability `barcode-canonical-payload` so older readers refuse rather than silently reinterpret.
- **Impact:** Legacy documents remain byte-compatible and old readers open legacy-only documents; new and explicitly upgraded canonical documents no longer change encoded data with locale or drop declared decimal scale. Legacy mode remains intentionally lossy for existing documents until the user explicitly upgrades.
- **Next decision / missing proof:** Reconciled after the PR #121 merge: new/upgraded canonical documents are fixed and existing legacy documents stay intentionally lossy until explicitly upgraded; `DESIGN-001` records the approved opt-in policy and the implementation is documented in the [Stage 3E.2B implementation record](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#stage-3e2b-implemented-elements-cancellation-and-payload-policy).


## MADMySQL


### BUG-029 — MySQL fetch drops unsigned, BIT-width and temporal semantics
- **Component:** MADMySQL fetch and type conversion
- **Status:** Confirmed (partially fixed; BIT safety correction merged in PR #128 at master `a28e3afaf`; unsigned, temporal and embedded-NUL mapping remain open; separate source-level memory-safety finding remains for private security triage)
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m` (:265, 733-790, 812-886, 1123-1130); existing protocol/live tests in `MADMySQL/MADMySQLTests/MADMySQLTests.m`, `MADMySQL/MADMySQLTests/MADMySQLLiveTests.m`.
- **Evidence:** (observed incorrect values, confirmed live at base `6002a15e1`) `is_unsigned` is ignored in result conversion and integer types are read through signed C types, so unsigned values above the signed limit wrap or become negative: unsigned 8/16/32/64 max read `-1` (2^63 `-9223372036854775808`), while `MEDIUMINT` 16,777,215 and 8,388,608 stayed positive. `MYSQL_TYPE_BIT` maps to Boolean and returns incorrect values for multi-byte/bit patterns: `BIT(16)=1`→`False`, `BIT(9)=1`→`True`, `BIT(16)=256`/`BIT(9)=256`→`True` (bitmask/numeric value lost). Blob-ish text decoding uses `initWithUTF8String:` (embedded NUL truncation) and empty TEXT/TINYTEXT/BLOB became NULL. `MYSQL_TYPE_TIME`/`TIME2` ignore `MYSQL_TIME.neg` and `second_part`, and put duration hours above 23 into calendar date components; `DATETIME`/`DATETIME2` ignore microseconds and assume UTC; `TIMESTAMP` ignores fractions and the session zone: `03:04:05.123456`→`03:04:05`, `-01:30:00.500000`→`01:30:00`, `-838:59:58.000001`→`22:59:58`, `838:59:58.123456`→`22:59:58`, DATETIME `…01:30:00.123456`→`2024-03-10T01:30:00Z`; TIMESTAMP(0) `2024-03-10T07:30:00Z` works while TIMESTAMP(6) fractional returns NULL; DECIMAL(38,10)/(18,4) exact, DECIMAL(65,30) explicit `E_SOURCE`; VARCHAR NUL/empty preserved. Earlier live samples also showed `2026-01-02 03:04:05` as epoch text `1767323045.0` rendered in New York. The safe exact Decimal refusals remain intact. Evidence: `out-live/live-results.json`, private `REPORT.md` §3. **Classification/security:** the BIT conversion path also has a source-level memory-safety finding; it is distinct from the observed wrong values and was not validated with runtime memory diagnostics. Report/triage it through the private security process in `SECURITY.md` (private advisory, no public exploit detail); details are retained in the private Stage 3E.3A security note, not here.
- **Impact:** MySQL reports can silently show wrapped/negative integers, wrong Boolean/BIT values, truncated text at NUL, and shifted or duration-incorrect times; schema type loses unsigned information. The separate source-level memory-safety item needs priority private triage and containment.
- **Next decision / missing proof:** Owner decides unsigned/currency and temporal mappings under `DESIGN-008`; immediate next production assignment should route the BIT memory-safety finding through the private security process and prioritize safe containment (bounds/length handling or explicit refusal) before broader BIT typing work; add live adversarial probes for unsigned limits, `BIT(9+)`, fractional TIME/DATETIME, zone variants and embedded NUL before implementing exact/refuse policy. Related: `BUG-024`, `BUG-028`, `BUG-030`, `BUG-031`.
- **Now:** Partially fixed on the PR head: `MADMySQLFetch+DataTable.m` validates each result column's bit width from `MYSQL_FIELD.length` before creating the table or fetching rows, reads `BIT(1)` into a bounded one-byte buffer preserving 0, 1 and SQL NULL, refuses `BIT(M)` for M > 1 before acquisition with `MADMySQLFetch` error 4535 naming the column and width, refuses invalid/truncated `BIT(1)` bytes with error 4536, and leaves the session reusable for retry; neither error echoes raw values or credentials. The wide-BIT buffer uses `ceil(M/8)` bytes with bounds checks. Unsigned integer conversion, temporal semantics and embedded-NUL text mapping remain open under `DESIGN-008`/`DESIGN-003`, and the separate sensitive source finding is not closed here.
- **Test:** `MADMySQL/MADMySQLTests/MADMySQLLiveTests.m` and Linux/Windows ports (`testBitOnePreservesFalseTrueAndNullAndRefusesWiderWidths`); Apple live MADMySQL suite 131 tests passed 0 skipped against a disposable local MySQL container, GNUstep build/tests compile and skip without a server. Source/bounds review and live synthetic checks executed; the corrected BIT live test also passed under AddressSanitizer (`-enableAddressSanitizer YES`, `MADMySQLLiveTests/testBitOnePreservesFalseTrueAndNullAndRefusesWiderWidths`), with no sanitizer report.
- **Commit:** `610e5d31b133f5d9902ddbedab2bbb24b851a9de` (partial; PR head code commit).


*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-018 — Documented flat MADQL source-local ORDER BY is refused on MySQL (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))


Covered by an offline suite (`MADMySQLTests.m`) plus a live suite
(`MADMySQLLiveTests.m`) that runs against the development instance in
`DEVELOPER.md`. The live suite is the only way to reach `MADMySQLConnection`,
`MADMySQLFetch` and `MADMySQLFetch+DataTable`, which are thin wrappers over
libmysqlclient; it skips rather than fails when no server is reachable.

### `MADMySQLInsert -execute` reports `ULONG_MAX` rows for a duplicate it ignored
- **Status:** Quirk (left as is)
- **Where:** `MADMySQL/Source/MADMySQLInsert.m:110-126`
- **Behavior:** With `ignoreDuplicateErrors` set, a failed `mysql_stmt_execute` is
  swallowed and the code goes straight on to read `mysql_affected_rows`, which answers
  `(my_ulonglong)-1` for a statement that did not run.  `affectedRows` therefore comes
  back as 18446744073709551615 rather than 0.
- **Why it matters:** The flag exists so an insert can be "fire and forget"; a caller
  that logs or accumulates `affectedRows` will add a number larger than the row count of
  the universe.  No in-tree caller reads it after an ignored duplicate.
- **Test:** `MADMySQLLiveTests testInsertRejectsADuplicateKeyUnlessToldToIgnoreIt`
  asserts the value exactly, so a future fix to 0 fails the test rather than passing
  silently.

### `MADMySQLTruncate`'s factories skip the nil-connection check the other DML classes make
- **Status:** Quirk (left as is)
- **Where:** `MADMySQL/Source/MADMySQLTruncate.m:30-40` against `MADMySQLInsert.m:44-50`,
  `MADMySQLUpdate.m:43-50`, `MADMySQLDelete.m:28-34`
- **Behavior:** `MADMySQLInsert`, `MADMySQLUpdate` and `MADMySQLDelete` all raise
  `MADMySQLException` from their factories when handed a nil connection; the two truncate
  factories do not, and hand back an object that fails at `-execute` instead.
- **Why it matters:** A caller that checks for a raise (or relies on the factory to
  refuse) gets an object rather than a diagnosis.  Harmless today — nothing in-tree
  passes nil — but the four classes should behave the same way.
- **Test:** `MADMySQLTruncateTests testFactoryAcceptsANilConnection`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADMySQLConnection`'s transaction toggles crashed on a connection with no handle
- `MADMySQLConnection +connectToServer:error:` wrote through a NULL error pointer
- `MADMySQLFetch+DataTable` read an uninitialised `MYSQL_BIND` in its default case
- `MADMySQLFetch+DataTable`: no non-SELECT statement could ever execute
- `MADMySQLFetch+DataTable`: row loop spun forever on a fetch error
- `MADMySQLFetch+DataTable`: `MYSQL_TYPE_INT24` (MEDIUMINT) read 4 bytes as 8
- `MADMySQLFetch+DataTable`: bind and execute failures were never reported
- `MADMySQLFetch+DataTable`: `MYSQL_TYPE_NULL` left its out-parameters uninitialized
- `MADMySQLFetch+DataTable`: bindings and statement leaked on the error paths
- `MADMySQLFetch`: `mySQLTypeForType` returned wrong names for three types
- `MADDataTypeMySQL` mapping is lossy for three types
- `MADMySQLFetch+DataTable` comment claims SMALLINT/MEDIUMINT/BIT are unsupported
- `The fetch corrected a column's type from its first row`
- A backslash in a MySQL literal is an escape character, so ANSI quoting alone is wrong
- `MADMySQLUpdate -execute` raises an out-of-bounds string exception instead of its own error
- `MADDatabaseMySQL -closeConnection:` and `MADMySQLConnection -dealloc` both `mysql_close` the handle

## MADTds

### MADTds publishes FreeTDS's headers as-is, so one quoted include remains
- **Status:** Not ours -- the header is third-party; recorded rather than changed.
- **What:** `sybdb.h`, shipped from `Compressor/library/freetds/include/`, includes
  `tds_sysdep_public.h` with a double-quoted include (`:31`), which
  `-Wquoted-include-in-framework-header` reports because MADTds republishes the header as
  part of its public module.  Every first-party public header was converted to
  angle-bracket includes in the warning sweep; this one was left because the file is
  FreeTDS's, and `THIRD_PARTY_LICENSES.md` already records that the shipped copy is
  modified -- which carries its own LGPL notice obligation.
- **If it should ever go:** patch the copy the Compressor recipe installs for the
  framework, leaving the build copy untouched.  That is a licence-notice change, not a
  warning fix.
- **Where:** `Compressor/library/freetds/include/sybdb.h:31`.

### MADTds's build carries an unsandboxed-script advisory
- **Status:** Intentional -- documented; it cannot be fixed without breaking Compressor.
- **What:** Xcode warns "tasks in 'Copy Headers' are delayed by unsandboxed script
  phases; set ENABLE_USER_SCRIPT_SANDBOXING=YES".  Every project with a Compressor
  "Ensure Libraries" phase carries it.  Sandboxing is off deliberately: the phase runs
  `Compressor/build.sh`, which writes into `Compressor/library/`, outside any script
  sandbox.
- **Note:** the companion warning -- "will be run during every build because it does not
  specify any outputs" -- was cleared by marking those phases `alwaysOutOfDate`.  The
  script is a manifest check that is meant to run every build, and it skips rebuilding
  when the libraries are current, so this documents intent rather than changing it.
- **Where:** the six projects with the phase: MAD, MADBarcodes, MADMySQL, MADSqlite3,
  MADTds, MAD Designer.

### `MADTdsDb` leaks its login record and can execute on a NULL process
- **Status:** Open -- found by inspection during the 2026-10-17 warning pass; recorded, not
  changed.
- **Where:** `MADTds/MADTds/MADTdsDb.m:79` (`dblogin()`), `:94-105` (the `dbopen`/`dbuse`
  failure paths), and `:111-151` (`-executeQuery:`).
- **Behavior:** The `LOGINREC *login` returned at `:79` is never passed to `dbloginfree()`,
  not on the `dbopen` failure, not on the `dbuse` failure, and not after a successful
  connect. Separately, `-executeQuery:` hands `self.dbProcess` to `dbcmd`, `dbsqlexec`,
  `dbresults` and the row accessors without checking it for NULL, and `-connect` can leave
  it NULL.
- **Why it matters:** Each connection attempt leaks a login record. A query issued before a
  successful `-connect`, or after one failed, dereferences NULL inside freetds instead of
  failing cleanly.
- **Test:** none -- MADTds ships no test target; it is exercised through `MADTdsClient`.
  Both paths need a driver-level test before a fix.

## MADTdsClient

Covered by an offline suite (`MADTdsClientTests.m`, 47 tests) plus a live suite
(`MADTdsClientLiveTests.m`, 29 tests) that runs against the local SQL Server 2022
instance in `DEVELOPER.md` (`127.0.0.1`, `sa`, `AdventureWorksLT2022`). The live
suite is the only way to reach `-connect:andPassword:error:`,
`-getTablesFromConnection:error:`, `-fieldsForTable:connection:error:` and
`-runSQL:onDataTable:fieldKeys:process:error:`, which are thin wrappers over freetds;
it skips rather than fails when no server is reachable.

### `-runSQL:onDataTable:fieldKeys:process:error:` closes the connection it was given
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1648`
- **Behavior:** `dbclose(dbconn)` runs on every exit path, including the success
  path, on a `DBPROCESS` the caller opened. The read paths
  (`-getTablesFromConnection:error:`, `-fieldsForTable:connection:error:`) have
  their `dbclose` calls commented out; this one does not.
- **Why it matters:** Two consequences, both fatal:
  - A caller that closes the connection it opened double-frees inside freetds.
    The live suite reproduced this before it was worked around —
    `dbstring_free → dbclose → -[MADDatabaseSQLServer closeConnection:]`,
    `SIGSEGV`. `-executeQuery:withDataTable:andError:` never closes its
    connection at all, so it leaks rather than crashing; `-getTables:` does
    close, and would crash.
  - Only one statement can ever be run per connection, which defeats the
    `-runSQL:` contract and makes `-getTables:`'s own `dbclose` at line 291
    (legitimate there, because that method opens its own connection) the odd
    one out.
  - Locked down by `testEachStatementNeedsItsOwnConnection`, which pins the
    one-statement-per-connection pattern the defect forces.
- **Caller analysis (2026-10-01): load-bearing — do not remove the `dbclose`.**
  Every caller was written assuming `-runSQL:` consumes the process it is
  handed: `MADOperationRefresh.m:80-122` and
  `-executeQuery:withDataTable:andError:` each open one process, run one
  statement, and never close it themselves. Deleting the `dbclose` because it
  "double-frees" would instead leak a `DBPROCESS` per query. The contract is
  ugly but every caller is correct against it. An inline comment now records
  this at the call site; changing it requires first giving those callers
  explicit ownership and a close of their own.

### `-sqlSampleDataForField:andTable:` bypasses the base class's clause builders
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1680`
- **Behavior:** The override hardcodes `SELECT DISTINCT TOP 511 ...` instead of
  composing `-selectPart` / `-selectPartWithLimitedResults:` and calling
  `-sqlAggregateFunctionLength` the way the base class does. It works, and it
  is the reason SQL Server sample data does not emit the base class's invalid
  `LIMIT 511;`, but the two paths will drift.
- **Why it matters:** Nothing is broken today; noted so the duplication is not
  mistaken for the base implementation.
- **Caller analysis (2026-10-01): load-bearing — do not "deduplicate".** The base
  implementation in `MADAPI/Source/MADDatabase.m` hardcodes `LIMIT 511;` into its
  format string and never goes through `-sqlLimitClause`, so SQL Server's empty
  limit clause cannot neutralise it. Composing the base implementation would emit
  invalid T-SQL. An inline comment now records this at the source.


### BUG-030 — SQL Server fetch returns NULL for binary/uniqueidentifier and loses MONEY/date-time precision
- **Component:** MADTdsClient SQL Server fetch and type conversion
- **Status:** Confirmed (live probes plus source inspection; open)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m` (:255-262, 287-321, 792-799, 916-937, 1473-1550, 1633-1737, 1759-1820).
- **Reproducer:** Live read-only queries against `AdventureWorksLT2022` returned non-NULL native `rowguid` (`uniqueidentifier`) values that became `null` through MAD; `TotalDue 972.7850` became `972.785` and `UnitPrice 356.8980` became `356.898` through the Float/double path, while `DECIMAL/NUMERIC` values such as `LineTotal 356.898000` stayed exact. Source walk shows `SYBIMAGE`, `SYBBINARY`, `SYBVARBINARY`, `SYBVOID` and the default result branch return `[NSNull null]`; `uniqueidentifier` is absent from the bind key mapping. `SYBDATETIME` ignores `datemsecond` and calendar/offset details; `SYBMSDATETIME2`, `SYBMSDATETIMEOFFSET`, `SYBMSDATE` and `SYBMSTIME` ignore nanosecond/offset and force GMT; string conversion truncates at embedded NUL and returns nil on invalid UTF-8. Stage 3E.3A synthetic live probes at base `6002a15e1` confirmed: `binary`/`varbinary`/`image`/`uniqueidentifier` all NULL; `MONEY 972.7850`→`972.785`, max `922337203685477.5807`→`922337203685477.6`, `SMALLMONEY` outputs `123.4567`/`214748.3647`; `datetime` `.123` and `datetime2` `.1234567`/`9999-12-31 23:59:59.9999999` drop fractions and append Z; **`datetimeoffset` `01:30:00+02:00` native instant `2024-03-09T23:30:00.1234567Z` is returned as `2024-03-10T01:30:00Z`, and `01:30-05:00` native `2024-11-03T06:30:00Z` as `2024-11-03T01:30:00Z` — offset dropped and wrong instant**; date/time/bit/unicode/empty-vs-NULL preserved; nvarchar `a\0b`/`x\0y` truncates to `a`/`x`; 38/10 and 18/4 decimals exact (`0.0001` padded `0.0001000000`) (`out-live/live-results.json`, `REPORT.md` §3).
- **Impact:** Identifier and binary columns silently read as SQL NULL; currency values are approximate doubles; modern temporal precision and offsets are lost for SQL Server sources, and `datetimeoffset` reports a wrong instant rather than a shifted display.
- **Next decision / missing proof:** Choose exact/refuse handling and temporal mapping under `DESIGN-008`; add live probes for `binary`/`varbinary`/`image`/`uniqueidentifier`, `datetime2`, `datetimeoffset`, `date`, `time` and embedded-NUL text. Related: `BUG-028`, `BUG-029`, `DESIGN-003`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- dbdatecrack was called with the sybase DBDATETIME under a microsoft DBDATEREC name
- `-runSQL:...`, `-runQuery:...` and `-executeSQL:...withError:` dropped their SQL errors
- `-getTables:` passed the process wrapper to freetds as if it were a `DBPROCESS`
- Every `DECIMAL` / `NUMERIC` value is lost or corrupted
- `-fieldsForTable:connection:error:` feeds sybdb type codes into a table of SQL Server type ids
- `+dataTypeForNativeType:` has no case for several live SQL Server types
- Every SQL `DATETIME` reads back one month late
- `-connectWithConnection:credentals:connectionError:` never reports its error
- `-connect:andPassword:error:` dereferences `*error` without a NULL check
- `-fieldsForTable:connection:error:` has dead error handling that dereferences a known-NULL pointer
- `port` is never passed to freetds
- `+newSafeQueryField:andTable:` does not split a schema-qualified table
- `-executeQuery:withDataTable:andError:` discards its error
- REAL and FLTN result values were narrowed through float before the NSNumber
- `SYBDATETIME4` counts its days from the wrong epoch

## MADPostgres

### BUG-085 — Linux live PostgreSQL test run in the combined provider invocation exited 139 after passing checks
- **Component:** MADPostgres live test process on Linux/GNUstep (`MADPostgresLiveTests`)
- **Status:** Investigate (observed once in a combined three-provider process sequence; root cause not reproduced or diagnosed; not fixed)
- **Where:** `Linux/Tests/MADPostgresLiveTests.m:472-524` (`testExecuteSQLAllPostgresDataTypesRoundTrip`, last emitted checks followed by `[db closeConnection:session]`), Linux GNUstep/libpq runtime; evidence `corrections/linux-live-suites.log`
- **Reproducer:** On 2026-12-27, macOS Docker Desktop ran the already-built Linux correction binaries (`/build/MADMySQLLiveTests`, `/build/MADTdsClientLiveTests`, `/build/MADPostgresLiveTests`) sequentially in one `mad-linux:phase-b` container on network `mad-live` against the existing standard containers `mad-mysql`, `mad-mssql`, `mad-postgres` (not reset or recreated), with environment `MAD_MYSQL_TEST_HOST=mad-mysql MAD_MYSQL_TEST_PORT=3306 MAD_MYSQL_TEST_SCHEMA=employees MAD_TDS_TEST_HOST=mad-mssql MAD_TDS_TEST_PORT=1433 MAD_TDS_TEST_DATABASE=AdventureWorksLT2022 MAD_PG_TEST_HOST=mad-postgres MAD_PG_TEST_PORT=5432 MAD_PG_TEST_DATABASE=chinook` and the documented synthetic suite credentials (omitted here; no password appears in the log). Command core:
  `docker run --rm --network mad-live -v <linux-build>:/build -w /tmp mad-linux:phase-b bash -c 'export MAD_MYSQL_TEST_HOST=mad-mysql MAD_MYSQL_TEST_PORT=3306 MAD_MYSQL_TEST_SCHEMA=employees; export MAD_PG_TEST_HOST=mad-postgres MAD_PG_TEST_PORT=5432 MAD_PG_TEST_DATABASE=chinook; export MAD_TDS_TEST_HOST=mad-mssql MAD_TDS_TEST_PORT=1433 MAD_TDS_TEST_DATABASE=AdventureWorksLT2022; /build/MADMySQLLiveTests 2>&1 | tail -5; /build/MADTdsClientLiveTests 2>&1 | tail -5; /build/MADPostgresLiveTests 2>&1 | tail -5'` (the executed command recorded each pipeline's exit via `${PIPESTATUS[0]}`).
- **Observed:** MySQL exited 0 (51 tests, 450 checks), TDS exited 0 (35 tests, 261 checks), and the PostgreSQL process exited 139 (128+11, SIGSEGV) after its last five emitted checks passed (`col_varchar is Chinook` through `col_null is NSNull`, `MADPostgresLiveTests.m:518-522`). No assertion failed and no backtrace/core was captured. The source's next operation is closing the session (`[db closeConnection:session]`) and the remaining tests produced no summary line. Full combined log: `corrections/linux-live-suites.log`.
- **Successful reruns:** An isolated full `/build/MADPostgresLiveTests` run exited 0: 29 tests, 325 checks, 0 failures, 1 existing GNUstep surrogate need (`corrections/linux-postgres-live-full.log`). Repeated isolated reruns also exited 0 with 29/325 (`corrections/linux-live-MADPostgresLiveTests.log`, `corrections/linux-live-final2-MADPostgresLiveTests.log`), and the final separate provider-container runs exited 0 for MySQL 51/450, TDS 35/261 and PostgreSQL 29/325 (`corrections/linux-live-final2-*.log`). Canonical `./Linux/build.sh --live` passed 63 checks, 0 failed (`corrections/linux-build-live-final2.log`).
- **Impact:** The combined live-provider invocation can terminate with SIGSEGV during or after the all-types PostgreSQL session close, masking that run's summary and making process exit unreliable in that sequence. No wrong provider result was observed; isolated runs and reproduced later sequences are pending.
- **Next decision / missing proof:** Reproduce the exact three-provider sequence with core dumps or ASan/UBSan/gdb enabled to capture a backtrace and determine whether the fault is in MADPostgres session close, GNUstep/libpq teardown or process-exit handling; repeat the combined sequence several times with full per-process output rather than `tail -5`. Record as fixed only with a reproducible cause and a permanent regression test. No broad provider investigation or production change is authorized by this entry; it has no established connection to BUG-083.

## MAD Designer (app)

### BUG-100 — Source-built Windows engine refuses export before first refresh, diverging from the pinned CI engine and two WPF tests
- **Component:** Windows app test engine boundary (`EngineService.ExportAsync` through `serve`), compared with the pinned CI engine
- **Status:** Confirmed (pre-existing baseline finding observed while verifying branch `feat/r10d3e-open-last-successful` at `cabd86598` on 2026-12-30; source-built engine from base `250eb7e92` snapshot; not introduced or fixed on the R1.0D3E branch)
- **Where:** `Windows/App/Mad.Designer.Windows.Tests/CompositionNodeReportsTests.cs` `AStandardReportWithALayout_KeepsItsDocumentLayout` (line 183) and `JsonReport_IsUnavailableForASource_AndAvailableForAStandardReport`, calling `EngineService.ExportAsync` on a freshly created document before any refresh; engine/CLI/serve rendered-export refusal path.
- **Evidence:** A fresh Windows engine build from the branch base source snapshot (`Windows/Engine/build.ps1 -SkipToolchain -NoTest`, MAD engine/CLI sources compiled from `250eb7e92`; third-party dependency outputs reused from the same pinned libraries) produced 2 failures / 404 passed / 0 skipped in the full `Mad.Designer.Windows.Tests` suite after the R1.0D3E correction tests were added (386/2/0 before those tests). Both failures are `Mad.Client.MadEngineException : The report rows could not be read completely. Refresh the report to rebuild it.: File does not exist.` from `serve export` before a first refresh. Replaying the two tests with **unchanged master application sources** (`250eb7e92` archive) against the same fresh engine failed both identically (2 failed / 0 passed), confirming the finding is independent of the branch changes. The same compiled test assembly passes all six `CompositionNodeReportsTests` against the pinned Windows CI engine `ci-windows-engine-f645c14d` (and all 406 tests when that engine is installed at `Windows/Engine/build/mad.exe`). The branch changed no CLI, `MAD`, `MADFoundation`, `MADSqlite3`, `serve` or `Windows/Engine` source; `EngineService.cs` is also unchanged.
- **Reproducer:** Build the Windows engine from source (`Windows/Engine/build.ps1 -SkipToolchain -NoTest`), then run `dotnet test Windows/App/Mad.Designer.Windows.Tests/Mad.Designer.Windows.Tests.csproj --filter FullyQualifiedName~CompositionNodeReportsTests`. On the source-built engine the two named tests fail at the unrefreshed `ExportAsync` call; against `ci-windows-engine-f645c14d` they pass. The `invoices.sqlite` fixture is unique per test and copied from the checked-in fixture; no user data is involved.
- **Impact:** The source-built Windows engine does not reproduce the shipping pinned-engine result for unrefreshed layout/JSON-report export, leaving the workstation app suite with two baseline failures that hosted Windows CI does not see. It does not affect D3E saved-result open (the new open-result tests pass against both the fresh source-built engine and the pinned engine).
- **Next decision / missing proof:** Determine whether the stricter source-built `serve export` refusal is an intentional post-pinned engine change (then update the tests' expected contract) or an unintended regression since `f645c14d` (then fix it separately with the appropriate cache/rendered-export review). Not remediated in R1.0D3E.

- **Branch fix (unmerged, 2026-12-30, branch `fix/export-correctness-contract` at `758ad6930dd33c25408b84cbfa18ffc8ce685d0c` (export fix `b647e3941d56ee6471828458cbecb48577699fed`; Windows cache-root and short-path fixes `7ce8b8599` and `758ad6930`), pending merge):** The pinned engine `ci-windows-engine-f645c14d` silently rendered a never-refreshed report as an empty zero-row page (byte-identical to a genuine zero-row result); the source-built engine refused rendered exports with the R1.0A row-read error, while `serve` data formats succeeded empty (`BUG-101`). The shared export eligibility contract now refuses every direct result export before execution with the stable `not_refreshed` reason and the localized Refresh message (keeping `node_unsupported` and `node_not_refreshed` precedence), including `serve export`, CLI cached/result paths and direct exporters. `CompositionNodeReportsTests` now asserts that stable refusal before refresh and real successful output after explicit refresh, verifies the child `json-report` restriction before and after refresh, keeps a genuine zero-row control and adds a source-access trace control with an explicit Refresh positive control. The Windows CI engine pin is refreshed to the CI-only prerelease `ci-windows-engine-758ad693` built from `758ad6930` (engine 9.1 r5986), so hosted Windows verification runs the corrected engine with the `BUG-102` fresh-profile cache-root fix and `BUG-103` short-path fix; the earlier `ci-windows-engine-7ce8b859`, `ci-windows-engine-b647e394` and `ci-windows-engine-f645c14d` prereleases remain published intact. The entry remains open until merged and the refreshed pin lands.

### BUG-055 — Cleared error status still exposes a whitespace accessibility label on the iOS 26 simulator
- **Component:** MAD Designer (UIKit) Viewer status label accessibility
- **Status:** Confirmed (deterministic pre-existing failure on clean base `0b691ae3c42f97312f5087960ff26214c26c2c8f` and PR candidate; open, not introduced by PR #128)
- **Where:** `MADDesigner/Source/MADLabelStatus.m` (`-clearErrorStatus`, `-updateDisplay`); assertion in `MADDesigner/Targets/MADDesignerUnitTests/MADStatusLabelRefreshTests.m` (`testErrorStatusStaysVisibleUntilClearedAndExposesDetail`, line 1057).
- **Reproducer:** Run `testErrorStatusStaysVisibleUntilClearedAndExposesDetail` on the iPhone 17 Pro iOS 26.0 simulator runtime. Both clean base `0b691ae3c` and candidate `f489a57f6`/review HEAD failed deterministically 3/3 runs at `XCTAssertNil(label.accessibilityLabel)` with actual value `"   "`; `clearErrorStatus` fills `statusMessage1`/`statusMessage2`/`statusMessage3` with spaces and sets `accessibilityLabel = nil`, but UIKit derives an accessibility label from the whitespace attributed text on this runtime. No UIKit source changed on PR #128; the same assertion fails unchanged on the clean base.
- **Impact:** After an error clears, VoiceOver/accessibility still sees a whitespace label instead of an absent/empty status, while the existing suite has one persistent red test. The assertion is valid (cleared error should not expose stale status) and is not weakened.
- **Next decision / missing proof:** Owner decides whether to clear the status text/accessibility presentation without disturbing the intentional placeholder spacing/layout (potential follow-up; no UIKit source change in PR #128). Keep test unchanged until fixed; baseline and candidate repetition logs retained privately.

Covered by the hosted `MADDesignerUnitTests` bundle (96 tests across
`MADDesignerUnitTests.m`, `MADAppLogicTests.m`,
`MADAppOperationConditionTests.m`, `MADOperationValidateSQLTests.m`, and
`MADStatusLabelRefreshTests.m`). The bundle
is hosted by `MAD Designer.app` (TEST_HOST/BUNDLE_LOADER), so it reaches the app's
own source through the running executable; the app's classes are declared locally
in the test files rather than imported, because `MADDesigner/Source` is not on the
bundle's header search path.

- The compiled model cannot be migrated by Core Data's inference (clashing renaming identifiers)
- A fast drag left a static label clipped out of its section (the dragged view kept the designer's frame)

* BUG-038 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-039 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-046 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-047 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-048 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-049 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

* BUG-050 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

### BUG-011 — iOS aggregate editor discards a formula-linked aggregate input when opened for editing
- **Component:** MAD Designer (iOS) aggregate editor / formula-aggregate relationship preservation
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `MADDesigner/Source/MADDesignerViewController+CollectionView.m` (`-editDocumentObjectAggregateWithID:objectID:`), `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m` (`-setAggregateObjectToEdit:`, `-viewWillAppear:`, `-updateDisplay`), `MADDesigner/Source/MADDesignerViewController+ElementSaving.m` (`-didUpdateggregateFunctionWithType:inputType:inputObject:groupType:groupNumber:`, `-saveAggregateLabel:`), and `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m` (`-updateAggregateFunctionWithFunctionType:...`).
- **Evidence:** The iOS aggregate editor has one input row and the `MADSegueAggregateFunctionField` segue to `MADQueryChooseFieldController`; there is no input-type cell, formula chooser or display of `aggregateFunction`. `-setAggregateObjectToEdit:` reads only `aggregateDocumentObject.aggregateField.identifier`, so a formula-linked aggregate (`aggregateField == nil`, `aggregateFunction != nil`) opens with `fieldObjectID == 0`. The edit path sets `aggregateDelegate` to the designer, then `-viewWillAppear:` calls `-updateDisplay`, which invokes `didUpdateggregateFunctionWithType:inputType:MTAggregateFunctionInputTypeField inputObject:0`. That delegate marks `inputType` `__unused`, calls `updateAggregateFunctionWithFunctionType:inputType:MTAggregateFunctionInputTypeField ... aggregateObjectID:0` (the helper sets both `aggregateField = nil` and `aggregateFunction = nil` because the lookup for ID 0 returns no row, and calls `[storeContext save:&saveError]`), then calls `[document updateChangeCount:UIDocumentChangeDone]`. The edit popover replaces Save with Done (`actionCancel:`), and `updateDisplay` disables the right button because `fieldObjectID == 0`. `-saveAggregateLabel:` also hardcodes `MTAggregateFunctionInputTypeField` for both creation and edit. The `MADViewTagFieldOrFormulaSelector` / "Formula Selector" branch in `MADDesignerElementPickerViewController.m` is unreachable leftover code: the controller is a `UICollectionViewController`, its `tableView:` methods are not in its declared protocols, no storyboard scene uses tag 2029, `aggregateViewController` is never assigned, and `prepareForSegue:` only forwards `document`.
- **Reproducer (source-level):** Open a document containing an aggregate whose `aggregateFunction` is a formula and whose `aggregateField` is nil; trigger the cell edit path (`MADPrintPageElementTypeAggregate`). Before any user action, `viewWillAppear:` → `updateDisplay` → delegate → helper clears both input relationships and saves the context. No runtime execution was performed for this record.
- **Impact:** Formula-input aggregates cannot be authored or inspected on iOS, and merely opening an existing formula-linked aggregate silently destroys its stored relationship, leaving the aggregate with neither field nor formula input for later rendering. The dormant selector code and localization string can falsely suggest the UI supports formula input.
- **Next decision / missing proof:** Decide whether iOS supports formula aggregate input; if supported, add an input-type/formula chooser, read and preserve `aggregateFunction` in the edit state, remove the side-effecting update from `viewWillAppear:`/`updateDisplay`, honor `inputType` in the delegate/save path, and add an open/edit/save regression test; if unsupported, make the editor preserve or refuse without mutation. Related existing helper lookup defect in this file and `DESIGN-004`.

### The value picker offers `NULL` as a value, and it is not SQL NULL
- **Status:** Still open
- **Where:** `MADDesigner/Source/MADQueryValueFromFieldController.m:269-270`
  (`-pickerView:titleForRow:forComponent:`) and `:283-284`
  (`-pickerView:didSelectRow:inComponent:`)
- **Behavior:** when the sampled row's value object is nil, the picker labels the row
  `@"NULL"`. `-didSelectRow:` then copies that label straight into the text field, and
  the field's contents are what becomes the predicate's right-hand value. From there
  `MADQueryPredicate` quotes a non-numeric value — so the SQL reads `= 'NULL'`, a text
  literal matching only those four characters — and emits a numeric one bare, `= NULL`,
  which is SQL NULL and matches no row at all. Neither is `IS NULL`, which is what the
  label implies to the user.
- **Why it is not a one-line fix:** there is no `IS NULL` in the operator set, so the
  "no value" case has nowhere correct to go. Doing it properly means the comparison
  symbol enum, `MADQueryPredicate` and the predicate-entry UI together, and it is a
  product decision — what should a blank value mean — not a defect to patch.
- **The branch is also aimed at the wrong thing:** it tests `resultObject == nil`, but a
  dictionary read out of the data table cannot hold nil for a value; it holds `NSNull`.
  An actual NULL therefore falls past this branch to the final `else` and displays as
  an empty row, so the label is not reached for the case it is written for.
- **Not fixed:** audited for ROADMAP Track 1.5 and left alone. The string here stands
  in for a NULL, which is what that item is about, but it is a picker's display text
  that the selection handler copies into a value field — changing it changes what the
  user sees and what gets typed, and nothing covers either today.

### `+[MADDateFromTimeFormatter timeIntervalForResolution:]` returns 0.1 seconds for a millisecond
- **Status:** Investigated — left as is
- **Where:** `MADDesigner/Source/NSDate+Extras.m:250`
- **Behavior:** The `MTDateResolutionMillisecond` case returns `0.1`. A millisecond
  is a thousandth of a second (`0.001`), so the value is 100x too large. The caller
  at `MADViewerController.m:870` hands this straight to
  `+[NSTimer scheduledTimerWithTimeInterval:]`, so a viewer refresh armed at
  "millisecond" resolution runs at 10 Hz rather than 1000 Hz.
- **Investigated (2026-10-01): left as is.** The caller is a one-shot timer whose
  handler re-arms itself (`-updateTimeSinceLastRefresh:`), so 0.1 s throttles the
  status label's re-render to ten times a second. "Correcting" the value to 0.001
  would re-arm it a thousand times a second, each pass rebuilding a spelled-out
  elapsed-time string. The constant is a UI refresh throttle that reads as a
  resolution; the name is what is wrong here, not the value.

### `+[MADDateFromTimeFormatter timeIntervalForResolution:]` has no case for year, month, or week
- **Status:** Investigated — left as is
- **Where:** `MADDesigner/Source/NSDate+Extras.m:253`
- **Behavior:** The switch covers only Day, Hour, Minute, Second, and Millisecond.
  Year, Month, and Week fall through to `default:` and return `86400.0` -- one day
  -- so a caller asking for year resolution gets a timer that fires daily.
  `-stringWithTimeIntervalSinceDate:` *does* report `MTDateResolutionYear`,
  `MTDateResolutionMonth`, and `MTDateResolutionWeek`, so the two halves of the
  class disagree about which resolutions exist.
- **Investigated (2026-10-01): left as is.** A month is not a fixed number of
  seconds, so the only resolutions this method could honestly answer for are the
  two it has no sensible constant for anyway; the daily fallthrough is what the
  viewer actually wants here, since the label it drives only ever spells out
  "a day ago" and coarser. The tests pin the fallthrough so a later reader does
  not "correct" it to 2629746 or 604800 by guesswork.

### `MADFeature -initWithDictionary:` yields type 0 for a missing "type" key
- **Status:** Partly fixed
- **Where:** `MADDesigner/Source/MADFeature.m:59`
- **Behavior:** Every key is read by subscripting and cast to `NSNumber` --
  `((NSNumber *)dictionary[@"type"]).shortValue`. A missing or non-numeric entry
  reads as `nil`, and messaging `nil` yields 0. Zero is not one of the two declared
  `MADFeatureType` values (`NonConsumable` = 1, `Subscription` = 2), so a plist typo
  produces a feature that is neither rather than an error. The method is deprecated
  in favour of the designated initialiser, so this may be moot in practice.
- **Now:** the numeric entries are shape-checked with `isKindOfClass:` before
  `-shortValue` is sent, so a wrong-shaped value ("type" as a string) reads as 0
  rather than crashing. The zero-type behaviour itself is left alone, per the
  "deprecated in favour of the designated initialiser" note above; it is now
  documented in a comment at the site.
- **Test:** `testFeatureFromDictionaryWithWrongShapedValuesDoesNotCrash`, plus the
  existing `testFeatureFromIncompleteDictionaryYieldsZeroedType`, which pins the
  zero type as intentional.

### The receipt check uses the deprecated SHA-1 verify API, and leaks its key on failure
- **Status:** Open -- found by the warning sweep; fix in review on `fix/receipt-check`.
- **What:** `MADDesigner/Source/MADVerificationController.m` validates the App Store
  receipt with `SecTrustCopyPublicKey` (`:482`, deprecated in iOS 14) and
  `SecKeyRawVerify` with `kSecPaddingPKCS1SHA1` (`:484`, deprecated in iOS 15), over a
  SHA-1 digest of the receipt (`CC_SHA1_*`, `:475-480`).  Separately, the analyzer's
  `osx.cocoa.RetainCount` check reports that `receipt_signing_key` (`:482`) leaks on the
  failure path: the `__Require` macros jump straight to `outLabel`, and the `CFRelease`
  at `:489` is only reached when verification succeeds.
- **Fix (2026-11-28):** `receipt_signing_key` is declared NULL at the top, assigned from
  `SecTrustCopyKey(trust)` (the modern replacement for `SecTrustCopyPublicKey`), and
  released once at `outLabel`, so every `__Require` failure path releases it.  The
  SHA-1 verification itself is unchanged: the receipt signature is over
  SHA-1(version|purchaseInfo), and switching to SHA-256 would reject the receipts
  Apple signs.
- **Verification:** `xcodebuild build` and `xcodebuild analyze` on the app scheme
  succeed; the `osx.cocoa.RetainCount` finding is gone.  No automated test: the
  check needs a real App Store receipt.
- **Where:** `MADDesigner/Source/MADVerificationController.m:378-510`.
- **Reproduction:** `xcodebuild analyze` no longer reports the leak; the
  `SecKeyRawVerify`/`kSecPaddingPKCS1SHA1` deprecation remains until the receipt
  format changes.

### `MADToolboxStyleViewController -updateDisplay` miscounts distinct box-model and font-size values across a multi-selection
- **Status:** Confirmed (found during the macOS Report Designer audit)
- **Where:** `MADDesigner/Source/MADToolboxStyleViewController.m:460-614`
- **Behavior:** Before looping over `self.userSelectedObjectIDs`, `borderHolder`,
  `marginHolder`, `paddingHolder`, and `sizeHolder` are zero-initialised (`{0, 0, 0, 0}`
  and `0.0`), and each counter (`numberOfBorderTop`, `numberOfMarginLeft`,
  `numberOfPaddingTop`, `numberOfFontSize`, etc.) only increments when
  `documentObject.<prop> != holder.<prop>`.  Consequences:
  1. When a single element (or multiple elements) has a property equal to `0` (e.g.
     `border.width.top == 0`, the default for new elements), `documentObject.border.width.top != borderHolder.top`
     is `NO`, so `numberOfBorderTop` stays `0` rather than `1`.
  2. When the first selected element has a non-zero value (e.g. `2.0`, incrementing the
     counter to `1` and setting `holder = 2.0`), a second selected element with `0.0`
     increments the counter to `2` and sets `holder = 0.0`, and a third selected element
     with `2.0` increments the counter to `3` even though only two distinct values exist;
     conversely, if the first element has `0.0` and the second has `2.0`, the counter is
     `1` instead of `2` (failing to detect the mixed selection).
- **Why it matters:** Multi-element selection in the iOS style inspector misreports
  whether selected elements share a uniform border, margin, or padding value whenever
  any selected element has `0` for that edge.


* BUG-032 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MAD Designer (app)).

## Mac (AppKit application)

### BUG-099 — AppKit misclassified a damaged app-owned publication as a foreign CLI cache and showed first-use state
- **Component:** macOS AppKit cache namespace attribution and damaged-publication presentation (`MADMacDocument`)
- **Status:** Confirmed (reproduced on branch `feat/r10d3e-open-last-successful` before the fix; fixed on that branch at `ace43984f`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` `configureIsolatedCacheForDocument:error:` (ownership checks against `MADMacAppKitOwnsDirectory`); new `MADMacAppKitOwnsDirectoryOrDamagedPublication` helper used for shared and `mac-designer` namespaces.
- **Evidence:** On the pre-fix branch, the new `MAD_SMOKE_ONLY=open-result` smoke fixture refreshed an ordinary report, closed it, corrupted `generation.json` to `{`, moved the source offline, and reopened it. The legacy viewer showed first-use `Not yet refreshed. Click “Refresh” to query the database and render the report.` instead of the established verification warning because `MADMacManifestGenerationAtDirectory` returned `nil`, ownership failed, and the app treated the shared cache as a foreign CLI publication, switching to an empty private namespace. After the fix the same test reports `MADMacViewerViewController` verification failure/orange warning, refuses export while preserving destination bytes, and restores the verified result after explicit refresh plus source restoration.
- **Reproducer:** Refresh an ordinary report in AppKit, close it, replace `generation.json` with `{`, remove the source, and reopen; observe the Viewer status before and after the fix. The regression is `MADSmokeOpenLastResultSuite` case 3 in `Mac/Tests/MADMacSmokeTest.m` (`MAD_SMOKE_ONLY=open-result`).
- **Impact:** A damaged receipt in the app's own publication could be presented as a first run (or risk selecting another namespace) instead of the established invalid-result refusal; users would lose the actionable verification warning and could not rely on the damaged publication being rejected in place.
- **Next decision / missing proof:** Keep the damaged-owned-namespace check limited to unreadable/missing manifest generation with the owner record naming that namespace; a readable different generation still isolates a foreign CLI publication. Move this entry to `BUGS_FIXED.md` after merge.

### BUG-012 — macOS designer cannot represent formula aggregate input and Duplicate rebinds it to the first query field
- **Component:** macOS designer aggregate inspector, canvas label and duplication
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`-rebuildQueryFieldAndScopePopups`, `-syncInspectorFromSelection`, `-queryFieldChanged:`, `-addAggregateWithFunction:queryField:inSection:atPoint:`, `-addAggregateAction:`, `-cloneElement:intoSection:atPoint:`), `Mac/Source/MADMacDesignerCanvasView.m` (`-displayTitleForElement:`), and `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m` (`-designerRepresentationText`).
- **Evidence:** Mac UI code never reads `aggregateFunction`; its only references assign `nil` (`-queryFieldChanged:` and `-addAggregateWithFunction:...`). There is no input-type control or formula list. The field popup contains only "(Unbound)" (tag 0) and query fields. For a formula-linked aggregate (`aggregateField == nil`, `aggregateFunction != nil`), the inspector selects "(Unbound)" with no formula indication, and `-designerRepresentationText` formats the nil `aggregateField` into a `Sum((null))`-style canvas title. `-queryFieldChanged:` assigns `agg.aggregateField = chosen; agg.aggregateFunction = nil`, so choosing a field clears the formula relation (and "(Unbound)" clears both). Aggregate insertion (Insert menu, context menu, canvas drop) always calls `-addAggregateWithFunction:queryField:...`, which binds `queryField ?: [self allQueryFields].firstObject` and sets `aggregateFunction = nil`. `-cloneElement:intoSection:atPoint:` for an aggregate calls `addAggregateWithFunction:srcAgg.functionType queryField:srcAgg.aggregateField` and copies only group type/number; because a formula-linked source has nil `aggregateField`, the duplicate is bound to the first query field and the formula relationship is dropped.
- **Reproducer (source-level):** Select a formula-linked aggregate and invoke Duplicate; `cloneElement:` calls `addAggregateWithFunction:` with nil `queryField`, which selects the first query field as `aggregateField` and sets `aggregateFunction = nil`. Selecting the aggregate shows "(Unbound)" in the inspector and a `Sum((null))`-style title. No runtime execution was performed for this record.
- **Impact:** The macOS designer cannot author or inspect formula-input aggregates; duplicating a preserved formula aggregate silently changes it into a field aggregate over an arbitrary first query field, and any field selection clears the formula relation.
- **Next decision / missing proof:** Decide macOS UI policy for formula aggregate input; if unsupported, preserve and display the formula relation and refuse/disable field edits or duplicate safely without rebinding; if supported, add an input-type/formula picker, preserve the relationship on duplicate, and add UI tests. Related design: `DESIGN-004`.

### `MADDocumentTests` can time out opening a document on the macOS runner (recurred)

- **Status:** Open (recurred 2026-11-29, after the 2026-11-28 fix; 60-second wait
  since 2026-11-29, awaiting a hosted streak)
- **Where:** `MAD/MADTests/MADDocumentTests.m:545`
  (`-testOpenAndCloseMoveThroughTheUIDocumentStateMachine`).
- **Behavior:** the asynchronous wait for the "open" expectation expires on the hosted
  macOS runner, and the MAD suite fails with exit 65. The 2026-11-28 fix (commit
  `21909f839`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md)) closed and released the
  fixture writer before the reader opened the same URL, and passed twenty consecutive
  local runs. It did not eliminate the failure: the post-merge master run `46270899829`
  on 2026-11-29 failed the same test after 37.4 s (791 tests, one failure) with the
  same 20-second timeout, and the rerun passed. The runner was visibly loaded during
  the failure -- `testMainQueryUsesTheUpdatedDatabaseDialect` took 5.65 s against its
  usual 0.46 s, and the suite took 159.5 s. The stat/copyfile lines in the log are the
  normal first-save backup noise.
- **Why it matters:** it is an advisory macOS gate only (the required checks are Linux
  and DCO), but it makes a green master look red.
- **Now:** the open and close waits are 60 seconds (2026-11-29), and the test asserts
  the fixture file exists before opening it. The wait is a liveness check, not a
  latency one: the document opens in well under a second locally. The entry stays open
  until the longer wait survives a streak of hosted runs; a recurrence at 60 seconds
  would mean the completion handler never fires, not merely that the runner is slow.
  **Streak as of 2026-11-29:** two hosted runs of the 60-second build are green -- the
  fix's PR run `46272691946` and master run `46274287896` (791 tests each) -- and no
  run has failed at 60 seconds. That is not yet the ten-run streak this entry asks
  for, so it stays open.
- **Fix/decision:** if it recurs, keep the xcresult and determine whether UIDocument's
  file-coordination callback is lost under load; the next step is a non-coordinated
  read of a copy of the fixture, not a further timeout increase.
- **Test:** the `MAD` scheme's `MADDocumentTests`; the macOS verification workflow's
  "Run the MAD suite" step.

### A composed-refresh smoke step can fail with the previous step's error (recurred)

- **Status:** Open (diagnosed 2026-11-29; fix awaiting a hosted streak)
- **Where:** `Mac/Tests/MADMacSmokeTest.m:102` (`MADSmokeRefreshComposed`), reached from
  the authored-composition block at `:3075` (the source-filtered step, exit 212).
- **Behavior:** macOS verification run `46269662064` (2026-11-29, PR
  `ci/serialize-windows-tests`) failed at "Source-filtered composed refresh did not
  produce 3 rows: (null)". The binary was signed at 14:03:44.5 and exited at
  14:04:05.4, so no 30-second wait in the helper could have expired; the failure was
  immediate and the error was nil. That combination is only reachable through the
  helper's ordering: it took its verdict *before* draining the refresh queue and
  running the operation's main-queue completion, so a late failure from the preceding
  4-row step was still nil when that step passed and was published during the next
  step, which then saw an error, failed at once, and printed the error after the next
  refresh's success completion had cleared it. The archived entry below (the 2026-11-28
  drain fix) addressed the queue overlap; it did not address when the verdict is taken.
- **Why it matters:** it is the remaining flake in the macOS gate, and it can make the
  step that is actually correct look wrong while the step that failed looks green.
- **Now:** `MADSmokeRefreshComposed` registers for
  `MADMacDocumentDidRefreshNotification` before it starts the refresh, waits for that
  completion (30 s), drains the queue, and only then compares the row count and
  `lastRefreshError`, printing the rows, the error, and a drain failure as separate
  diagnostics. Ten consecutive serial local runs pass; the hosted streak is pending.
- **Fix/decision:** if it recurs, the diagnostic line names whether the wait, the
  drain, or the verdict failed, and the error text is the refresh's own. Do not
  lengthen the timeout.
- **Test:** `./Mac/build.sh --smoke-test`, the authored-composition block.


* BUG-023 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-025 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-026 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-027 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

### BUG-033 — Query canvas card placement can overlap on Mac, iOS and Windows
- **Component:** Native query canvases: Mac AppKit `MADMacQueryCanvasView`, iOS UIKit `MADQueryVisualizationViewController`, Windows WPF `QueryCanvas`
- **Status:** Confirmed (deterministic source-logic calculations; no UI launch in UX.2B; open)
- **Where:** `Mac/Source/MADMacQueryViewController.m` (:31-34, :101, :451, :776, :800, :845-857, :877-895, :1879, :2227, :2233-2238), `MADDesigner/Source/MADQueryVisualizationViewController.m` (:395-398, :578-637, :706-785, :865-881), `MADDesigner/Source/MADHierarchicalChildViewDefination.h/.m`, `MADDesigner/Source/MADQueryVisualizationCacheManager.m`, `Windows/App/Mad.Designer.Windows/Views/QueryCanvas.cs` (:20-25, :43, :103-118, :148-165, :259, :535-557).
- **Evidence:** UX.2B deterministic calculations (`layout_overlap_probe.py`, `layout-overlap-results.json`) reproduce: (1) Windows removes table 12 from initial tables 11/12/13, retains cards 11/13 and stale `_positions[12]`, then adds table 14; `_cards.Count == 2` assigns `DefaultPosition(2)`, placing table 14 on table 13's exact rectangle (188x208 = 39,104 pt² full overlap), a stale/missing-position default rather than a stored overlap. (2) iOS inserts two root tables into a 600-pt-high content view; `MADPointInsertTable(300, count)` centers them at y=200 and y=225, so 120x140 cards overlap 120x115 = 13,800 pt²; with a cached archive present and a missing table definition, `tableDef.center` on nil sends every new table to `(0,0)`, producing 120x140 = 16,800 pt² overlap partly off-canvas. (3) Mac `autoArrangeCardsWithTopologicalOrder:` preserves a resized card's width/height while using fixed strides 188+96 and 208+52: a card resized to width 320 at column 0 overlaps the next column by 36x208 = 7,488 pt² after an explicit Arrange. Mac/Windows keep positions only in view-session memory; iOS archives centers plus scroll offset/zoom in a local cache file keyed by document filename hash, not in `.mad`, and stores no card size or layout revision.
- **Impact:** Table cards can completely hide each other or land off-canvas, obscuring fields/join controls; manual positions are not preserved consistently across reopen/platform; an explicit Arrange can re-create overlap for resized cards.
- **Next decision / missing proof:** Owner decides deterministic Arrange Tables semantics and position persistence in `DESIGN-009`; no graph engine, physics, new dependency or undocumented layout change is introduced in UX.2A. Capture a live UI overlap and define collision/order tests before implementing. Related: `DESIGN-009`.

* BUG-034 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-035 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-036 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

* BUG-037 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (Mac (AppKit application)).

## CLI

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-010 — `sources apply` formula rewrite lacks brace and dollar-brace reference tokens (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-015 — `mad serve` duplicate and WPF restore drop field-image presentation and binding (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-016 — `mad serve` duplicate and WPF restore drop barcode payload mode and second slot (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-019 — `mad serve` has no per-handle close; open handles retain working copies, file descriptors and generation pins (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-020 — Same-process serve refresh shows linear RSS growth (~270 kB per 5,000-row cycle) with constant fds/cache/temp state (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-021 — Linux serve retains one deleted `.mdcache` descriptor per cached-open document refresh (fixed on PR head `2a15c1bbe`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-054 — Layout interchange drops element numeric formatting on emit/apply round trip (fixed on PR head `77d4e4cd8`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

### BUG-005 — Generated table layouts overflow the page and clip right-hand columns
- **Component:** CLI layout generator / layout apply / renderer page bounds
- **Status:** Confirmed (open; policy decision in DESIGN-005)
- **Where:** `CLI/Source/Authoring/MADCLILayoutInterchange.m +tableModelForDocument:query:error:` (fixed `totalWidth = 468`, `gap = 4`, minimum width 56, no page-width check), `MAD/Source/MADReportPageBuilder.m` (no horizontal clamp), and `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Bounds and the eleven-column sample").
- **Evidence:** The measured 11-column sample produces stored/reopened frames `x = 8 + 60i, width = 56`; the last element's right edge is 664 pt stored and 665 pt rendered against a 612 pt page / 611 pt printable edge (53-54 pt overflow). `layout verify` reports two `out-of-page` warnings; the PDF MediaBox clips the right-hand columns while CSV remains complete. Manually fitted frames verify with zero diagnostics. This is the recorded reproduction in the design note; policy options/costs are in `DESIGN-005`.
- **Impact:** Automatically generated layouts for wider queries silently clip columns in printed/PDF output unless the user notices warnings; repairing user-authored frames silently is also unacceptable.
- **Next decision / missing proof:** Owner chooses the generator/validation policy in `DESIGN-005` and adds a regression test; `DESIGN-005` is the primary policy entry. Do not silently clamp stored user frames.


### BUG-013 — `mad serve` and WPF layout contract omit formula aggregate input; duplicate and delete-undo lose it
- **Component:** CLI `mad serve` layout contract / Windows WPF designer
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeElementDict`, `MADCLIServeAddElement` aggregate branch, `MADCLIServeSetElementContent` aggregate branch, `MADCLIServeDuplicateElement`), `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs` (`LayoutElement`), `ViewModels/DesignerViewModel.cs` (`CaptureContent`, `RestoreElementsAsync`, `DuplicateElementsAsync`, `SetElementContentAsync`), and `Views/DesignerCanvas.cs` (`AggregateDisplay`).
- **Evidence:** `MADCLIServeElementDict` serializes an aggregate's `function`, `scope`, `group` and `aggregateField.identifier` only; it never serializes `aggregateFunction` or an input type (the file contains no `aggregateFunction` reference), and it leaves `column` empty for aggregates. WPF `LayoutElement` has no input-type/formula member, and `AggregateDisplay` formats only `function` plus `element.Column`; the column is empty in the serve snapshot, so every WPF aggregate displays `SUM(...)`/`COUNT(...)` and a formula-linked aggregate is indistinguishable. `MADCLIServeAddElement` for `"aggregate"` binds `MADCLIServeFirstQueryField(query)` and never sets `aggregateFunction`; `MADCLIServeSetElementContent` sets `aggregateField` from `content[@"field"]` but has no formula/input-type member and never clears an existing `aggregateFunction`, so a field update on a formula-linked aggregate can leave both relationships set; `MADCLIServeDuplicateElement` copies `functionType`, `groupType`, `groupNumber` and `aggregateField` but not `aggregateFunction`. WPF `ElementContent` has no formula/input-type member; `DuplicateElementsAsync` calls serve duplicate; delete-undo `RestoreElementsAsync` adds a new aggregate through serve (default first-field binding) and sends `CaptureContent`, whose `Field` is null when `el.Field == 0`, so a deleted formula-linked aggregate is restored as a first-field aggregate without the formula relation.
- **Reproducer (source-level):** Open a document with a formula-linked aggregate through `layout-model`: its aggregate JSON has `field: 0`, empty `column` and no formula data, and WPF draws `SUM(...)`. Duplicate via `duplicate-elements` or delete then undo through WPF: the new aggregate has no `aggregateFunction`, and delete-undo binds the first query field. No runtime execution was performed for this record.
- **Impact:** `mad serve`, the WPF authoring backend, cannot represent aggregate formula input, so WPF and other serve clients cannot display, preserve or author it; duplicate and delete-undo silently drop the formula relationship, and a field update through `set-element-content` can leave stale `aggregateFunction` alongside `aggregateField`. Stage 3E.3 needs an explicit serve/WPF contract decision for aggregate input type and formula identity. The WPF inspector also lacks aggregate content controls generally (`DEBT-008`).
- **Next decision / missing proof:** Decide whether the serve/WPF layout contract includes aggregate input type and formula identity; if yes, extend snapshot, content, duplicate and restore paths and add process/VM tests; if no, preserve unsupported aggregate relationships across serve/WPF operations instead of dropping them, and add coverage for formula-linked aggregates through `layout-model`, duplicate and delete-undo. Related design: `DESIGN-004`; related debt: `DEBT-008`.





### `mad refresh` and `mad export` cannot carry per-source credentials for a composition
- **Status:** Superseded (2026-12-14) — historical legacy-CLI entry; pending archive review. This entry describes the pre-Stage-1 legacy CLI.
  The legacy dispatcher and `--credentials` option were removed in Stage 1.2;
  the registry CLI resolves credentials per source through bindings, profiles,
  the user store, or a service map (`--credential-map`/`--credential-dir`), and
  a one-use credential is refused for a multiple-source composition
  (`CLI/Source/Credentials/MADCLICredentialSupport.m`). The original entry is
  preserved below and is not an active CLI defect.
- **Where:** `CLI/Source/MADCLIRefresh.m:19-29,55` and
  `CLI/Source/MADCLIExport.m:45-59` parse one `--credentials user:pass` and call
  `-refreshWithCredentials:error:`; that overload forwards to the source-map overload
  with `nil` (`CLI/Source/MADCLIDocument.m:119-121`). The engine and `mad serve` do
  support per-source credentials: `MAD/Source/MADOperationRefresh.h:61-71`,
  `MAD/Source/MADOperationRefresh.m:597-601`, and
  `CLI/Source/MADCLIServe.m:293-319,863-870`. The command-line verbs have no option
  that reaches the map.
- **Behavior:** A composed document whose sources need different credentials cannot
  be refreshed or exported by `mad refresh` or `mad export`. The one `--credentials`
  is the fallback for every source, so a source with a different login fails and the
  composition cannot refresh. SQLite sources and sources that share one credential
  work. `mad serve` is not affected: its `refresh` request accepts a
  `sourceCredentials` object keyed by query id.
- **Why it matters:** `docs/developers/cli.md` section 5.4 and the global-options
  table say `mad` resolves each source's credential from the keychain with
  `--credentials` as the fallback. The
  CLI does not read the keychain at all: `MADCLIDocument` only carries
  `--credentials`, `MADCLIExport.m:26-27` records the access-group limitation, and
  Linux excludes `MADKeyChain` (`Linux/cmake/MADSources.cmake:40-42`). The
  `--no-keychain` flag is parsed (`CLI/Source/MADCLI.m:131-132`) but never read. The
  only automated coverage of a two-source composition uses SQLite sources
  (`CLI/serve-protocol.py:415-499`); `Linux/verify-cli.sh` covers single-source live
  drivers, not a live multi-source composition.
- **Now:** The documented `mad refresh`/`mad export` path is suitable for one live
  source, or a composition whose sources share credentials; it is not a general
  multi-database path. The `serve` protocol is the working per-source path today.
- **Fix/decision:** Expose per-source credentials on `refresh` and `export` (a
  repeatable `--source-credentials <query-id>:user:pass`, a credentials file, or a
  documented `serve` workflow), or document the limitation and remove the keychain
  claim. Add a test with two live sources on different credentials; skip when the
  servers are unavailable.
- **Test:** none yet; the missing coverage is part of the defect.

### BUG-022 — serve close reports success when publication-pin marker or session-cache cleanup fails
- **Component:** CLI `mad serve` close cleanup / publication pin release / session-cache removal
- **Status:** Confirmed (fault-injection probe on Linux; open, distinct from `BUG-021`)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeClose`), `MAD/Source/MADPublication.m` (`-releasePin`, `MADPublicationWithLock`), `CLI/Source/Commands/MADCLIPublication.m` (`MADCLIRemoveSessionCache`).
- **Evidence:** Non-root Linux probe (uid 65534, writable GNUstep home): (1) after opening and refreshing the 5,000-row fixture, the cache directory held `.mad-serve-pin-<generation>-<pid>-<owner>`. Making the cache directory read-only (`0555`; the existing `.publication.lock` still opened and locked) and sending `close` returned `{"closed":true,"handle":1}` while the pin marker file remained. `MADCLIServeClose` ignores the `MADPublicationWithLock` return value, and `MADPublicationPin -releasePin` ignores the `-removeItemAtPath:error:` error. (2) After opening `Chinook-Standard.mad` and refreshing with `rows: 5`, `/tmp/GNUstepSecure65534/mad-session-<uuid>` held `.mdcache`, `.maddb` and `.telemetry.json`; making that directory `0555` and sending `close` returned `{"closed":true,"handle":2}` while the directory and its files remained. `MADCLIRemoveSessionCache` returns `NO`, but `MADCLIServeClose` ignores the boolean and clears `entry.sessionCacheURL`. If the publication lock cannot be acquired, the close block is skipped and pins are released outside the lock through dictionary teardown/dealloc instead of reported failure.
- **Reproducer:** In the Linux runtime container as a non-root user with writable home, open and refresh `serve-fixture.mad`, chmod the containing cache directory `0555`, then `close`; observe `closed: true` and the surviving pin marker. Separately open `Chinook-Standard.mad`, `refresh` with `rows: 5`, chmod the created `/tmp/.../mad-session-*` directory `0555`, then `close`; observe `closed: true` and the surviving session directory. Evidence: fault-injection probe `close_cleanup_probe.py` and `cleanup_summary.json` in the private Stage 3E.2E BUG-021 evidence run, `diag/close-cleanup/`.
- **Impact:** A client receives `closed: true` and assumes pin and temporary-resource cleanup succeeded when a required pin marker or owned session cache remains on disk. A surviving pin keeps its generation protected from pruning until external cleanup/exit, a surviving session directory leaks private preview files until process cleanup/shutdown, and lock-failure pin release can occur outside the publication lock.
- **Next decision / missing proof:** Distinct finding; not fixed in the focused `BUG-021` pass. Owner must decide the close failure reporting/state contract (e.g., structured close error before success, or explicit partial-cleanup result) and how `releasePin` / `MADCLIRemoveSessionCache` errors propagate; related: fixed `BUG-019`, fixed `BUG-021`.

## Linux build

### GNUstep's `-enumeratorAtURL:…` yields URLs with the containing directory stripped
- **Status:** Quirk (platform; worked around at the one call site that depends on it)
- **Where:** measured in `Linux/Tests/ToolchainProbe.m` (report item
  `directory-enumeration-url-form`) and worked around in
  `CLI/Source/MADCLIContainer.m:192` (`-memberPaths`)
- **Behavior:** On GNUstep 1.31.1, `-enumeratorAtURL:includingPropertiesForKeys:
  options:errorHandler:` yields child URLs *without* the directory that was
  enumerated: enumerating `file:///repo/…/London.dataset` yields
  `file:///Contents.json`, which resolved against the process's working directory
  (`/src/Contents.json` in the image). `-contentsOfDirectoryAtURL:`,
  `-enumeratorAtPath:` and `-subpathsAtPath:` are all correct, and
  `-URLByAppendingPathComponent:` is correct -- it is the URL-form enumerator alone.
  Apple's is correct, so this is a GNUstep defect, not ours.
- **Why it matters:** `mad inspect` listed **0 members** for a document whose files
  were plainly there (the store header and the element counts, which do not enumerate,
  were right). Framework call sites exist too (`MADArchiveManager.m:146`,
  `MADFileUtilities.m:64,448`, `UIDocument+Extras.m:23`) -- their suites pass, because
  none of them depends on the enumerator's URLs carrying the directory, so they were
  left alone rather than churned.
- **Now:** the CLI's member list uses `-subpathsAtPath:` (relative paths are what the
  list is made of anyway), which is correct on both platforms. The probe reports the
  GNUstep behaviour as a NEED, so a GNUstep release that fixes it shows up in
  `--probe` rather than going unnoticed.
- **Test:** the probe's report item (counted, never fatal).

### BUG-007 — Original Linux intermittent MADQLTests failure is unexplained and unresolved
- **Component:** Linux headless CTest suite / `MADQLTests`
- **Status:** Investigate (underlying intermittent failure unresolved; diagnostic visibility is corrected separately in `BUG-008`)
- **Where:** `Linux/Tests/MADQLTests.m` (CTest target `MADQLTests`, CTest #102) and the `Linux/build.sh` CTest failure path; original master run `49985140969`, job `154075311507` attempt 1.
- **Evidence:** `MADQLTests` failed in 4.16 s with 134/135 suites passing and exit 8; the old reporter lost the assertion behind interleaved parallel output (the diagnostic-visibility defect fixed separately in `BUG-008`). Retry job `154086611802` passed; ten baseline attempts (five isolated and five full parallel) using unchanged product passed (`MADQLTests` 33 tests, 1 need, 0 failed; 135/135 parallel). No failing method was reproduced and no cause is established; the new bounded reporter captures future failure assertions but did not explain this historical run.
- **Impact:** The required Linux verification can fail intermittently on unrelated changes, while green retries leave the underlying cause unknown. Scope (test race, harness/environment timing or product bug) is unproven; the failure cannot be claimed resolved.
- **Next decision / missing proof:** If it recurs, use the bounded failure report/`LastTest.log` assertion and isolate reproducibility before any timing, test or product change. Do not treat green retries or `BUG-008`'s reporting fix as resolving this failure; no speculative change is authorized.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `mad refresh` over MySQL aborted: a category is not a symbol, so the linker dropped it
- Three `Rptq…+extras.h` imports were spelled in the wrong case, which only a case-sensitive filesystem can see
- The pinned cross-platform export digests went stale on the Apple side
- BUG-008 — Linux CTest failure diagnostics lost the failing assertion behind interleaved output (fixed in merged PR #117; full text and test in [`BUGS_FIXED.md`](BUGS_FIXED.md))

## Compressor build tooling

### BUG-097 — Parallel Compressor ensure phases removed each other's build lock
- **Component:** Compressor build driver (`Compressor/build.sh` ensure lock)
- **Status:** Confirmed (reproduced on merged master `5a3a61d36`; first fix on PR head `77d505292` still had a stale-recovery claim race, reproduced on the Mac by an ordered probe and a new regression; corrected on `fix/compressor-lock-ownership`, pending merge)
- **Where:** `Compressor/build.sh` (`acquire_lock`, `release_lock`, `main`).
- **Evidence:** On master `5a3a61d36` (macOS verification job 163074522323, building the `MAD Designer` test target) parallel "Ensure Libraries" phases failed with `Compressor/build.sh: line 202: .../build/.ensure.lock.d/pid: No such file or directory` after one process's second cleanup removed a successor's lock directory. The permanent regression `python3 -I Compressor/tests/ensure_lock_test.py` drives the real `build.sh` CLI in a disposable fixture with bounded pausable `mkdir`/`cat`/`rm` shims. On original master the original 8-test suite failed 4/8 (predecessor exit removes a successor before/after its pid write, a delayed contender removes a live replacement on an old dead pid, interrupted holder exits 1 instead of 143). On reviewed PR head `77d505292` an ordered Engineering Director probe reproduced recipe overlap in 3/3 trials on the Mac: a delayed contender claimed a live replacement's pid, the replacement released while its pid was moved, a third process acquired the directory, and the contender then deleted that live replacement's directory on seeing the old owner dead. The added regression `test_claimed_pid_release_and_delayed_stale_removal` fails on `77d505292` with “B's lock directory is missing after W2's stale removal” (8 of 9 pass); the correction passes 9/9 including six consecutive full-suite repeats. The corrected lock serializes both owner release and stale breaking by atomically claiming the pid file (`mv` to `pid.release.$$` / `pid.break.$$`); only the successful claim holder removes the directory, a missing pid is neither assumed ours nor stale, and a live replacement's claimed pid is restored untouched.
- **Impact:** Overlapping ensure phases could break each other's exclusive lock, fail a consuming target's build (for example MADPostgres while building the Designer tests), or run concurrent library maintenance against shared artifacts.
- **Next decision / missing proof:** Keep the 9-test regression and move this entry to `BUGS_FIXED.md` after merge. The build lock keeps one owner-checked EXIT cleanup path, status handling and no age-based eviction; an abrupt termination between `mkdir` and the pid write, or between moving the pid file aside and completing a release or stale-lock break, still leaves an ownerless directory needing manual removal, as documented in `Compressor/build.sh`.

## Build wiring (Xcode references)

Found while doing ROADMAP §2.1. These are project-file defects, not source defects:
a reference in a `.pbxproj` that names a path which does not exist, or a build
setting that names a platform no target can build for.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The MAD Viewer target has not linked since `09e0e7b8d`
- Three library references named directories that were never created
- Five library search paths named directories that were never created
- The workspace pinned MADTds with an absolute path
- CLI/build.sh named a machine-specific DerivedData directory
- MADMySQL linked every build with a stray `-v`
- The app target defined SQLITE_ENABLE_COLUMN_METADATA for nothing
- A macOS build cannot be wired from search paths alone

## Already fixed (for reference)

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- MADFoundation batch: ten defects, each caller-audited first
- MADCocoaExtensions batch: seven defects, one deliberate non-change
- `MADDataTableFast -objectAtRow:column:` ignored its `column` argument
- `sqlite3_mprintf` was passed the SQL as its format string (8 sites)
- `MADDataTable` base class failed silently instead of trapping
- `MADDataTableFast -addRow:error:` was unprotected while a bulk insert ran
- A reloaded `MADDataTableFast` trusted a row counter that could be stale
- `MADDesignerTestConnection.m` was an empty template that still ran

## Test infrastructure (not product bugs)

### BUG-098 — `MADOrdinaryReportTests` open/close helpers collapsed completion states, let dependent work continue and lost document cleanup responsibility
- **Component:** UIKit `MADOrdinaryReportTests` document lifecycle helpers (`openDocument:error:`, `closeDocument:`, `pumpUntil:timeout:`), cleanup tracking and their tests.
- **Status:** Confirmed (observed on merged base `8000e7099` with a controlled test seam in a temporary probe; test-only fix at `193508bac`, lifecycle correction after independent review at `cc32622c5` on `fix/designer-test-reliability`, pending merge).
- **Where:** `MADDesigner/Targets/MADDesignerUnitTests/MADOrdinaryReportTests.m` `openDocument:error:`, `closeDocument:`, `pumpUntil:timeout:`, `startRefreshChainForDocument:refreshOperation:`, `runRefreshChainForDocument:errors:`, `MADOrdinaryReportTestDocumentGuard`, `finishTestCleanupWithTimeout:` and `tearDown`.
- **Evidence:** Hosted job `163041823163` recorded one failed assertion at `testCancelledRefreshKeepsPriorVerifiedPublicationAndCleansStaging` around line 931 (open) and an 88.64-second token delay in a system log; the test continued into refresh after open failed. That hosted delay was not reproduced and no causal attribution to a token service, runner load or product code is proved. On base `8000e7099` a temporary controlled-document probe against the real helpers recorded: completion NO took 0.009 s and returned `MADOrdinaryReportTests` code 3 `UIDocument could not open the report.`; missing completion timed out after 15.003 s (configured 15 s) with the identical code 3 and message; close completion NO returned without surfacing failure at 0.000 s; close missing completion returned void at 15.000 s with no failure reported. Because XCTest assertions are non-fatal and no helper recorded a successful open prerequisite, a failed open left the next refresh/publication statements runnable. On `184bafb7b` an independent-review probe reproduced the lifecycle findings: after a timed-out open and late successful completion the document was untracked with zero close requests (`late-open opened=0 tracked=0 refresh=0 openReqs=1 closeReqs=0`); after a rejected close it was untracked (`rejected-close opened=1 closed=0 tracked=0 refresh=0 closeReqs=1 closeDeliveries=1`); tearDown deleted the directory while a deferred close was still pending (`teardown opened=1 dirExists=0 closeReqs=1 closeDeliveries=0 pendingClose=1`). Refresh eligibility and cleanup responsibility are now separate; cleanup is bounded at 5 s for teardown, waits for in-flight closes without issuing concurrent duplicates, retains directories when closure cannot be established, and per-document callbacks do not mutate test-case state.
- **Reproducer:** On base `8000e7099`, run a controlled `MADocument` seam returning completion NO or never completing open/close against the helpers. On `cc32622c5`, the deterministic seam tests `testHelperOpenAndCloseCompletionYESReportSuccess`, `testHelperOpenCompletionNOReportsRejectionAndSanitizedCause`, `testHelperOpenMissingCompletionTimesOutAndLateCallbackCannotSatisfyNextOperation`, `testHelperCloseCompletionNOReportsRejection`, `testHelperCloseMissingCompletionTimesOutAndLateCallbackIsIgnored`, `testFailedOpenRefusesRefreshChainForRejectionAndTimeout`, `testLateSuccessfulOpenAfterTimeoutIsClosedOnceDuringCleanup` and `testCleanupWaitsForDelayedCloseWithoutDuplicateRequest` exercise the same real helpers with short configured limits, verify close request counts, cleanup ordering, retained directories on bounded cleanup and no duplicate closes. The focused `MADOrdinaryReportTests` class passed 29 tests with 0 failures and 0 skipped.
- **Impact:** A slow or rejected open could be reported as one generic failure regardless of whether completion returned NO or never arrived; close rejection and close timeout were invisible; dependent refresh/publication work could proceed against a document that was not open; timed-out opens, rejected/timed-out closes and asynchronous teardown could leave open documents or delete temporary directories before closure completed, obscuring the actual cause.
- **Next decision / missing proof:** Move this entry to `BUGS_FIXED.md` after the fix merges. The hosted 88.64-second delay remains unresolved and must not be attributed without observable evidence; the helper diagnostics now report completion state, monotonic elapsed time, configured limit, safe document/publication state and only sanitized error domain/code causes. If teardown's 5 s bound expires before an open/close settles, the directory is retained rather than deleted; a late successful open then requests one cleanup close but directory deletion remains deferred.

### The XCUITest runner sees an empty accessibility tree for the app
- **Status:** Still open
- **Where:** `MADDesigner/Targets/MADDesignerUITests`
- **Behavior:** Every XCUITest query against the running app -- down to
  `app.debugDescription` -- reports no elements at all, so no UI assertion can
  pass in this environment.  The simulator exercise (open a sample, walk the
  three tabs) is instead driven with the app's launch arguments (see
  `AppDelegate.m`: `-UITestOpenSample`, `-UITestSelectTab`) and verified by
  screenshot.  `MADDesignerUITests.m` documents this and is intentionally empty.
- **Found during the store migration; not investigated.**

### `MADDesignerUnitTests` was misconfigured and had not built in some time
- **Where:** `MADDesigner/MAD Designer.xcodeproj/project.pbxproj`,
  `MADDesigner/Targets/MADDesignerUnitTests/MADDesignerUnitTests.m`
- **Behavior:** Four separate pre-existing faults, all now fixed:
  - `IPHONEOS_DEPLOYMENT_TARGET` was `12.0` on both `MADDesignerUnitTests` and
    `MADDesignerUITests`, below the 15.0 floor this toolchain supports.
  - `INFOPLIST_FILE` pointed at `MADDesignerUnitTests/Info.plist`; the file is at
    `Targets/MADDesignerUnitTests/Info.plist`.
  - The unit-test target's Frameworks phase was empty. `BUNDLE_LOADER` resolves
    undefined symbols against the host *executable* only, not against the dylibs
    the app links, so `_OBJC_CLASS_$_MADQueryTest` and the other framework classes
    the tests use had to be linked explicitly.
  - The test file itself was the Xcode template plus a `testExample` that opened a
    live RDS instance in `us-east-1` with hardcoded credentials, against APIs that
    no longer exist. It was rewritten around the app's own helper categories and
    framework consumption.

### XCTest assertion macros split on commas inside square brackets
- **Where:** any test file using `XCTAssert*(...)`
- **Behavior:** The preprocessor separates macro arguments on commas that are not
  inside *parentheses*, so `XCTAssertEqualObjects(a, [Foo bar:baz, qux])` is torn
  into `expression2` and a stray variadic argument and fails to parse, with the
  error reported at the end of the statement rather than at the comma. Wrapping the
  send in parentheses, or hoisting it into a local first, fixes it. Worth knowing
  because the messages the app's conditions take are often two-argument sends.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADTestReportFormatter` was blocked, and the reason recorded was wrong
- Two parallel Linux suites raced over the same London fixture and sample database

## Conventions (not product bugs)

### Nullability and error reporting are not uniform across the program
- **Status:** Policy decided 2026-11-29 -- the convention is
  [`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md); the tree
  remains non-uniform, and adoption is
  [`TASKS.md` §20.6](TASKS.md#206-nullability-and-error-adoption-at-the-driver-boundary).
- **What:** Three related conventions are applied ad hoc:
  - **Parameter nullability:** some parameters are annotated `nonnull`; many are
    not, so a signature alone does not say whether nil is tolerated.
  - **Nil-argument behaviour:** the program has not decided to throw on nil
    parameters.  Some methods raise an `NSException`, some `@throw` the `NSError`
    object itself (`MADDataTable`'s caching pair), some return `NO` and fill an
    out-parameter, and some tolerate nil silently.
  - **Error format:** there is no uniform error domain, code range or `userInfo`
    contract; `MADDataTable` alone uses two domains
    (`NSStringFromClass([MADDataTable class])` with negative codes, and
    `MADDataTableErrorDomain`), and other classes define their own.
- **Why record it:** a caller cannot tell from a declaration how to handle a nil or
  invalid argument, and the same failure is reported in three different shapes.
  Choosing one convention is a project-wide design decision, not a one-file fix.
- **Mitigation (2026-10-18):** `MADDataTable -cacheWithUrl:error:` and
  `-loadFromCacheWithUrl:error:` now carry `///` comments naming their nil-URL throw.
  The rest of the program still has no convention.
- **Policy (2026-11-29):** the three outcomes, the `error:` parameter rules, boundary
  validation, and the domain/code rule are the target state.  The entry stays open until
  §20.6 completes.
