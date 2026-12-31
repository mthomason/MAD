# Receipt v3, verified result ownership and private execution — proposed architecture

**Status:** proposed architecture and specification, **independent-review
reconciliation revision 3 (R1.0D1 Engineering Director clarifications)**;
**R1.0D2A receipt v3 metadata infrastructure implemented (merged in PR #146 at
`8a3ae9103`). R1.0D2B internal verified-result ownership implemented and
merged in PR #148 at `301be271e` (implementation commit `8cbe0f9f1`,
independent-review correction `8b425f033`, SQLite open-binding correction
`2674c5029`). R1.0D3A internal shared verified-result availability observation
and consumption merged in PR #151 at `bfae2a299` (initial implementation/test
commit `781f0d837`, PR #151 correction/tested source `74bbd9308`, base
`6412be583`). R1.0D3B CLI/`serve` verified-result delivery is review-ready on
branch `feat/r10d3b-verified-result-delivery` (base `0c090a379`; PR #154 open,
not merged; test-only compiled harness provisioning, public v3 consumption and
writing still inactive).** The Engineering Director's R1.0D2A assignment (2026-12-27) authorized
production implementation of this revision-3 metadata read contract, canonical
serialization, identity model and semantic validation only; that metadata
infrastructure is implemented in `MAD/Source/MADReceiptV3*.{h,m}`
(implementation commit `20d42fafe` plus independent-review correction `0e2c8a7bd`,
merged in PR #146 at `8a3ae9103`). The R1.0D2B assignment (2026-12-28)
authorized the internal engine verified-result handle, connection factory,
verified map/row byte consumption, adapter fallback and SQLite lifetime
integration only, implemented in commit `8cbe0f9f1` on branch
`feat/r10d2b-verified-result-ownership` (merged in PR #148 at `301be271e`;
correction commit `8b425f033` strengthens live-owner admission, lock ordering,
optional-error classification, finalized snapshot proof and map-budget bounds,
and `2674c5029` records the Linux fail-closed descriptor/SQLite open-binding
correction) with permanent Apple/Linux/Windows tests; it does not activate consumer/delivery integration
(D3), writer activation (D4), derived layout identity (D5), native
presentation/recovery (D6), a compatibility baseline or historical snapshots,
which remain unimplemented and unapproved. Nothing in this document authorizes other production source,
test, persistent-format, UI, CI or dependency changes, other
R1.0D/R1.0E implementation, or merge. The owner-approved directions are only
those recorded in [`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md) §1–§4
(D1–D4) and the owner/Engineering Director directions summarized in §0.1
below. No final persistent specification or compatibility baseline is adopted
here. Revision 3 records approved Engineering Director clarifications only:
canonical receipt serialization (§5.2), privacy-consistent opaque source
identities (§2.3, §5.3, schema and examples), commit-attempt `publishedAt`
finalization and maintenance revalidation (§4.2–§4.5), verified-result adapter
proof/fallback requirements (§3.3–§3.6), and activation prerequisites (§10.1).
The R1.0D1 streaming SHA-256 component is implemented separately as shared
infrastructure; R1.0D2A implements metadata infrastructure only, and R1.0D2B
implements the internal verified-result ownership/content-verification path
without enabling writer, CLI, `serve` or native consumer behavior.

**Base revision:** `f5aebeb0b` (merge of PR #142, R1.0C revision 2; R1.0B
originated at `bef96a590`). Revision 3 applies the Engineering Director
clarifications requested with the R1.0D1 assignment and reconciles the
independent architecture review of commit
`d1e107469aa7d9325e382be17a794b7caab3f17d`; it merged in PR #143 at
`34c35e383` (implementation branch `feat/r10d1-streaming-sha256`). R1.0D2A is
based on master `282a9b55e` (merge of PR #145, BUG-083 owner-private managed
result storage). Production receipt v3 writer/consumption behavior remains
unimplemented.

**Related records:** [`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md),
[`MAD_LAYOUT_CACHE.md`](MAD_LAYOUT_CACHE.md),
[`MAD_REFRESH_PUBLICATION.md`](MAD_REFRESH_PUBLICATION.md),
proposed machine schema [`MAD_RECEIPT_V3_SCHEMA.json`](MAD_RECEIPT_V3_SCHEMA.json),
architecture decisions [`../decisions/README.md`](../decisions/README.md) and
receipt conformance assets
[`../../../scripts/conformance/README.md`](../../../scripts/conformance/README.md),
[`../registers/BUGS.md`](../registers/BUGS.md) (`BUG-073`, `BUG-079`,
`BUG-080`, `BUG-081`, `BUG-082`, `BUG-083`, `BUG-084`),
[`../registers/TECHNICAL_DEBT.md`](../registers/TECHNICAL_DEBT.md)
(`DEBT-016`–`DEBT-019`), [`../registers/DESIGN_ISSUES.md`](../registers/DESIGN_ISSUES.md)
(`DESIGN-008`, `DESIGN-014`–`DESIGN-017`),
[`../registers/UI_COVERAGE.md`](../registers/UI_COVERAGE.md) (`UI-027`,
`UI-104`, `UI-114`, `UI-115`).

**Decision-status labels used below** (provenance is kept distinct throughout):

- **Owner direction** — product/engineering direction stated by the owner in
  the R1.0G record and the R1.0C review context. It constrains the design but
  does not approve a specific schema, implementation or persistent format.
- **Engineering Director direction** — architectural corrections required by
  the Engineering Director's independent review (identity separation, private
  results, verified-result ownership, receipt commit authority, digest outside
  the publication lock, metadata integrity, save/promotion semantics, explicit
  verification states/streaming limits, historical categories, layout/version
  boundaries, parameter UX, staged delivery).
- **Engineering Director recommendation** — this document's proposed choices
  that still require approval before implementation.
- **Experimental observation** — measured or reproduced on 2026-12-27 using
  synthetic data in the private R1.0C evidence package; not a production
  estimate or a cross-environment guarantee. Original measurements and new
  review experiments are distinguished in §3.7.
- **Proposal awaiting approval** — normative design detail that must be
  approved before R1.0D/R1.0E implementation.

---

## 0. Reconciliation summary and provenance

### 0.1 Owner and Engineering Director directions (recorded, not inferred)

**Owner direction (product and engineering context):**

- The owner previously ran a commercial Crystal Reports viewer business whose
  workflow was: shared report definitions, private local execution,
  user-supplied runtime parameters, different users viewing different data from
  the same report, viewing/refreshing/printing/exporting/emailing, and a
  desirable future centralized reporting processor. A future GUI may preserve
  historical runs (for example quarterly closings) and reopen them offline.
- There is no pre-release compatibility maintenance burden and no permanent
  backward-compatibility baseline is designated.
- Whole-file SHA-256 over finalized row files and retained maps is the agreed
  integrity direction; accelerated streaming implementations must use
  established system/existing libraries with portable `MADSHA256` fallback;
  composition uses per-entry content verification plus whole-receipt
  relationship/completeness validation; verified-reader ownership is shared;
  result storage is private by default and result sharing is explicit;
  preserved historical results should be supported where practical; no new
  migration infrastructure is created for development-era caches; there is no
  implicit refresh, reconnection or result substitution; no authenticity or
  key-management/signing project is in scope; no long-duration reliability
  campaign is required.

**Engineering Director direction (independent review corrections):**

1. Separate the conceptual identities: report document, saved definition
   revision, execution-affecting definition, execution context, execution/run,
   result generation, content identity, presentation/layout identity and
   historical snapshot. Parameters are execution inputs, not execution
   identity; a report may execute repeatedly with identical parameters and
   legitimately obtain different data.
2. Results are private by default to the execution environment/user, never
   implicitly shared because users open the same document or supply the same
   parameters. Parameters select input, not authorization. Current cache and
   context behavior must be separated from proposed guarantees. Do not build a
   server, scheduler or enterprise authorization system.
3. An engine-owned verified-result lifetime/ownership contract must bind SQLite
   consumption to verified content. The Engineering Director reproduced the
   pathname-replacement defect: verified file holds 1250 while the pathname is
   replaced by a same-size valid database holding 1350, and a new read-only
   SQLite connection through the pathname reads 1350 although the original
   verified descriptor remains open. No uncontrolled pathname reopen may
   automatically inherit verified status; the parsed map must correspond to the
   verified bytes.
4. The authoritative receipt's successful atomic durable publication is the
   committed generation. Separate before-commit, attempted atomic replacement,
   replacement succeeded but durability confirmation failed, confirmed commit
   and post-commit maintenance. Do not automatically roll back a confirmed
   commit for auxiliary maintenance failure; disclose exact committed/
   unconfirmed state on cancellation or I/O failure.
5. Expensive multi-GB digests must not run while holding the shared publication
   lock (default 30 s acquisition timeout; Windows measurement ~3.7 s/GiB).
   Prepare/digest outside the lock under exclusive staged-generation ownership
   and staging leases; revalidate required preconditions under the short commit
   lock without trading correctness for lock duration.
6. `publishedAt` is not merely informational: `MADCLICheckResultAge` uses it for
   `--max-age-seconds`. Protect receipt metadata integrity (timestamps/freshness,
   associations, definition/parameter binding, storage/capabilities, entry
   completeness, declared columns) against accidental corruption, while not
   claiming authenticity or coherent-replacement resistance.
7. Saving/editing must not make old result data appear newly refreshed.
   Investigate `restampReceiptAfterSaveFromDigest:toDigest:error:` and define
   when data can remain valid when presentation-only change is proven;
   execution-affecting changes never silently restamp onto incompatible data.
8. Separate metadata-only inspection from content verification and define exact
   states and delivery guarantees; do not claim already-delivered streaming
   bytes can be withdrawn.
9. Three result categories: working/session, managed published cache, and
   explicitly preserved historical snapshot. Preserve historical results where
   practical with labelled read-only recovery and explicit acknowledgement;
   unattended processing must not silently accept unverified historic data;
   confirmed invalidity cannot be overridden by legacy opt-in. Record future
   snapshot requirements in `DESIGN-016`; do not design/implement the snapshot
   format now.
10. Derived layout identity binds the authoritative entries actually consumed,
    including non-root node layouts; root-only binding must not authorize
    unrelated node layout reuse. Keep receipt envelope, row storage, logical
    field contract, derived layout and future snapshot versions separate.
    Parameter UX must be recorded for native apps and future centralized
    processing without exposing sensitive values.

**What remains unapproved:** every specific field, schema, algorithm posture,
cache/context binding format, commit ordering, delivery policy, compatibility
policy, UI workflow, PR sequence and snapshot format below is a proposal or
recommendation unless explicitly labelled owner/Engineering Director direction.
No register entry records a preference as approved.

### 0.2 Disposition of independent-review topics

| Review topic | Where addressed | Core change from first draft |
|---|---|---|
| Conceptual identity model | §1 | Added separate document revision, execution-definition digest, execution provenance, context binding, publication ID, content identity, layout identity and snapshot categories; identity/ownership matrix |
| Private execution and future centralized processing | §2 | Current cache/privacy behavior separated from proposed private store and opaque execution-context binding; scenario matrix; explicit sharing boundary; no auth/scheduler build |
| Verified-result ownership and file identity | §3 | Engine-owned verified-result handle, descriptor/connection ownership, map-from-verified-bytes, no pathname reopen inheritance; approaches and cross-platform experiment results |
| Publication commit semantics | §4 | Receipt atomic durable commit is authoritative; auxiliary maintenance failures never roll back; indeterminate durability outcome; full failure-state table |
| Publication lock duration | §4.2–§4.3 | Digest/preparation outside publication lock under staging lease/ownership; short commit critical section; sufficiency and residual limits |
| Receipt metadata integrity and associations | §5 and §8.1 | `metadataSha256`, `publicationId`, execution/document identity fields, map markers, `queryIdentifier` per entry, completeness/association validation; `publishedAt`/`executedAt` classified; accidental-vs-coherent boundary |
| Saving, editing and promotion | §7 | Immutable receipts; no v3 restamp; execution-definition compatibility replaces whole-file staleness; provenance/freshness preserved; promotion requires recorded provenance |
| Metadata verification and streaming delivery | §6 | Explicit states (`discovered`…`unverified-historical`), availability/rowCount semantics, no output before initial verification, atomic file staging vs non-retractable streams, surface table |
| Historical results and compatibility | §8.2–§8.4 | Three categories, explicit preserved snapshots independent of cache pruning, unattended refusal, non-overridable confirmed invalidity, DESIGN-016 requirements |
| Derived layouts and field-type evolution | §9.1–§9.3 | Per-consumed-entry content binding including nodes, layout verification class, five separate version boundaries, capability-gated field contract |
| Runtime parameter UX | §9.4 | Interactive refresh-time parameter entry recorded for native apps; shared declarations; context display; no silent relabelling |
| Schema examples and implementation sequence | §5.7, §10 | Four complete validated examples; schema + semantic negative/boundary cases; writer activation gated after required readers and consumption; digest component independent; no permanent dual-write |
| R1.0D1 Engineering Director clarifications | §2.3, §3.3–§3.6, §4.2–§4.5, §5.2–§5.3, §5.7, §8.1, §10.1–§10.2 | Canonical receipt JSON and `metadataSha256` rules; opaque source identities with no raw endpoint persistence; commit-attempt `publishedAt` finalization under lock and maintenance identity revalidation; per-adapter new-connection proof/fallback; D4 activation prerequisites (safe rendering/layout bypass, native withdrawal/refusal, BUG-083/084) |

---

## 1. Conceptual identity and ownership model

### 1.1 Definitions and distinctions

| Concept | Meaning | What it is **not** |
|---|---|---|
| **Report document** | The portable `.mad` container/store object at a storage location; owns definition, layout and source configuration. Path/URL is a locator, not identity. | Not rows, not a result, not a per-user authorization grant |
| **Saved definition revision** | A specific explicitly persisted revision of `.mad` bytes, identified by `documentRevisionSha256` for provenance. Save/Save As can change it without executing queries. | Not execution time, not freshness, not necessarily an execution-affecting change |
| **Execution-affecting definition** | The conservative projection of the document that determines materialized query results: query graph, selected/output fields, filters, joins/links, query-layer grouping/sorting/limits, aggregation/formula definitions evaluated before or during materialization, parameter declarations (types/defaults/scopes), data sources and source-resolution configuration, composition relationships and MADQL program/definition semantics. Identified by `executionDefinition = {scheme, digest}` (`MAD-EXECUTION-DEFINITION-V1` proposed). | Not layout/presentation edits, not document path alone, not parameter runtime values, not raw saved UI/session state |
| **Execution context** | The environment/principal whose access and source resolution govern an execution: OS user/session profile, application/installation trust context, effective non-secret source endpoints and resolved relative paths, authorization/account/profile identity where determinable, credential-context binding and runtime overrides. Receipt stores an opaque local binding, never credentials or raw sensitive values. | Not the report document; not parameter values; not content verification; not a guarantee that offline reads detect later permission changes |
| **Execution / run** | One actual attempt to execute a definition with specific parameter values in a specific context. Identified by `execution.id` and materialized at `executedAt`; a retry is a new execution even with identical inputs; failure/cancellation may produce no generation. | Not the report; not a generation; not a publication event; not equal to its parameters |
| **Execution parameter values** | Typed runtime inputs selecting/filtering data for one execution; receipt carries declaration digest and keyed value fingerprint, never plaintext sensitive values. | Not authorization; not execution identity by itself; changing them never relabels old rows |
| **Publication / commit** | The atomic durable act that makes a set of finalized result entries current under one receipt and a unique `publicationId`; has a commit-attempt `publishedAt` timestamp (§4.2). Promotion of an earlier execution creates a new publication while preserving original execution provenance. | Not the execution itself; not necessarily when rows were produced; not reversible after confirmed commit |
| **Result generation** | One immutable materialized result entry (root or node): UUID generation token, physical row database and retained column map, ordered columns, row count and integrity object. | Not a promise of authenticity; not a reusable byte identity across re-executions |
| **Publication unit** | The root result entry plus all required node entries belonging to one execution/publication receipt. | Not arbitrary files found in a cache directory |
| **Content identity** | SHA-256 digests and exact byte lengths of finalized row-file and retained-map bytes for a generation (plus storage/capability/column contract tokens). Answers "are these exact bytes those published?" | Not execution time, not who produced them, not authorization, not semantic correctness of values |
| **Publication metadata** | Receipt fields describing provenance and associations (IDs, timestamps, definition/parameter/context bindings, sources, node map, columns, capabilities, integrity objects), bound by `metadataSha256` and cross-checks. | Not display formatting; not a signature |
| **Presentation/layout identity** | Render/layout inputs (engine, platform, locale, geometry, layout definition, render query/node) plus the exact authoritative entries and content identities actually consumed. Identified by derived `MAD-LAYOUT-DEPENDENCY-V2` (proposed). | Not authoritative rows; not proof of content integrity on its own |
| **History / snapshot** | An explicitly user-preserved, immutable, cache-independent bundle of a definition/layout revision, execution provenance, result entries/content identity, field/storage version, confidentiality-scoped metadata and optional rendered artifact, reopened read-only offline. | Not a copy of a machine-local cache directory; not a managed disposable cache; not a verification of live permissions |
| **Derived/auxiliary objects** | Layout `.madac` caches, verification-state records, telemetry, stable compatibility map, format marker, export staging, verification journals if any. Disposable and never authoritative over receipt/content. | Not evidence of verified content unless explicitly derived from verified entries |

### 1.2 Existing, new, derived and future objects

| Object | Status at `bef96a590` | Proposed status |
|---|---|---|
| `.mad` document store, saved revisions | Existing | Add execution-affecting projection digest for v3 compatibility; revision hash retained as provenance |
| Classic and MADQL query execution | Existing; session preview result; no durable execution ID/time object | Record execution ID, `executedAt`, definition snapshot identity and context binding for v3 |
| Published generation row DB + retained map | Existing; v1/v2 receipt, no content binding | Existing physical files with v3 content identity and map markers |
| Receipt `generation.json` v1/v2 | Existing | v1/v2 remain readable where practical (`content: not-checked`); no longer emitted after v3 activation; v3 is a new strict envelope |
| Stable map `*.mdcache`, `publication-format.json` | Existing commit/legacy helpers participating in commit order | Auxiliary compatibility/maintenance artifacts for v3; never authoritative after a committed v3 receipt exists; stale allowed and reconciled |
| Publication lock/pins/staging leases/parameter key | Existing | Same coordination primitives; staging leases own candidate generations during outside-lock preparation; add private context key/permissions |
| Wire/verification state, export staging, telemetry, layout `.madac` | Existing derived | Verification-state contract; content-bound layout identity v2; staging/destination policy; telemetry remains non-integrity |
| `executionDefinition` digest, context binding, `metadataSha256`, `publicationId`, map markers | New proposed | In receipt v3 / retained maps |
| Explicit historical snapshot format | Future (`DESIGN-016`) | Requirements only here; format/UI not designed or authorized |
| Centralized scheduler/service-managed result distribution | Future product direction | Boundary/requirements only; no server/scheduler/authorization implementation in scope |

### 1.3 Compact identity and ownership matrix

| Object | Identity inputs | Owner / scope | Default visibility | Lifetime and authority | Mutability |
|---|---|---|---|---|---|
| Report document (`*.mad`) | Storage locator plus saved bytes; `documentRevisionSha256` for a saved revision | User/document owner | Shared as document author intends | Until user deletes/replaces; authoritative definition/layout | Explicit save/Save As only; open/query/render/export never save |
| Execution-affecting definition | `MAD-EXECUTION-DEFINITION-V1` digest of conservative execution projection | Document owner | Same as document (contains no result rows) | Determined by saved/working definition revision | Changes with document edits; digest changes conservatively when equivalence unproven |
| Execution/run | `execution.id` (UUID), `executedAt`, definition/parameter/context snapshot bindings | Execution environment / process operation | Private result metadata by default | One attempt; not reused/relabelled | Immutable provenance |
| Execution context binding | `MAD-EXECUTION-CONTEXT-V1` keyed opaque binding/keyId; scope `user-local` in this proposal | Local OS user/profile/cache store | Private; never portable credentials/raw values | Re-established per operation/context; key rotation/context loss fails closed | Not editable; changing context requires explicit new execution/snapshot sharing |
| Receipt + publication metadata | `publicationId`, `generation`, `metadataSha256`, execution/document fields, parameters/sources, capabilities, nodes/columns, integrity objects | Publication cache (private local store by default) | Private to execution context; never implicitly shared | Current receipt replaced atomically on commit; v3 committed receipt immutable; auxiliary files disposable | No restamp of committed v3 receipt; new commit creates new receipt/publicationId |
| Result generation files | Generation UUID, file names, byte lengths/SHA-256 of finalized row DB + retained map, storage/column contract | Generation / publication; pins/staging leases protect lifetime | Private cache by default | Managed cache generation; retained while current/pinned/previous as policy; disposable only when unreferenced; confirmed failure evidence preserved | No MAD writer after publication; external mutation detectable by digest/identity checks; never edited in place |
| Content identity | Whole-file SHA-256 + byte lengths + `rowStorage`/column contract tokens | Receipt entry | Same as receipt | Bound to exact bytes; invalid on any byte change | Immutable assertion; re-verify creates new epoch or new generation on refresh |
| Layout/presentation identity | Engine/platform/locale/geometry/layout definition + consumed entries' content identity + verification class | Derived `.madac` cache / operation scratch | Disposable cache (session scratch private) | Rebuilt on mismatch; never authoritative for rows | Rewritten/deleted at will; never promotes unverified rows |
| Map marker (`madPublication`) | `publicationId`, `entryGeneration`, `queryIdentifier`, receipt version | Inside retained map bytes | Same as map | Bound via map digest to receipt | Only written before commit for new generation; committed map immutable |
| Session/working result | Process/operation identity, in-memory/temp session directory; no receipt | Process/user session | Private session | Disposable; publish/promote explicitly to managed result with recorded execution provenance | Not verified; cleared on replace/exit; layout/export scratch private |
| Explicit historical snapshot | Snapshot manifest version, captured definition/layout revision, execution provenance, entries/content identities, field/storage versions, redacted metadata, optional rendered artifact | User who preserved it; future retention/access policy | User-controlled explicit sharing/export; private by default | Independent of cache pruning; user-controlled deletion; read-only offline | Immutable once created; provenance preserved exactly |
| Centralized managed result (future) | Server job/run identity, tenant/authorization scope, result generation and distribution record | Central service/administrator | Controlled by server authorization/distribution policy | Outside current cache model | Not designed/implemented here |

### 1.4 Identity rules (normative proposal)

1. **Path ≠ document ≠ content.** A document path locates a saved revision; a
   generation token locates a materialized result entry; content identity binds
   exact bytes. Moving or Saving As a document does not silently transfer,
   verify or relabel a result under another namespace/context.
2. **Parameters ≠ execution.** Identical definition, parameter values and
   context can legitimately produce different result content on different
   executions (source data changed). Every execution gets a new execution ID;
   a new publication gets a new publication ID; generations and content
   digests are new. Old executions are never overwritten to look newer.
3. **Authorization ≠ execution identity.** Authorization/access context is an
   input to execution context and governs whether a computed result may be
   reused/shown; a parameter selects input rows for an authorized execution,
   not permission to access data. Offline content verification is not live
   authorization.
4. **Content verification ≠ authenticity.** Whole-file digests and receipt
   metadata checks detect accidental corruption, incomplete operations and
   association inconsistencies under D3; a coherent rewrite of files and
   metadata is outside the guarantee (no signing/key management).
5. **Presentation ≠ data.** Display format/layout changes are presentation
   unless proven to affect materialized query results; presentation reuse never
   authorizes unverified data or unverified layout output.
6. **Retention ≠ identity.** Cache pruning, pins, explicit historical snapshots
   and the current receipt are lifetime/ownership policies, not alternate
   identities. Deleting a disposable cache is not invalidation of the report
   definition; creating a snapshot does not make its rows a current verified
   result under another context.
7. **Freshness ≠ save time.** `executedAt` records when data was produced;
   `publishedAt` is the commit-attempt timestamp of the successfully published
   receipt (§4.2); document saves, presentation edits and promotion must not
   rewrite `executedAt` or make old rows appear newly refreshed.

---

## 2. Private execution, cache ownership and future centralized processing

### 2.1 Boundary

Owner direction requires shared report definitions and private local execution
by default: results belong to the applicable execution environment/user, and
different users opening the same report or supplying the same parameter values
must not implicitly share cached results. A future centralized reporting
processor and controlled distribution of saved results are desirable product
directions, **not** work authorized or designed here. No server, scheduler,
tenant system, credential broker or enterprise access-control infrastructure
is introduced. The local engine keeps its current responsibilities; future
central execution must use an explicit service-owned execution/result contract
rather than treating the local cache namespace as an authorization boundary.

### 2.2 Current behavior at `bef96a590` (source inspection and observation)

| Aspect | Current implementation | Consequence |
|---|---|---|
| Cache root | `MADURLFactory` resolves caches via `NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask)` on Apple/GNUstep (application-group container on iOS where configured) and per-user Windows profile paths; `MADDocumentExecution` falls back to system temporary/cache paths | Normally separated by OS user, but not by database account, credential profile, session, machine/installation or document revision; a misconfigured/shared cache root or network home can expose files |
| Namespace | `MADDocumentStore` hashes the canonical document path (with case-probe handling, see BUG-081) into the cache namespace | Same document path under same OS user shares namespace regardless of authorization context, saved revision or machine; Save As changes namespace and currently clears verification/session cache |
| Permissions | Directory creation via Foundation APIs with default umask; observed synthetic fixture under umask 022: cache namespace directories `0755`, `.maddb`, `.mdcache`, `generation.json` `0644`; telemetry and `.publication-param.key` `0600` | Row databases, maps and receipts are readable by other local OS users wherever parent traversal permits; **BUG-083** records the observation. The parameter key's restrictive mode does not make row files private |
| Parameter identity | Per-cache random key `.publication-param.key` mode `0600`; HMAC-SHA256 over typed values with keyId; values never stored | Prevents plaintext values and detects value mismatch within the same cache key; key is not portable and does not bind authorization context; v2 fingerprint alone does not distinguish two DB accounts with identical parameter values |
| Context | Receipt records `sources` endpoint metadata (driver/host/port/database/instance, no credentials); no user/credential/account/context identity is recorded | Same OS user switching DB accounts/profiles can reuse a cached result computed under another account's permissions; cache reuse cannot detect that context changed |
| Session | Session preview uses a private temp session directory/unpublished cache; no receipt | Disposable and not verified; promotion currently creates a new publication with new `publishedAt`, preserving generation but with no explicit original execution provenance field |
| Sharing | No explicit API for distributing a local cache result; the cache directory is shared filesystem storage if permissions/home/network share allow it | Opening the same document on another computer sharing the profile/cache could implicitly reuse files; this is not explicit result sharing |

These are current facts, not claims that all environments are exposed; the
proposed privacy/context guarantees below are **not implemented**.

### 2.3 Proposed private result store and execution-context binding

**Engineering Director recommendation / proposal awaiting approval:**

1. **Private storage by default.** The managed result cache root and every
   namespace/generation file are created owner-private: directory mode `0700`
   (or per-user ACL equivalent on Windows), files `0600` (SQLite DB/map/receipt/
   telemetry/keys) with explicit permission checks rather than relying on umask.
   Existing permissive development-era caches are not migrated automatically;
   they are treated as unverified/context-unbound (see §8) or explicitly
   refreshed. Shared/network cache roots that fail current-user ownership/
   permission checks cannot hold automatically consumable verified results;
   the engine refuses private reuse and directs results to a local private
   store or explicit export/share.
2. **Opaque local context binding.** Receipt v3 carries
   `executionContext = {scheme:"MAD-EXECUTION-CONTEXT-V1", scope:"user-local",
   keyId, binding}`. `binding` is an HMAC-SHA256 (or equivalent keyed digest
   using an existing/established primitive) over a canonical local context
   descriptor; the key is a separate owner-only local cache key (or derived
   from a local private secret) with keyId recorded; rotation/loss fails closed
   to `context_incompatible`. The canonical descriptor covers authorization-
   and resolution-relevant facts available locally, for example:
   - OS user/security principal and applicable sandbox/profile/application
     identity; installation/host identity where cache storage may roam;
   - effective connection profile and authorization identity: driver, source
     binding, resolved host/server/database/instance, database account/user,
     role/profile/tenant where provided by the driver or session override
     (not password bytes; a password change for the same principal/context does
     not by itself change the binding);
   - effective trust/transport policy and session/credential overrides;
   - resolved relative SQLite/source paths and effective database file
     identity available at execution time;
   - execution environment scope (local interactive vs local automation vs
     future managed service; distinct scheme/capability for non-local).
   The descriptor is consumed locally to compute the keyed bindings and is
   never persisted in receipts, filenames, diagnostics or logs: raw hostnames,
   ports, database paths/names, instance names, account names, credentials and
   parameter values never enter v3 receipts. §5.3 `sources` retains only
   non-sensitive source classification (`driver`) plus opaque local keyed
   source identities (`MAD-SOURCE-IDENTITY-V1`) bound to this context key;
   `executionContext.binding` carries the effective authorization/resolution
   context. The exact descriptor fields, key derivation/rotation and whether a
   non-secret display label is retained are owner decisions (§11).
3. **Reuse rule.** A managed publication is automatically consumable only if
   current definition execution compatibility (§7), parameter binding and
   execution-context compatibility match the receipt. If context compatibility
   cannot be established (missing/unknown scheme, different keyId/key,
   moved/roamed cache, different OS principal/profile, changed DB account,
   changed source resolution or session override), automatic row consumption/
   export/print is refused as `context_incompatible` (or `unverified_historical`
   when the files are genuine older/imported data explicitly selected for
   read-only recovery). Metadata inspection may report the incompatibility
   without exposing rows. Never assume permission because the OS user or
   document path matches.
4. **Explicit sharing only.** Cross-user/cross-context sharing is an explicit
   share/export or future historical-snapshot operation, not opening a cache
   directory. Shared files never enter a recipient's private cache as a
   verified current result; the recipient sees labelled imported/historical
   content under explicit acknowledgement, with content integrity checked
   independently if the shared bundle carries its own digest evidence (and no
   claim about the originator's live authorization).
5. **Safe failure and recovery.** Context-incompatible cached results remain
   on disk untouched (no automatic deletion) but are not consumed as current
   data. Users may explicitly refresh (new execution, new credentials if
   needed, new generation/publication) or explicitly export/preserve a
   historical snapshot where supported. Confirmed byte corruption/invalidity
   is never overridden by context or legacy options.

### 2.4 Scenario evaluation: current versus proposed

| Scenario | Current behavior at `bef96a590` | Proposed guarantee (not implemented) |
|---|---|---|
| Document/cache directory on a network share used by different computers | Namespace is path-based; files readable depending share/umask; a user with same mounted path can load generation files; parameter key may travel with cache or be missing; offline files may be consumed without host/context binding | Private local store cannot reside on shared/roamed storage for automatic verified reuse; context binding includes installation/local scope; incompatible context refused; explicit export/share required |
| Two OS users on one machine | Normally separate per-user cache roots; if OS permissions allow reading another's cache (observed `0755`/`0644`), files are accessible and a new user's cache namespace normally differs; a copied directory could be used | Owner-private modes/ACLs; different OS principal/key/context => `context_incompatible`; never implicitly shared; no rows via inspect until explicit recovery/share |
| One OS user switching DB accounts/profiles or session overrides | Same path namespace, same parameter key, same cache; parameters identical can still correspond to different permitted rows; cached receipt v2 has no account/context binding; cached result may be shown | Context descriptor includes effective DB principal/profile/session override; binding differs => refuse automatic reuse; explicit refresh or labelled historical view; password change for same principal remains compatible |
| Identical parameters, different permitted data | Parameter value fingerprint matches (same values) and cache reused despite different authorization context | Parameter selects input among permitted data; context compatibility is checked separately; never infer authorization from parameter equality; offline check does not query provider permissions |
| Local automation/service account / unattended process | Separate OS account if configured, but permissions/umask and context binding absent; temp/cache fallbacks may land in shared or service directories; no interactive opt-in surface | Service account owns its private store/context; unattended mode never silently accepts unverified historical/context-incompatible rows; explicit share only; no GUI/terminal dependency for non-interactive operation |
| RDP / multi-user host / multiple sessions of same OS user | Same per-user cache/profile shared across sessions; different session credentials/overrides or connection profiles share namespace; key same | Context includes credential/session authorization binding; same principal/profile and override-free sessions may share within the same private store only when binding matches, otherwise refused; permissions deny other users; no per-session isolation claim beyond binding |
| Explicit server-managed/centralized execution (future) | Not implemented; no server/scheduler/auth model | Central service executes under its own service/tenant authorization scope and owns result lifecycle; distribution to users is an explicit server-authorized publication; local client does not treat its cache as server authority; requires separate approved design/capabilities |
| Explicit distribution of saved result | Not implemented; users copy cache/document files ad hoc | Explicit export/share or future historical snapshot, recipient-accepted read-only, labelled provenance/confidentiality, not automatically current/verified under recipient context |

### 2.5 Offline verification versus live authorization

Offline reading verifies local bytes, receipt metadata, definition/parameter/
context binding and storage structure; it performs no provider connection,
credential acquisition, directory lookup or permission check. Therefore a
later source-side permission or data change that does not alter the local
receipt/content/context descriptor is **not detectable offline** and is
outside the guarantee. The result remains an offline historical execution of
the context recorded in the receipt; UI/CLI wording must not say "currently
authorized". Conversely, offline failure never triggers automatic reconnect,
refresh or credential prompts.

### 2.6 Future centralized processing boundary

Future centralized execution should define its own job/run/result/publication
identities (likely with a service execution-context scheme and capabilities
not understood by v3 `user-local` readers), server-side authorization and
explicit distribution/revocation policy. Local `MAD-EXECUTION-CONTEXT-V1`
receipts must not be accepted as server-managed results; unknown capabilities/
schemes are refused rather than reinterpreted. No design or implementation of
that system is included here.

### 2.7 Privacy acceptance cases (future implementation)

- Permission tests (macOS/Linux/Windows) assert owner-only modes/ACLs under
  restrictive and permissive umasks; group/other-readable existing cache files
  are never reported as verified current results.
- Simulated separate OS users, same-OS-user DB account/profile changes, session
  override changes, copied/roamed cache directories and shared roots produce
  `context_incompatible`; rows/export/print unavailable until explicit refresh
  or labelled recovery; zero provider/credential events on offline attempts.
- Same user/principal/context may reuse verified content per policy; changing
  only a password for the same principal does not invalidate.
- Receipts, filenames, diagnostics and logs contain no raw credentials,
  password, parameter values or sensitive account strings; key files are never
  portable and never copied into shared snapshots.
- Unattended CLI/serve paths refuse unverified/context-incompatible data without
  requiring a prompt; explicit opt-in capability is required for labelled
  recovery.

---

## 3. Verified-result ownership, file identity and content binding

### 3.1 Publication artifacts and authority (revised)

| Artifact | Authority / status | Proposed v3 role | May change after commit? |
|---|---|---|---|
| `.mad` document | Authoritative definition/layout/source config | Execution-definition binding compared to current document; saved revision hash retained as provenance | Only explicit user save/Save As |
| `<generation>.maddb` | Authoritative rows and physical layout | Finalized immutable bytes; content identity in receipt; opened only through verified-result ownership contract | No MAD writer; external mutation detected/refused; never edited for maintenance |
| `<generation>.mdcache` retained map | Authoritative metadata for generation | Map bytes carry `madPublication` marker; parsed only from verified bytes; digest/length in receipt | No MAD writer; committed immutable |
| `generation.json` receipt v3 | **Authoritative commit record**: committed generation/entry set, provenance, context, capabilities, metadata digest, content identities, associations | Atomically replaced and fsynced as the **commit point**; committed receipt immutable | Replaced only by a new publication commit; never restamped |
| `<namespace>.mdcache` stable map | Legacy compatibility pointer | **Auxiliary** after v3 commit; carries root marker; may be stale after post-commit maintenance failure; repaired/reconciled from receipt; not authoritative for v3 readers | Atomically rewritten at commit/maintenance; stale allowed as warning |
| `publication-format.json` marker | Legacy/pending/committed helper | **Auxiliary** for v3; may be stale; reconciliation derives state from valid receipt; marker without receipt still indicates incomplete modern state where applicable | Post-commit maintenance |
| Pins, staging leases, publication lock, parameter/context keys | Coordination/private security metadata | Pins protect selected generations from prune (not mutation); staging leases own unreferenced candidates outside the lock; lock serializes short commit/precondition/maintenance critical sections; keys owner-only | Lifetime/operation-owned; lock never unlinked; keys rotated/fail closed if removed |
| Telemetry sidecar | Derived diagnostic; not integrity input | Unchanged; cleanup failure after commit is maintenance warning only | Removed at maintenance; never authority |
| Layout caches `.madac` | Derived disposable | Content-bound identity v2 including consumed entries/verification class | Rewritten/rebuilt/deleted freely by formatter; never authority |
| Session preview cache | Working/session result | Private session; unverified label; explicit promotion creates new publication with recorded provenance | Disposable; never shared implicitly |
| Export staging `.mad-export-*.part` | Destination staging | Atomic replacement only after complete success/final validation; removed on failure/cancel | Disposable |
| Explicit historical snapshot (future) | User-preserved archive | Independent of cache/pruning; immutable; read-only offline | User controls retention/deletion |

### 3.2 Current publication transaction at `bef96a590`

`MADPublicationCommitPendingResultWithHooks` (`MAD/Source/MADPublicationReceipt.m:1606–1941`)
is the single transaction for ordinary, composed and MADQL refreshes:

1. Stage root map and verify staged map/row database regular files.
2. Write telemetry outside the lock.
3. Prepare stable-map sibling and fsync.
4. Acquire publication lock; hash `definitionSha256` (`.mad` bytes) **inside**
   the lock; run caller validator; snapshot stable map/receipt/marker.
5. Refuse modern cache if receipts unavailable; write marker `pending` with
   previous format/stable-map digest.
6. Atomically replace stable map; fsync file/parent.
7. Write receipt (`MADReceiptWriteReceiptForResult`): copy/fsync retained maps,
   fsync row files, build entries, parameter identity, write `generation.json`
   atomically + fsync/parent, write marker `committed`.
8. On failure after step 6 restore snapshots/remove attempted generation files;
   if rollback fails report possibly committed; on success install memory, prune,
   end leases, commit observer.

Current row finalization source facts remain: staged row DB created by
`MADDataTableFast`; insert connection closed by `endBulkInsert`; read-write
`databaseForSelects` handle remains open until table close; R1.0D must close all
writer-capable handles before digesting; published row files have header 1/1
(rollback journal), no persistent WAL, and readers use read-only connections;
no legitimate MAD writer rewrites a published row file. External same-user
processes, backup/restore, antivirus/storage faults can still alter files; pins
do not prevent modification. A hot journal/WAL sidecar beside a published row
file means the bytes are not a finalized publication and v3 verification
refuses rather than allowing SQLite recovery.

### 3.3 Verified result ownership defect and independent-review experiments

**Reproduced defect.** The Engineering Director independently verified a
SQLite database containing amount `1250`, kept the verified descriptor open,
replaced the pathname with another same-size valid SQLite database containing
`1350`, then opened a new read-only SQLite connection through the pathname: it
read `1350` despite the original verified descriptor remaining open. The
private experiment `scripts/experiment_verified_identity.py` reproduced this on
macOS and Linux and recorded platform details:

- Same-size A (`1250.00`) and B (`1350.00`) 32,768-byte databases. After
  `rename(B → A)` while verified fd and original read-only SQLite connection
  stay open: old connection still reads `1250.00`, new pathname connection
  reads `1350.00`, verified fd digest still matches A, pathname digest matches
  B, pathname file identity changed.
- An in-place same-size `UPDATE` changed the digest while preserving inode and
  size; metadata changed, and an already open/new SQLite read sees the modified
  value (Windows probe likewise showed a read-only connection observing an
  in-place update from `1250.00` to `1350.00` while a read handle was open).
- Pre/post identity checks detect rename replacement (`true`), but the
  replacement bytes are still returned if a connection is opened and queried
  before the check is enforced; therefore identity checks must gate opening/
  consumption **before any rows are read**, not merely run afterwards.
- POSIX optional `/dev/fd/<fd>` (or `/proc/self/fd/<fd>`) SQLite URI in the
  earlier experiment opened the original verified inode on macOS and Linux
  while that connection was already open; after pathname replacement the
  existing connection continued reading `1250.00` while a new pathname
  connection read `1350.00`. The D2B new-connection forwarding-VFS experiment
  (linked SQLite 3.53.3) established the platform difference: Apple
  `xFullPathname` preserves `/dev/fd/N` and a new connection binds the retained
  descriptor, while Linux `xFullPathname` resolves both `/dev/fd/N` and
  `/proc/self/fd/N` to the ordinary pathname before `xOpen`, so a new
  connection after rename replacement reads `1350.00` from B. Linux descriptor
  URIs are therefore not a safe new-connection binding; the Linux descriptor
  adapter fails closed and automatic mode uses the verified private snapshot.
  Neither descriptor nor pathname binding is a complete guarantee against
  in-place writes.
- On Windows 11, `MoveFileExW`/`os.replace` replacement of a pathname while any
  open read handle or SQLite read-only connection existed failed with
  `ERROR_ACCESS_DENIED` (5), including a handle opened with
  `FILE_SHARE_READ|WRITE|DELETE`; unlinking succeeded only with share-delete.
  After closing handles replacement succeeded. In-place writes succeeded while
  a read-only connection/handle were open. Platform sharing therefore narrows
  rename replacement on Windows only while handles stay open; it does not
  prevent same-file in-place modification, and closing the handle before
  reopening reintroduces the gap.

**Limit of the already-open-connection experiment.** The POSIX result above
shows that an *already-open* SQLite connection continues reading the original
inode after pathname replacement. It does not prove that a **new** connection
can be safely acquired for the verified result: a new pathname open/connection
still reads replacement B on POSIX, and Windows sharing only blocks rename
replacement while handles stay open. Every platform adapter must therefore
demonstrate with deterministic tests that new connections and enumerators
consume the verified file (descriptor/snapshot-bound) or refuse in a
controlled way. Experiments that only reuse an already-open connection are
insufficient evidence, and identity checks alone are not equivalent to
guaranteed descriptor-bound consumption (§3.4–§3.5).

Source inspection shows `MADDataTableFast` creates additional read-only SQLite
connections through path/URL in enumerator paths (`objectEnumeratorFromRow:`,
`enumeratorForAllObjectsSortedRowIdOnly`, `enumeratorForKeyObjectsSorted`,
`enumeratorForAllObjectsSorted`, `enumeratorForRowIds`, around lines
2201–2618), and `MADDataTableObjectEnumerator` only checks file size/page
count, not content identity. `MADReportExportSource -rowReaderFromRow:`
(around 897–917) creates enumerators via `objectEnumeratorFromRow:`;
CSV/JSON/JSON-report/Text exporters and `MADDocumentRenderDataSource` use these
paths. Thus verification performed by `MADDocumentExecution` is not inherited
by later enumerator connections or map reads through a fresh pathname.

### 3.4 Engine-owned verified-result lifetime and access contract (proposal)

**One shared engine-owned object** (working name `MADVerifiedResult`, no API
name approved; could span existing publication/execution/data-table layers)
owns the verified view of a selected publication entry or set of entries. Its
contract:

**Owned state**

- Durable generation pins acquired under the selection lock for every entry
  the handle may read (root and selected nodes; pins protect against prune, not
  mutation).
- The validated receipt snapshot/entry metadata, definition/parameter/context
  comparison result and verification epoch (process/session identity, receipt
  metadata digest, publicationId, expected content identities).
- For each verified entry: open verified file descriptors for row DB and
  retained map opened without symlink following where supported (or verified
  regular path + descriptor on platforms without descriptor-relative opens),
  file identities captured from those descriptors and paths, exact verified
  map bytes parsed **only from the verified map byte buffer**, and verified row
  content identity (SHA-256/length).
- A **connection factory** that is the only path by which SQLite read-only
  connections and enumerators may be created for this verified result. Every
  connection/enumerator receives a lease tied to the handle/epoch; none
  re-opens `self.urlFastCache` or any cache pathname independently.
- Cancellation token, invalidation reason and consumer registry so invalidation
  can stop enumeration, withdraw outputs and close connections in order.

**Lifecycle**

`discovered → selected/pinned → identity-captured → content-verified (map
bytes retained, connections/enumerators leased) → consuming → operation
revalidation → (reuse within epoch | verify-again | invalidated | released)`.
Transitions:

- Discovery/metadata validation may occur before opening data files;
  structure/content verification happens before any row consumption.
- Content verification streams over the **open verified row descriptor** (or a
  private snapshot descriptor, §3.5), captures fstat identity immediately
  before/after, verifies length and SHA-256, and binds the record to receipt
  entry/publication/epoch. The retained map is read through its verified
  descriptor, hashed, and parsed from the same bytes; it is never re-read from
  a path for use after verification.
- Connection acquisition: the factory opens SQLite connections through the
  verified handle adapter (§3.5), then checks that the connection's underlying
  file identity still equals the verified descriptor identity **before any
  query/row is read**; mismatch closes the connection, invalidates the epoch
  and refuses. Enumerators borrow connections/leases from the handle; no
  enumerator constructor may take an arbitrary cache path and inherit verified
  status. A new connection through a pathname without the handle starts
  unverified and cannot produce verified output.
- Any pathname check alone is insufficient: after opening a connection, the
  handle keeps its verified descriptors open and, where supported, binds the
  connection to those descriptors (`/dev/fd`, `/proc/self/fd`, future
  descriptor-based VFS adapter) or to a verified private snapshot. Where a
  platform adapter cannot bind a new connection to the verified descriptor or
  snapshot, it must use the verified private snapshot fallback or refuse in a
  controlled way; pathname identity checks alone are defense-in-depth and are
  not presented as equivalent to guaranteed descriptor-bound consumption. Any
  pathname-opening adapter must hold open handles (blocking rename replacement
  in observed Windows behavior), validate identity before/after acquisition,
  use SQLite read-only/immutable options as appropriate, and document/test the
  controlled-refusal or snapshot fallback and that in-place modifications after
  the last verification boundary are detected only at revalidation/operation
  boundaries (see guarantees table). Every platform adapter's tests must cover
  **new connection acquisition** after verification, not only an existing open
  connection.
- Revalidation triggers: new operation boundary (first page/next export/
  reviewed export/print/serve row request), identity metadata change, receipt/
  selection change, epoch reset, process restart, explicit re-verify. Fresh
  whole-entry verification is required for export/reviewed export/print/full
  enumeration/per policy in §6; page navigation may reuse an in-session
  verified record only while identity checks and epoch conditions hold.
- Invalidation/failure: close or stop leasing new connections, cancel active
  enumerators, mark consumers failed, withdraw displayed output per D1,
  remove export staging, preserve destination and files for evidence; never
  silently reopen via path or substitute another generation.
- Release: close all leased connections/enumerators first, drop retained
  verified bytes/state, then release durable pins; never delete cache files
  while a consumer still owns a lease; releasing does not expire the
  publication or mutate receipt maps.

**Correspondence invariant.** The parsed column map/columns/rowCounter used by
consumers MUST be derived from the same verified map byte buffer whose length
and SHA-256 matched the receipt entry, and the SQLite table/schema/row reads
MUST come from connections bound to the verified row descriptor/content epoch
(or verified private snapshot). Receipt metadata association checks tie map
marker/publicationId/generation/queryIdentifier to the entry (§5.4, §8.1).

### 3.5 Approaches for binding SQLite consumption to verified content

| Approach | How it works | Guarantees | Detected / limits | Cross-platform / cost |
|---|---|---|---|---|
| **A. Verified descriptor + descriptor-bound connection** (recommended POSIX foundation where the platform SQLite preserves descriptor paths) | Keep verified fd open; open read-only SQLite connections via `/dev/fd/N` (or `/proc/self/fd/N` where the platform SQLite actually preserves it); verify map/row over same fd; identity/epoch checks around connection/enumerator creation | Apple linked SQLite 3.53.3 conserves `/dev/fd/N` through `xFullPathname`/`xOpen`, so new connections bind the retained descriptor and read verified A after rename exchange; map from verified bytes. Linux linked SQLite 3.53.3 resolves both `/dev/fd/N` and `/proc/self/fd/N` to the ordinary pathname and new connections read replacement B after exchange, so Linux fail-closes this adapter and uses D | In-place writes to the same inode are visible to fd/connection; detection requires fresh digest/operation boundary or immutable/private snapshot; `/dev/fd` not supported on Windows; Linux SQLite URI realpath behavior disables this binding; SQLite URI behavior/version-specific and needs sidecar/immutable tests | Low overhead on Apple; unavailable on Linux/Windows, which need snapshot/refusal fallback |
| **B. Connection management / engine-owned connection factory** (required architecture) | Engine owns verification and all connections/enumerators; consumers borrow leases; enumerators cannot reopen cache paths; one or more read-only connections created through the handle adapter and checked before use | Removes uncontrolled pathname reopens that inherit verified status; centralizes invalidation/close/epoch; map/columns tied to verified buffer | If connections still open by pathname and path is replaced between check/use, residual race remains unless A/C/D applies; serializing cursors may affect concurrency/performance and needs tests | Existing `MADDataTableFast` enumerator API refactor; shared across CLI/serve/native engine; no SQLite fork |
| **C. Identity validation alone** | Record device/inode/size/mtime/ctime (Windows volume/file ID/creation time), compare before/after digest, before/after connection open, before enumerator creation, before output commit; refuse on mismatch | Detects accidental rename replacement and metadata-visible in-place changes at checked points; Windows open handles additionally block rename replacement; requires no copy | Cannot prevent a pathname reopen from reading a replacement if check omitted/raced; cannot detect same-size in-place write with unchanged metadata (especially adversarial timestamp reset); does not by itself bind SQLite reads | Low cost (stat calls) but insufficient alone; used together with B/A/D |
| **D. Verified private snapshot** (strong isolation option) | After verifying (or while copying and verifying against receipt digest), copy finalized row DB/map into an owner-private per-operation snapshot directory/files (`0700`/`0600`; CoW clone where available, otherwise streaming copy); verify snapshot digest/length equals receipt; open SQLite read-only on snapshot; delete on release | Insulates SQLite consumption from later pathname replacement or in-place modification of the original cache files; works on Windows and POSIX without fd-URI support; map and row bytes controlled | Costs additional disk space and copy time proportional to row DB size (worst on multi-GB results; no integrated copy benchmark claimed); same-user malicious writer with filesystem access could still alter snapshot unless ACLs/deny-write applied; crashes need snapshot cleanup/lease; not proposed as mandatory for every read | Portable; full copy expensive for the 1 GiB Windows class (order of seconds plus write cost; not measured as integrated production path). Use only where stronger isolation is required/selected (e.g., high-risk or long-running export) |
| **E. Full custom SQLite VFS or per-read copy/hash** | Intercept SQLite page reads and verify/hash chunks or copy per read | Could provide stronger page-level assurance if correctly implemented | Large engineering surface, performance/complexity, SQLite VFS portability, cannot fix same-user adversarial writes without keys/OS controls; not justified for D3 accidental objective | Not proposed; revisit only under a concrete requirement/budget |

**Recommendation (Engineering Director recommendation / proposal):** make **B
(engine-owned verified-result and connection factory) mandatory**, use **A**
where POSIX descriptor paths can be verified for the platform SQLite build
(Apple `/dev/fd` on the linked SQLite 3.53.3 preserves the descriptor; Linux
linked SQLite resolves `/dev/fd` and `/proc/self/fd` to ordinary pathnames for
new connections, so descriptor binding is unavailable there and the verified
private snapshot D or controlled refusal is required) with read-only/immutable/
no-sidecar rules; if descriptor binding is unavailable or fails validation, use
the verified private snapshot D or refuse in a controlled way — identity-checked
pathname acquisition alone is not an acceptable substitute; use **C** as
defense-in-depth and for all platforms/
operation boundaries, and offer **D** as the stronger isolation mode where the
remaining TOCTOU/cross-platform guarantee requires it. Do not require a full
VFS (E). Every platform adapter must demonstrate consumption of the verified
file by new connections/enumerators or controlled refusal; identity checks
alone must not be presented as equivalent to guaranteed descriptor-bound
consumption, and any adapter fallback (snapshot or refusal) must be documented
and tested. The eventual choice of default POSIX adapter behavior, whether
Windows uses a descriptor-bound adapter (if available), identity+handle checks
plus verified private snapshot, or controlled refusal by policy, and
acceptable copy costs are owner decisions (§11).

**Guaranteed, detected and outside scope (for the recommended combination):**

- **Guaranteed by the contract:** every consumer obtains map/schema/connections
  through the engine handle; no uncontrolled pathname reopen inherits verified
  status; parsed map/columns correspond to verified map bytes; rename
  replacement before/during connection acquisition is refused (or cannot
  divert a descriptor-bound/snapshot connection); missing/sidecar/damaged/
  length/digest mismatch and association inconsistency refuse before rows;
  destinations are atomically preserved on failure; pins keep files alive.
- **Detected at verification/operation boundaries:** any content change covered
  by whole-file SHA-256/length present at the verification boundary; pathname
  identity changes; metadata-visible in-place changes; SQLite structural/schema/
  count/cell failures; stale auxiliary maps/markers. Fresh verification at
  export/reviewed export/print/full-read boundaries catches post-selection
  changes present at that boundary.
- **Outside scope / residual limits (must be disclosed):** coherent rewrite of
  data and all verification metadata (no authenticity/keys); same-inode
  in-place modification occurring after the last verification boundary and
  before/during row reads when bytes are not isolated by descriptor-bound
  snapshot/platform controls (ordinary paging reuses an epoch without per-page
  re-hashing); later provider permission/data changes invisible offline;
  platform/filesystem quirks not covered by tests; storage/device lying about
  fsync or power-loss durability (DEBT-016 deferred); malicious same-user
  tampering with files/keys outside the accidental model.

### 3.6 Deterministic ownership acceptance cases

Implementation must include deterministic fault-injection hooks (test-only,
no production side effects) covering at minimum:

1. **After digest completion, before SQLite open (mandatory D2 acceptance
   test):** deterministically replace the pathname with same-size valid
   database B (POSIX) or attempt replacement (Windows blocked) after digest
   completion and before SQLite open. Any **new** connection or enumerator
   acquired through the verified-result factory must consume verified A bytes
   (descriptor/snapshot-bound) or refuse in a controlled way; opening a new
   connection by pathname and reading B is a failure. No B rows escape;
   destination untouched. An already-open-connection experiment does not
   satisfy this test.
2. **Between SQLite open and enumerator creation:** replace pathname; creating
   enumerators through verified handle uses original verified connection/fd or
   refuses; no enumerator opens pathname and returns B rows; existing cursor
   continues on verified inode where supported.
3. **Between enumerator creation and first/next row read (in-place same-size
   change):** deterministic mutation via separate handle; fresh verification/
   identity/epoch policy detects/refuses at the operation boundary; characterize
   documented residual window when no private snapshot is used.
4. **During map parse/validation:** pathname/map bytes replaced after digest;
   parser uses verified buffer and either detects digest/association mismatch
   or never sees replacement; no unverified map used with verified rows.
5. **During export/enumeration before destination commit:** mutate/replace row
   file; file destination staging removed and sentinel preserved; stdout
   behavior per §6.5; error category/exit code accurate.
6. **Two concurrent connections / conflicting enumerators:** one verified,
   one unverified/cache-directory opener; unverified path cannot acquire
   verified status or write/steal pins; invalidation cancels all leases.
7. **Release/invalidation ordering:** release closes enumerators/connections
   before pins; prune waiting on pin cannot delete while a consumer reads;
   after release files remain until normal prune policy.
8. **Cancellation:** during digest, connection acquisition, enumeration and
   output staging; no partial destination, no leaked connections/pins/staging,
   no false verified state.

### 3.7 Bounded measurements and independent-review experiments

**Original R1.0C measurements (preserved; raw JSON in private evidence
`measurements/*.json`; curated table in PR performance artifact).** Synthetic
fixtures and synthetic B4 ledger only; environments: Apple M4 16 GB macOS
26.7.4; Linux container `mad-linux:phase-b` arm64 on the same M4 host
(container-local storage); Windows 11 Enterprise Intel Xeon E5-2630 v4
(Broadwell, no SHA-NI), Clang 20.1.8. Fixtures: real 73,728-byte
`small.maddb`; real 20,430,848-byte 331,603-row `ledger331k.maddb`; synthetic
104,939,520-byte 100 MiB and 1,074,446,336-byte 1 GiB files generated per
platform. Real small/331k files are byte-identical across platforms; all
SHA-256 backends agreed on them.

| Size | macOS CommonCrypto | macOS `MADSHA256` `-O2`/`-Os` | Linux OpenSSL EVP | Linux `MADSHA256` `-O2` / product `-O0` | Windows BCrypt CNG | Windows `MADSHA256` `-O2` / product `-O0` |
|---|---:|---:|---:|---:|---:|---:|
| 73,728 B | 0.03 ms | 0.18 ms | 0.03 ms | 0.26 / 1.03 ms | 0.37 ms | 1.33 / 4.78 ms |
| 20.4 MB (331k) | 6.71 ms (3.0 GB/s) | 48.9 ms (418 MB/s) | 6.63 ms (3.1 GB/s) | 65.8 / 294.6 ms | 69.3 ms (295 MB/s) | 122.9 / 1,298 ms |
| ≈100 MiB | 36.1 ms (2.9 GB/s) | 250.7 ms (418 MB/s) | 33.6 ms (3.1 GB/s) | 340.3 / 1,516 ms | 357.5 ms (293 MB/s) | 626.5 / 6,645 ms |
| ≈1 GiB | 370.1 ms (2.9 GB/s) | 2,591 ms (415 MB/s) | 343.4 ms (3.1 GB/s) | 3,512 / 15,661 ms | 3,703 ms (290 MB/s) | 6,490 / 68,603 ms |

Additional original measurements (preserved): streaming native probe peak RSS
~2.5 MB on macOS/Windows (Linux probe ~12.8 MB with libraries, constant in
file size); MADSHA256 harness ~5.9–6.8 MB macOS, ~21 MB Linux GNUstep, ~15–17 MB
Windows, constant; Windows OpenSSL static comparison 69–81 ms 20.4 MB and
3.19–3.35 s 1 GiB; warm sequential read 1 GiB 53 ms macOS / 27 ms Linux /
344 ms Windows; 321k CLI baseline macOS Release at `6194f8655`: inspect 34.3 ms,
summary 26.6 ms, first page 27.1 ms, late page 30.4 ms, cached CSV export
3,778.6 ms (native hash +6.7 ms ~+25% first page / +0.2% CSV export; portable
optimized +48.9 ms ~+180% first page; actual refresh 1.1 s); read-only
open/pragmas/count 2.99 ms macOS 331k / 1.43 ms Linux / 17.2 ms Windows (54.9 ms
Linux 1 GiB, 699.5 ms Windows 1 GiB), scans/quick_check recorded in raw JSON;
historical discrepancy explained: R1.0's ~75 MB/s `MADSHA256` reproducer was
unoptimized/profile wrapper; `-O0` product Windows/Linux builds show real slow
portable throughput (~295 ms/1.3 s 20.4 MB; 15.7 s/68.6 s 1 GiB). Warm-cache
medians are not cold-storage/power-loss guarantees; Linux Docker shares M4
host; Windows lacks SHA extensions; synthetic 100 MiB/1 GiB files differ by
platform SQLite version; no integrated CLI first-open/export was built for
those sizes; no new general benchmark campaign was run for this review.

**New independent-review experiments (2026-12-27; focused, synthetic, outside
production repository; raw logs under private `logs/`):**

1. **`scripts/experiment_verified_identity.py`** on macOS, Linux container and
   Windows (Python stdlib SQLite/SQLite version per platform):
   - macOS/Linux: `rename(B→A)` while verified fd+SQLite connection open:
     old connection `1250.00`, new pathname connection `1350.00`, verified fd
     digest remains A, new path digest B, path identity changed, replacement
     detected by pre/post stat check, **but a connection opened/queried before
     the check returns 1350**—identity checks must gate consumption before rows.
   - Same-size in-place `UPDATE`: same inode/size, metadata/digest changed,
     existing/new SQLite reads see `1350.00`.
   - Optional `/dev/fd/<fd>` SQLite URI on macOS/Linux read `1250.00` before and
     after pathname replacement while that already-open connection remained
     open; a new path connection read `1350.00`. The D2B new-connection
     forwarding-VFS experiment (SQLite 3.53.3) found that Apple preserves
     `/dev/fd/N` and binds new descriptor connections to A, while Linux resolves
     both `/dev/fd/N` and `/proc/self/fd/N` to the ordinary pathname before
     `xOpen`, so new descriptor connections read replacement B. Windows has no
     `/dev/fd` (test null).
   - Windows: rename replacement while verified handle or SQLite connection
     open failed `PermissionError`/`WinError 5 Access denied` (even after
     connection close while fd still open); after all handles closed replacement
     succeeded; in-place same-size update succeeded while handle/connection
     open and read-only connection observed new `1350.00`.
2. **`scripts/experiment_windows_sharing.py`** on Windows 11: baseline
   `MoveFileExW`/`os.replace` with no open handle succeeded; with a read handle
   opened with `FILE_SHARE_READ|WRITE|DELETE` (or read/read+write/delete-only)
   or with SQLite read-only connection open, `MoveFileExW` replacement failed
   error 5; `os.remove` succeeded only with share-delete handles (failed error
   32 without); in-place update succeeded while read-only connection and
   read handle were open, and the read-only connection subsequently read
   `1350.00`. Platform sharing narrows Windows rename replacement only while
   handles remain open and does not stop same-file modification.
3. **Permission observation:** synthetic fixture under umask 022 had cache
   directories `0755`, row DB/maps/receipt/stable map `0644`, telemetry and
   parameter key `0600` (BUG-083). No system-wide permission fix was made.
4. **Receipt validation experiment:** `jsonschema` 4.26.0 installed only into
   private `work/pydeps` (not a repo dependency); revised proposed schema
   `MAD_RECEIPT_V3_SCHEMA.json` plus four complete synthetic bundles/examples
   (`scripts/build_receipt_examples.py`, real SQLite row files/maps/markers and
   digests); `scripts/semantic_receipt_prototype.py` and
   `scripts/run_receipt_validation.py`: **60/60 checks passed** (4 schema
   positives; 14 schema negatives rejected; 42 semantic cases including
   metadata digest, swapped/missing/substituted nodes, coherent-rewrite
   boundaries, timestamps, parameter/context/definition binding, sidecars,
   same-size mutations, map markers/order/count, stale auxiliary stable map,
   duplicate JSON keys/versions/unknown types). Raw result:
   `logs/receipt-validation-results.json`. The prototype is experimental
   Python validating the proposed design only—not production code and not
   evidence that a production validator exists.
5. **No new writer/lock/import performance measurement was performed:** the
   assignment forbids production implementation; lock-duration claims are
   design reasoning from existing digest measurements and default 30 s timeout,
   not an integrated new-writer benchmark. Revision 3 clarifications were
   independently revalidated in the R1.0D1 private evidence: 65/65 schema/
   semantic cases (4 schema positives, 17 schema negatives including raw
   source endpoint fields, 44 semantic cases), custom Python and Node
   canonical-serializer checks recomputing all four example `metadataSha256`
   values, plus the R1.0D1 streaming SHA-256 component benchmarks; no receipt
   format/source implementation was added.

---

## 4. Publication commit semantics and lock discipline

### 4.1 Authoritative commit point and necessary artifacts

**Engineering Director direction:** success of the authoritative receipt's
atomic durable publication establishes the committed generation. For v3 the
**strictly necessary commit artifacts** are the finalized row databases and
retained maps (with their embedded markers), the persisted lease/pin
coordination needed for safe cleanup, and the receipt `generation.json`
containing `publication.state:"committed"` plus metadata/content/association
integrity. The shared publication lock serializes commits. The stable
compatibility map, `publication-format.json` marker, telemetry cleanup and prune
are **auxiliary/maintenance** and are not commit authority for v3. Their
failure after the receipt commit must never roll back or delete the committed
receipt/generation.

Auxiliary artifacts may be stale after a crash or maintenance failure:

- A stale stable map (pointing a previous generation) is allowed while a valid
  v3 receipt exists; v3 readers use the receipt. Maintenance reconciles stable
  map/marker from the receipt; legacy/v1/v2 readers may see older compatibility
  data until reconciled (documented pre-release limitation; no v3 reader does).
- A stable map carrying a v3 `madPublication` marker with no valid v3 receipt
  remains evidence of incomplete/stripped modern publication → fail closed as
  incomplete/invalid, never genuine legacy (§8.3).
- A stale/missing telemetry sidecar or failed prune (extra unreferenced files)
  is harmless; cleanup is retried safely; unreferenced files never become
  authoritative without a receipt naming them.
- Retained maps carrying markers for generations not named by the current
  receipt are orphans; they are not consumed by readers and may be cleaned by
  lease/prune maintenance.

### 4.2 Revised v3 commit sequence: expensive work outside the lock

Current code hashes definition bytes inside the lock and would compute
multi-GB row/map digests there; measurements (§3.7) show ~3.7 s/GiB on the
Windows workstation and default lock acquisition timeout is 30 s. The revised
v3 sequence (proposal):

1. **Stage and own exclusively (short/no shared lock).** Writer creates a new
   generation UUID(s) and staging lease/ownership in the private cache store;
   lease registration is a short atomic/shared-lock step, then released. No
   receipt/stable map/receipt exists for candidate. Lease guarantees prune and
   other MAD writers do not touch staged files. Writer inserts rows, closes all
   writer-capable handles (including read-write `databaseForSelects`), writes
   retained maps including `madPublication` markers with candidate
   `publicationId`, `entryGeneration`, `queryIdentifier`, `receiptVersion`, and
   fsyncs finalized row/map files. Nothing shared/public changes yet.
2. **Prepare and digest outside publication lock.** Compute exact streaming
   SHA-256/lengths for every row file and retained map with bounded buffer and
   cancellation polling, over open read-only descriptors, while retaining those
   descriptors and file identity snapshots. Prepare the candidate receipt
   content (all fields except the final `publishedAt` and `metadataSha256`) in
   a private staging location/file outside the shared lock; do not finalize
   `publishedAt` in advance. Definition-sensitive inputs (document revision/
   execution-definition/parameter/context snapshot) are captured from the
   execution snapshot; any definition-file read/hash needed for revalidation is
   done here or bounded by definition size, not result size.
3. **Acquire publication lock and revalidate preconditions (short critical
   section).** Under the shared lock verify (all metadata/identity operations,
   no full-result content scan):
   - staging lease(s) still owned/valid and candidate generations not already
     published or colliding; publicationId unique;
   - each staged pathname still resolves to the exact file identity captured
     by the digest descriptors (no rename replacement/symlink change), files
     are regular, expected size/metadata unchanged, no sidecars; retain fds;
   - execution/document snapshot binding still valid: definition revision/
     execution-definition digest, parameter declarations/values fingerprint,
     context binding and source resolution match the execution snapshot and
     current intended saved state (or the operation explicitly commits a
     captured document snapshot; presentation-only differences are recorded
     via provenance without changing `executionDefinition`);
   - supersession/preconditions: current receipt/publication ID matches the
     operation's expected base/publication epoch (or the operation explicitly
     requests replacement/supersession); concurrent newer publication causes
     refusal before commit rather than lost update; no conflicting candidate
     with same publicationId/generation;
   - candidate receipt validation succeeds against verified staged files.
4. **Finalize receipt metadata and commit.** After acquiring the lock and
   successfully revalidating all preconditions above, finalize `publishedAt`
   and the small receipt metadata checksum (`metadataSha256`) immediately
   before committing the prepared receipt. `publishedAt` is defined as the
   commit-attempt timestamp of the successfully published receipt, captured
   after precondition revalidation for this commit attempt; it is not data
   execution time and does not imply that the completion of a future durability
   operation (fsync/durability confirmation) can be timestamped in advance.
   Writing/finalizing this constant-size metadata and its fsync (when written
   to the prepared temp file) stay in the short critical section and are
   independent of result-file size. Then atomically rename the prepared receipt
   temp over `generation.json`; fsync receipt and parent directory. This atomic
   durable operation is the v3 commit point.
5. **Confirmed commit.** On successful rename+fsync, new receipt/publicationId/
   generation is authoritative. Install in memory; report success subject to
   any maintenance warnings.
6. **Post-commit maintenance (same lock or subsequent short maintenance
   critical section; failures non-fatal/no rollback).** Every maintenance
   action, immediate or deferred/retried, must after acquiring its critical
   section re-read the current committed receipt and revalidate publication
   identity (`publicationId`) against the publication it was prepared for
   before modifying any auxiliary artifact. If a newer publication B has
   committed, maintenance prepared for publication A must be abandoned/skipped
   without overwriting B's stable compatibility map, marker, telemetry or
   pruned-generation state; B's own maintenance or startup reconciliation
   updates auxiliary state from B's receipt. Then atomically update stable
   compatibility map and marker; reconcile `publication-format.json` marker;
   remove obsolete telemetry; prune unreferenced generations honoring pins/
   leases/current/previous retention; end staging lease; run commit observer.
   Any failure records a maintenance-pending warning/diagnostic and is retried/
   reconciled on next operation/startup; committed receipt and generation files
   remain untouched and usable.

**Why lock duration is bounded:** all hashing, bulk receipt preparation, row
insertion and large I/O happen before the lock. The commit lock performs
metadata/lease/identity checks, reads current receipt state/preconditions,
finalizes the constant-size receipt metadata (`publishedAt` + `metadataSha256`)
and writes/fsyncs the small prepared receipt, renames/fsyncs small receipt and
auxiliary files, and prune directory scans (which can be moved to a maintenance
lock/section if needed). Lock hold time is independent of result file size
except that revalidation must not read full row data. Definition validation
that might require reading a large document must use a captured immutable
snapshot/bounded check; if a required precondition cannot be established
without long I/O, abort the candidate (before commit) and retry rather than
holding the lock. Prune should be kept metadata-bounded and
cancellable/deferred if the file count is large; correctness never depends on
shortening required atomic/precondition operations.

### 4.3 Sufficiency of invariants, supersession and residual limits

- **Staged isolation:** candidate files are new UUIDs not referenced by any
  committed receipt; lease ownership prevents prune/other MAD writers; readers
  cannot select them. Digest computed over the held descriptors covers the
  finalized bytes that will be committed, provided no writer modifies them
  after digest. Candidate files are owner-private in the private store.
- **Revalidation under lock:** identity/path metadata checks detect rename/
  symlink/size/mtime/ctime changes between digest and commit (accidental
  model), and the held descriptors let commit confirm the same file objects.
  If an external process modifies bytes in place after the digest pass while
  forging/preserving all identity metadata, the digest could be stale; this is
  same-user adversarial/uncontrolled storage corruption outside the accidental
  assumption unless the commit re-hashes (which would reintroduce large I/O
  under lock) or uses OS immutable/deny-write controls. Disclose this residual
  explicitly; accidental in-place writes normally change ctime/mtime and are
  detected; files are private so other users are excluded.
- **Definition/parameter/context binding:** preconditions ensure the committed
  receipt binds an execution snapshot consistent with the intended saved
  definition and context; presentation-only document changes leave
  `executionDefinition` unchanged and are recorded as provenance/current
  revision difference (§7). No silent relabeling of rows under new parameter
  values; changing values requires a new execution.
- **Supersession:** a writer that started from base publication P must not
  silently overwrite a newer publication Q committed meanwhile. Under lock,
  compare current receipt publicationId/expected base (or explicit supersede
  policy) and abort/refuse with preserved current publication and candidate
  cleanup. Operations that deliberately publish an independent replacement
  (promotion/explicit replace) declare that intent and still validate
  generation/publicationId uniqueness/file ownership.
- **Published timestamp:** `publishedAt` is finalized under the lock after
  successful precondition revalidation and immediately before the commit
  rename. It timestamps the commit attempt of the successfully published
  receipt; it is not data freshness (`execution.executedAt`) and does not
  claim when a subsequent durability operation completed. A failed attempt
  before rename publishes no timestamp; a visible receipt after a rename whose
  durability confirmation failed retains its commit-attempt timestamp and the
  indeterminate/possibly-committed outcome of §4.4 applies.
- **Delayed maintenance identity:** deferred or retried maintenance has no
  privilege over newer publications. Each auxiliary write revalidates the
  current committed receipt's `publicationId` against the publication the
  maintenance was prepared for; a mismatch abandons the old maintenance so
  delayed maintenance for A cannot overwrite auxiliary state belonging to B.
- **Cancellation:** cancellation before receipt rename leaves previous
  publication authoritative; candidate staging is abandoned/cleaned (lease
  release/prune) without touching shared files. Cancellation after rename/while
  durability confirmation is pending cannot report "nothing published"; see
  §4.4.
- **External writers:** no lock stops external same-user processes from
  modifying committed files; verified-result ownership/content verification/
  revalidation (§3) and private permissions narrow this but do not make files
  immutable. Full guarantee against malicious same-user writers requires
  authenticity/keying/OS controls outside scope.

### 4.4 Commit outcome states, caller status, cancellation and recovery

1. **Before commit (staging/preparation/digest/precondition failure or
   cancellation before atomic rename):** previous receipt/publication remains
   authoritative. Report failure/cancelled; clean candidate staging via lease
   (or leave orphan for next cleanup if crash); no caller result; no destination
   change.
2. **Atomic replacement attempted but failed (rename error:** old receipt remains
   on disk (assuming atomic filesystem semantics); previous publication
   confirmed intact. Report failed, not committed; clean staging/retry when
   safe. If filesystem reports ambiguous error, treat as durability-unconfirmed
   below.
3. **Replacement succeeded, durability confirmation failed (fsync receipt or
   parent directory error after rename, or process killed before confirmation):**
   outcome **indeterminate / possibly committed**. The new receipt may be
   visible and may survive crash; old receipt may not be restored reliably.
   **Do not automatically roll back/delete new generation.** The visible
   receipt retains the commit-attempt `publishedAt` finalized after
   precondition revalidation; if durability confirmation takes longer, that
   timestamp is not the time when the durability operation completed. Report
   an explicit unconfirmed/possibly-committed status to the caller and
   diagnostics; retain both candidate and prior generation files/evidence; on
   retry or restart re-read `generation.json`:
   - if it contains candidate `publicationId`/valid committed receipt → treat
     commit as visible/committed; complete maintenance/report durable
     confirmation status conservatively (caller learns it may already be
     published; no false "nothing published");
   - if it still contains previous receipt → candidate is uncommitted; may
     retry commit only if lease/staging still owned/valid/preconditions still
     hold, otherwise discard candidate and report failure;
   - if receipt unreadable/partial (should be impossible with atomic replace) →
     fail closed as corrupt modern state, preserve evidence, require explicit
     recovery; never fall back to legacy.
   Cancellation arriving after rename follows the same inspection/reporting.
4. **Confirmed commit:** rename plus receipt/parent fsync returned success
   (subject to DEBT-016 unmeasured power-loss limitations). Caller success;
   independent of later maintenance failures. In-memory result may be installed.
   `publishedAt` remains the commit-attempt timestamp finalized after
   precondition revalidation immediately before the commit rename (§4.2), not a
   timestamp asserting when that durability confirmation completed.
5. **Post-commit maintenance failed** (stable map write, marker update,
   telemetry removal, prune): commit remains confirmed; report success with
   maintenance-pending diagnostics/warnings; v3 readers operate from receipt;
   auxiliary artifacts are stale but safe/reconciled on next operation/startup;
   do not delete committed files or retry commit as if failed. Deferred/
   retried maintenance must revalidate the current `publicationId` before
   touching auxiliary state and must not overwrite a newer publication B's
   auxiliary files (§4.2/§4.3). Caller/machine contract should expose a
   non-fatal maintenance warning where appropriate (proposed additive detail;
   existing CLI exit codes preserved unless owner changes).

**Restart/recovery:** read valid current v3 receipt as authority; best-effort
reconcile auxiliary stable map/marker from receipt; prune only files not
referenced by current/previous/pinned/leased publications and respecting
confirmed evidence preservation; orphan candidates cleaned via expired/owned
staging leases, never deleting files referenced by any valid receipt. No
rollback of confirmed commit on restart because of maintenance mismatch; a
stale auxiliary map is never used to override the receipt.

### 4.5 Failure-state table (v3 publication)

| Stage | Persistent state after failure/crash | Committed? | Caller status / recovery | Reader behavior |
|---|---|---|---|---|
| Stage rows/maps, write markers | Candidate UUID files/lease only; old receipt/stable/marker untouched | No | Failed/cancelled; release lease/cleanup candidate; retry/new execution | Sees previous publication unchanged; ignores unreferenced candidates |
| Close writers/fsync row/maps | Candidate finalized partially; old receipt untouched | No | Failed; preserve/cleanup per policy; retry | Previous publication |
| Digest/length computation | Candidate files unchanged; no shared state | No | Failed/cancelled; cleanup candidate; retry | Previous publication |
| Receipt template prep/validate (final `publishedAt`/`metadataSha256` finalized under lock) | Private temp candidate; old receipt untouched | No | Failed; remove temp/candidate or keep for retry if valid | Previous publication |
| Lock acquisition timeout/unavailable | Candidate staged; old receipt untouched | No | Failed (lock unavailable) not committed; cleanup/retry per lease; lock-holder operation unaffected | Previous publication |
| Preconditions revalidation fail (lease/identity/definition/param/context/supersession/capabilities) | Candidate files unchanged; old receipt untouched | No | Failed before commit; cleanup; report reason; no silent relabel/overwrite | Previous publication; newer publication preserved |
| Atomic receipt rename fails | Old receipt intact (normal semantics); candidate files unreferenced | No (or ambiguous → treat as unconfirmed) | Failed/not committed; inspect receipt if ambiguous; retry or cleanup candidate | Previous publication |
| Receipt rename succeeds; fsync receipt/dir fails or crash before confirmation | New receipt may be visible; both generations/evidence retained | **Indeterminate / possibly committed** | Report unconfirmed; inspect receipt on retry/restart; if candidate visible → committed + maintenance; if old → not committed and retry/cleanup; no automatic rollback | If new receipt valid, readers see committed new publication; otherwise previous; fail closed if receipt unreadable |
| Confirmed commit | New receipt durable; row/map committed | Yes | Success (durability caveat DEBT-016) | New publication verified per §6 |
| Post-commit stable map update fails | New receipt committed; stable map stale/previous | Yes | Success with maintenance warning; reconcile later | v3 uses receipt; stale aux ignored/warned |
| Post-commit format marker write fails | New receipt committed; marker stale | Yes | Success + warning; reconcile | v3 uses receipt; incomplete-modern checks only when receipt absent |
| Post-commit prune/telemetry cleanup fails | New receipt committed; extra old/unreferenced files/telemetry remain | Yes | Success + warning; retry cleanup safely | Receipt selects current; extra files inert |
| Cancellation before receipt rename | Old publication | No | Cancelled; cleanup staging; no destination/document change | Previous publication |
| Cancellation after receipt rename | Same as durability-unconfirmed/confirmed depending confirmation | Possibly/Yes | Must not report nothing published; inspect/report committed or unconfirmed; preserve files | Receipt authority |
| Crash before receipt rename | Old receipt authoritative; candidate orphan with lease expiry | No | Startup cleanup via leases; no auto retry required | Previous publication |
| Crash after receipt rename before aux/maintenance | New receipt authoritative; aux possibly stale | Yes | Startup reconcile aux/prune; report maintenance pending if observed | New publication from receipt |

All maintenance operations in the table (immediate or deferred) revalidate the
current committed receipt's publication identity before changing auxiliary
state; delayed maintenance for publication A that observes newer publication B
abandons its auxiliary writes so B's auxiliary state is never overwritten
(§4.2/§4.3). `publishedAt` in a visible receipt is its commit-attempt timestamp
finalized under the lock immediately before the commit rename; it does not
timestamp a later durability completion.

**DEBT-016 note:** these semantics define observed atomic-replace/fsync success
and failure handling; they do not claim measured storage-device power-loss
guarantees. Power-loss durability investigation remains deferred.

---

## 5. Receipt v3 specification (revision 3 proposal awaiting approval)

### 5.1 Version boundary and compatibility

**Proposed schema file:** [`MAD_RECEIPT_V3_SCHEMA.json`](MAD_RECEIPT_V3_SCHEMA.json)
(JSON Schema draft 2020-12; a documentation proposal, not a production asset or
adopted format). It validates syntax/field shapes only; constraints not
expressible in JSON Schema remain normative here and in semantic validation.

- **New envelope version; no mutation of v1/v2.** Version 3 is a new strict
  top-level schema. v1/v2 remain readable under their existing rules where
  practical (`content: not-checked`; no content binding); they are no longer
  emitted after v3 activation (§10). Unknown version values are refused
  unsupported; no v3/v1/v2 dual emission and no in-place upgrade of old
  receipts.
- **Older readers of v3:** a build not supporting v3 refuses it as unsupported
  (existing `E_GENERATION`/actionable newer-build or refresh message). This
  pre-release direction accepts that old builds cannot read v3 caches; no
  compatibility baseline is promised (DESIGN-015). New builds tell the user
  when a publication requires a newer build.
- **v3-capable reader and older receipts:** keeps v1/v2 read support where
  practical with existing structural/schema checks and `content: not-checked`;
  never reinterprets v1/v2 as v3 or treats missing v3 evidence as optional.
- **What v3 changes beyond whole-file digests:** identity separation
  (`publicationId`, `execution`, `executionDefinition`, `documentRevisionSha256`,
  `executionContext`), `metadataSha256` and associations, root/node
  `queryIdentifier`, and map markers. `v1/v2` exact-file `definitionSha256`
  staleness behavior is unchanged for v1/v2 receipts only; v3 uses execution-
  definition compatibility and immutable provenance (§7).
- **Baseline required capabilities** (sorted unique):
  `content-integrity-sha-256`, `execution-context-binding-v1`,
  `execution-definition-digest-v1`, `publication-associations-v1`,
  `receipt-metadata-sha-256`, `row-storage-mad-sqlite-result-v1`. Any unknown
  required token is refused unsupported before row/file consumption; future
  additions use new tokens/scheme/versions rather than silent optionality.
- **Map marker in v3 column maps:** retained maps carry `madPublication` (see
  §5.4); maps with v3 marker but missing/invalid receipt are incomplete modern,
  never legacy. Stripping receipt, marker, retained maps and map marker leaves
  bytes indistinguishable from genuine legacy storage (BUG-079), stated
  wherever legacy status is reported.

### 5.2 Canonical serialization, `metadataSha256` and strict parsing

- **Canonical JSON (used for `metadataSha256` and canonical receipt file
  bytes):**
  - **Encoding / Unicode:** UTF-8 without BOM; valid Unicode scalar values only
    (unpaired surrogates and invalid UTF-8 are rejected). No Unicode
    normalization (NFC/NFD/NFKC/NFKD) is applied; distinct code-point spellings
    remain distinct strings and keys.
  - **Objects/arrays:** object keys are unique; duplicate keys in any object
    are invalid and rejected by readers (the canonical writer never emits
    them). Keys are sorted in ascending order of their Unicode code-point
    sequence (equivalently UTF-8 byte order for valid scalar values; not
    locale collation and not UTF-16 code-unit order). Arrays preserve their
    order. No insignificant whitespace appears outside strings.
  - **Strings:** escape only `"` (`\"`), `\` (`\\`), U+0008 (`\b`),
    U+0009 (`\t`), U+000A (`\n`), U+000C (`\f`), U+000D (`\r`), and every
    other U+0000–U+001F control character as `\u00xx` with lowercase hex
    digits. Emit every other character (including `/`, U+007F and non-ASCII
    scalar values) literally as UTF-8; never emit non-ASCII `\uXXXX` escapes
    or uppercase hex escapes.
  - **Numbers:** integral JSON number tokens only, in the IEEE-754 exact
    JSON-safe integer range `[-(2^53 - 1), 2^53 - 1]`; canonical form is `0`
    or an optional `-` followed by `[1-9][0-9]*` (no leading zeros, plus sign,
    fraction, exponent or negative zero). v3 receipts contain no floats,
    booleans or nulls.
  - **`metadataSha256`:** the lowercase 64-hex SHA-256 of the UTF-8 bytes of
    `MAD-RECEIPT-METADATA-V3`, followed by exactly one byte `0x0A`, followed by
    the canonical JSON of the complete receipt object with only the top-level
    `metadataSha256` field omitted (the payload object includes all other
    top-level and nested fields). The canonical JSON used for this digest has
    **no trailing newline**. Canonicalization operates on the parsed JSON
    value: key order/whitespace in a file does not change the digest, but
    duplicate keys, non-canonical/out-of-range numbers, invalid Unicode/UTF-8
    and unknown/schema-invalid fields are rejected. Thus:
    - no self-reference; the digest field is omitted from its own input;
    - it covers all metadata including `publishedAt`, `executedAt`,
      execution/document IDs/digests, parameter/context objects, sources,
      rowStorage, capabilities, columns, root/node entries, content integrity
      objects and publication state;
    - accidental single-field changes (valid timestamp swap, source label,
      caps/order, entry swap, generation/file/digest change without
      recomputation) fail validation;
    - it is **not authenticity**: an accidental change cannot recompute it,
      but a coherent rewrite can; semantic cross-checks with document/context/
      maps/files still apply and are not replaced by `metadataSha256`.
  - **Receipt file bytes:** a v3 writer emits the canonical JSON of the
    complete receipt (including `metadataSha256`), UTF-8 without BOM, followed
    by **exactly one trailing LF** (`0x0A`) and no other trailing whitespace or
    newlines. The pretty-printed examples in §5.7 are for readability; their
    checksums use the canonical compact form.
- **Readers** validate semantics independently of harmless key order/whitespace
  where feasible, but reject duplicate keys, non-integer/out-of-range numbers,
  invalid UTF-8/Unicode, trailing garbage, wrong value types and unknown/
  missing fields (except the documented optional fields `parameter` present
  iff parameterized and per-column `scale` present iff authoritative). A
  reader may additionally require canonical bytes if policy chooses; the
  prototype treats benign key reordering as semantically equivalent (§8.1).
- **Unexpected fields/values:** malformed → `malformed_receipt`/
  `inconsistent_metadata`; unsupported known-future versions/capabilities/
  storage/algorithm/column type → `unsupported_publication`; never legacy
  fallback.
- **Timestamps:** strict `YYYY-MM-DDTHH:MM:SSZ` UTC; calendar/time validity
  checked semantically; `executedAt <= publishedAt` required (future/anomalous
  clock differences fail metadata validation or explicit policy, not silently
  clamped). Both are integrity-protected; `executedAt` is data freshness time,
  `publishedAt` is the commit-attempt timestamp of the successfully published
  receipt (§4.2, §5.3, §8.1).

### 5.3 Top-level and entry fields (revised schema)

| Field | Type | Required | Meaning and validation |
|---|---|---|---|
| `version` | integer `3` | Yes | Receipt envelope version. Other values unsupported. |
| `publication` | object `{"state":"committed"}` | Yes | Persisted receipt always records committed state; missing/other state invalid/incomplete; never accepted as verified. |
| `publicationId` | lowercase canonical UUID string | Yes | Unique identifier for this commit/publication event; distinct from generation/execution IDs; binds map markers and supersession; new ID per commit (including promotion/republication). |
| `generation` | lowercase canonical UUID string | Yes | Root generation token; names root row/map files; unique across root and node entries. |
| `queryIdentifier` | string `"0"` | Yes | Root entry query identifier (explicit association; map root marker matches `"0"`). |
| `publishedAt` | UTC timestamp | Yes | Commit-attempt timestamp of the successfully published receipt: finalized under the publication lock after successful precondition revalidation, immediately before the commit rename of the prepared receipt (§4.2); operational timestamp used for publication age/audit; integrity-protected; immutable; not data execution time (freshness checks for v3 data use `executedAt`, §8.1) and not a timestamp of a future durability operation's completion. |
| `execution` | object `{id, executedAt}` | Yes | `id`: lowercase UUID of the execution/run that produced the data; `executedAt`: UTC completion time of that execution. Preserved on promotion/publication; never set to save/promotion time unless that is genuinely when execution occurred. Retries/new runs get new IDs. |
| `documentRevisionSha256` | SHA-256 hex | Yes | Exact `.mad` bytes revision captured for the execution/producing document snapshot (provenance). A later presentation-only save may differ; compatibility is governed by `executionDefinition`; do not restamp. |
| `executionDefinition` | `{scheme:"MAD-EXECUTION-DEFINITION-V1", digest:<sha256>}` | Yes | Conservative execution-affecting definition projection (§1, §7). Must equal the current document's canonical execution-definition digest under the approved contract; if equivalence cannot be proven the digest changes. Presentation edits that do not alter this digest remain compatible with original data provenance. |
| `parameter` | object | Present iff document declares parameters; forbidden otherwise | `declarationDigest`: SHA-256 of canonical parameter declarations (types/defaults/scopes/names contract); `valueFingerprint`: exactly `{scheme:"MAD-PARAM-VALUES-V1", algorithm:"hmac-sha256", keyId:<sha256>, digest:<sha256>}` using private local key; no plaintext values; must match effective values and declarations; missing/mismatched key/keyId/scheme/algorithm fails closed. |
| `executionContext` | object `{scheme:"MAD-EXECUTION-CONTEXT-V1", scope:"user-local", keyId, binding}` | Yes | Opaque keyed local execution/access/source context binding (§2); `keyId` and `binding` lowercase SHA-256 hex; compared with current context before automatic result reuse; mismatch → `context_incompatible`; never contains credentials/raw sensitive values. Future service scopes use new schemes/capabilities. |
| `rowStorage` | object `{format:"mad-sqlite-result", version:1}` | Yes | Physical row-layout contract/version (R1.0B ordinary rowid table/columns/declared types/cell rules). Unknown format/version unsupported. Future typed storage uses new version/capability. |
| `requiredCapabilities` | sorted unique non-empty strings | Yes | Must contain every baseline token; unknown token unsupported before file reads. Ordering/duplication checked semantically (JSON Schema cannot enforce sorted order). |
| `integrityAlgorithm` | `"sha-256"` | Yes | Algorithm for all per-entry file digests; must match capability/storage consistency tokens; others unsupported. |
| `metadataSha256` | SHA-256 hex | Yes | Canonical metadata digest defined in §5.2; verified before other semantic use; mismatch → `inconsistent_metadata` (or dedicated metadata-digest category if approved). |
| `sources` | array of source classification objects | Yes (may be empty) | Ordered as declared by the execution definition. Each entry has exactly `driver` (classification token from the closed set) and `identity` = `{scheme:"MAD-SOURCE-IDENTITY-V1", algorithm:"hmac-sha256", keyId:<sha256>, digest:<sha256>}`. `identity.keyId` must equal `executionContext.keyId`; `identity.digest` is the HMAC-SHA256 under the private local execution-context key over the UTF-8 domain prefix `MAD-SOURCE-IDENTITY-V1\n` followed by the canonical JSON of the resolved local source descriptor (driver plus endpoint/resolution facts used locally; no account names, credentials or parameter values). Raw hostnames, ports, database paths/names, instance names, account names, credentials and parameter values are never persisted in v3 receipts. Validated against the execution definition's declared sources through these opaque identities (§2.3); source mismatch → `inconsistent_metadata`; missing/mismatched context key/keyId → `context_incompatible`/`inconsistent_metadata`. |
| `nodes` | object mapping canonical positive decimal query-identifier keys → node entries | Yes (`{}` allowed) | Each node entry includes `queryIdentifier` equal to its key; generations/files unique; exact node set must match the execution definition's required node plan (completeness); extra/missing nodes fail closed. Root is always required. |
| Root result-entry fields | `generation`, `queryIdentifier:"0"`, `rowFile`, `columnMapFile`, `rowCount`, `columns`, `integrity` | Yes | `rowFile` = `<generation>.maddb`; `columnMapFile` = `<generation>.mdcache`; safe plain filenames; regular non-symlink files in the cache directory; no journal/WAL/SHM sidecars; `rowFileBytes > 0` and `columnMapBytes > 0`; rowCount non-negative equals map rowCounter and observed count; zero-row file remains valid SQLite database (observed 16,384 bytes); columns non-empty for non-zero rows (and validated against SQLite/map). |

Result-entry fields (root inline and each `nodes` value):

| Field | Type | Required | Validation |
|---|---|---|---|
| `generation` | lowercase canonical UUID | Yes | Names files; unique across root/nodes. |
| `queryIdentifier` | canonical decimal string | Yes | `"0"` for root inline; positive canonical integer equal to `nodes` key for node entries; map marker queryIdentifier equals it. |
| `rowFile` | safe filename | Yes | Exactly `<generation>.maddb`; regular non-symlink; no sidecars; length/digest match integrity. |
| `columnMapFile` | safe filename | Yes | Exactly `<generation>.mdcache`; regular non-symlink; binary plist readable; length/digest match integrity. |
| `rowCount` | integer ≥0 | Yes | Equals map rowCounter and observed SQLite count; never repaired silently. |
| `columns` | ordered array | Yes | Described below; matches map `columnKeys` order/columns and SQLite physical order. |
| `integrity` | `{rowFileSha256,rowFileBytes,columnMapSha256,columnMapBytes}` | Yes | Lowercase 64-hex digests over exact finalized file bytes; byte lengths positive ints equal actual sizes; both verified before entry use. |

`metadataSha256` covers root fields, `nodes` object and all entry fields,
including integrity objects and column declarations. The parsed map's marker
and columns are cross-checked against these fields after map digest verification
(§5.4). `sources` retains only non-sensitive source classification (`driver`)
and opaque keyed source identities; the `executionContext` binding carries the
effective authorization/resolution context, and the raw local descriptor is
never persisted in the receipt (§2.3).

### 5.4 Publication associations and map marker

Retained column maps (and the stable root compatibility map) carry a binary
plist top-level key `madPublication`:

```json
{
  "schema": "mad-publication-map-marker-v1",
  "publicationId": "<same publicationId as receipt>",
  "entryGeneration": "<generation of the entry this map describes>",
  "queryIdentifier": "0",
  "receiptVersion": 3
}
```

- Root retained map and stable map marker use root generation and
  `queryIdentifier:"0"`; each node retained map uses that node generation and
  positive `queryIdentifier`. Because the marker is inside the map bytes, the
  receipt's `columnMapSha256`/`columnMapBytes` binds the marker; because the
  marker includes `publicationId`, `entryGeneration` and `queryIdentifier`,
  accidentally swapping complete node entries/maps, substituting an existing
  generation's map or mixing publications is detected even when schemas/columns
  are identical and even if `metadataSha256` is recomputed for a receipt-only
  edit. A coherent rewrite of files, markers and receipt remains outside the
  accidental guarantee.
- Lexical validation: parse verified map bytes; require `madPublication`
  exact schema string, publicationId/entryGeneration/queryIdentifier/
  receiptVersion equal to the receipt entry; map `urlFastCache` equals
  `rowFile`; `rowCounter` equals `rowCount`; `columnKeys` list length/order
  matches receipt `columns` and map columns dictionary (`columns[physicalKey]`
  identifier/type/encoding/scale cross-check).
- Stable compatibility map is auxiliary: if it carries the current
  publicationId, its marker must agree with root entry; if it carries a
  different publicationId it is stale maintenance state (warning, not failure
  while valid receipt exists); v3 marker without a valid receipt is
  incomplete/modern invalid, never legacy.

### 5.5 Ordered columns and field-type boundary

`columns` is ordered logical identity. Each entry exact fields:

| Field | Type | Required | Validation |
|---|---|---|---|
| `key` | non-empty string | Yes | Logical column identifier; unique within entry; equals map column `identifier` at physical `columnKeys` position; order equals map `columnKeys`/SQLite physical order. |
| `type` | logical type token | Yes | Known `MADDataType` token; equals map logical type and compatible declared SQLite type/document schema (R1.0B rules). Unknown type token unsupported. |
| `encoding` | semantic token (`number`,`decimal-string`,`boolean`,`base64`,`string`) | Yes | Equals deterministic encoding for type; retained as declared logical encoding contract. |
| `scale` | integer `1..38` | Present only when authoritative | Decimal/Number columns only; equals map positive `dataPercision` and declared query schema scale when present; omitted when 0/unspecified or non-supported type; absence means no authoritative scale, not zero. |

**Deferred fields:** `precision` and `nullable` are not emitted in v3.0;
`dataLength`/`isNotNull` are not authoritative precision/nullability contracts.
Adding them requires the DESIGN-008/3E.3C logical field contract, a new
capability token and a defined receipt extension/version (§9.3); v3 does not
pretend to guarantee them.

**R1.0D2A implementation clarification (2026-12-27):** the implemented
metadata validator accepts the known `MADDataType` tokens (excluding the enum
gap), requires each type's deterministic encoding token, and permits an
authoritative `scale` only on `MADDataTypeDecimal` and `MADDataTypeNumber`
with a positive value 1–38. Unknown type tokens are `unsupported_publication`;
`scale` on any other logical type is `inconsistent_metadata`; scale values
outside 1–38 are malformed metadata. `dataPercision` is never reinterpreted as
general precision and no precision, nullability or temporal semantics are
inferred. `DESIGN-008` remains the separate pending field-contract decision.

### 5.6 Validation order, failure categories and verification states

A v3 reader validates in order, failing closed at the first blocking category:

1. **Envelope/unsupported:** strict JSON parse/duplicate/integer/UTF-8; version,
   capabilities, algorithm, rowStorage, known column types. Unknown future
   constructs → `unsupported_publication`; malformed → `malformed_receipt`.
2. **Metadata digest and semantics:** canonical `metadataSha256`; schema exact
   fields; capability sort/baseline; valid timestamps and `executedAt <=
   publishedAt`; parameter presence/declaration/value binding; source
   classification/opaque identity binding and keyId equality; document
   `executionDefinition` compatibility; `executionContext`
   compatibility; node completeness/plan; unique IDs/generations/files;
   `queryIdentifier`/name relationships. Presentation-only document revision
   difference is a provenance warning, not failure.
3. **Structure:** receipt names exist as regular non-symlink files; no sidecars;
   exact byte lengths; map binary plist parse; layout/SQLite header/table/column
   types/count structure per existing R1.0A/R1.0B checks. Structure validation
   reads only necessary metadata/pages; content hash is not yet done.
4. **Content:** streaming SHA-256 of exact finalized row file and retained map
   over owned descriptors; compare length/digest; parse/use map from verified
   bytes; re-check marker/associations after hash; record verified epoch/entry
   state.
5. **Consumption:** only through verified-result ownership contract (§3.4);
   error-aware cell decode + query-scoped document type/scale checks; a failure
   is `E_OUTPUT`/row-read failure, never NULL/partial success.

**Failure category proposal** (machine tokens pending DESIGN-014 error-contract
decision; existing CLI exit codes/statuses preserved unless owner approves
additions): `malformed_receipt`, `inconsistent_metadata`,
`incomplete_publication`, `unsupported_publication`, `content_digest_mismatch`,
`structural_damage`, `context_incompatible`, `definition_incompatible`,
`unverified_historical`, `cancelled`. All refuse affected consumption without
substitution/refresh/credentials/destination change; diagnostics identify
receipt field/entry/file role/generation token/reason without row values,
parameter values, account secrets or credentials.

**R1.0D2A implementation clarification (2026-12-27):** the implemented
validator treats an internally contradictory `sources[].identity.keyId` and
the receipt's own `executionContext.keyId` as `inconsistent_metadata` before
any current-context comparison; an internally coherent receipt whose required
execution context differs from the independently supplied current context is
`context_incompatible`. Missing required external verification evidence is
reported as a distinct `verification_evidence_unavailable` outcome (not a
receipt failure category and never a metadata-validated claim). Implemented
metadata behavior, the conformance coverage matrix and pending D2B–D6
responsibilities are recorded in
[`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md).

**R1.0D2A independent-review correction (2026-12-27, commit `0e2c8a7bd`):**
Diagnostics retain precise paths for known schema members and safe positional
indices; unknown member names and dynamic node identifiers that have not
passed syntax validation are represented by the safe placeholder
`<unexpected>` instead of echoing the supplied name, and receipt values are
never included in diagnostic representations. `checkedFacts` sets a bit only
after the complete comparison satisfies its applicable policy: a failed,
unavailable or incomplete comparison (including a collection-level check that
stops at a later source, node, marker or observation) does not establish that
fact, while previously completed successful facts remain visible on failed or
evidence-unavailable results. The warning-bearing `AuxiliaryStableMap` and
`DocumentRevision` bits mean the supplied comparison completed under its
policy (including stale-auxiliary or presentation-only difference warnings),
not exact identity equality; inspect `warnings`.

**Verification states** are defined separately in §6.1. Metadata-only surfaces
never claim content verification; structure-valid/content-unchecked results
report available/rowCount with explicit states; data/export/print require
content-verified (or explicit unverified-historical recovery policy).

### 5.7 Complete synthetic receipt examples and validation

Four complete, independently parseable synthetic receipts follow. They are
pretty-printed for readability; `metadataSha256` uses the canonical compact
serialization and single-LF file form defined in §5.2. They were generated
with the private script `scripts/build_receipt_examples.py` (revision-3 source
privacy update in `scripts/update_receipt_rev3.py`) together with synthetic
SQLite row files and binary-plist maps (private fixtures; not committed),
using real SHA-256/byte lengths and real map markers, and validated with the
established `jsonschema` 4.26.0 `Draft202012Validator` against
[`MAD_RECEIPT_V3_SCHEMA.json`](MAD_RECEIPT_V3_SCHEMA.json): 4/4 schema-valid.
Negative schema cases (missing `metadataSha256`, extra root field, uppercase
digest/UUID, malformed timestamp, pending publication state, zero length,
negative row count, bad encoding, missing node `queryIdentifier`, unknown root
query ID, missing execution, wrong storage version, missing baseline capability,
raw source endpoint fields) were all rejected (17/17).
Semantic constraints not expressible in JSON Schema were exercised separately
with the private prototype (65/65 cases covering 4 schema
positives, 17 schema negatives and 44 semantic cases; see
§3.7/§8.1 and raw `logs/receipt-validation-results.json`). Composed and
zero-row examples keep their original checksums because their logical content
did not change; ordinary and parameterized examples replace raw source
database names with opaque `MAD-SOURCE-IDENTITY-V1` identities and carry
recomputed checksums. JSON Schema alone does not validate file existence/
hashes, metadata digest, binding to document/context, source identity HMAC,
node plan completeness, markers, duplicates, timestamps or SQLite structure;
semantic validation is required.

**A. Ordinary unparameterized report (12 rows, Decimal amount with authoritative scale 2).**

```json
{
  "columnMapFile": "f069027c-b600-434c-a6ab-191cf66934fe.mdcache",
  "columns": [
    {
      "encoding": "number",
      "key": "\"ledger0\".\"entry_id\"",
      "type": "MADDataTypeInteger"
    },
    {
      "encoding": "string",
      "key": "\"ledger0\".\"region\"",
      "type": "MADDataTypeString"
    },
    {
      "encoding": "decimal-string",
      "key": "\"ledger0\".\"amount\"",
      "scale": 2,
      "type": "MADDataTypeDecimal"
    },
    {
      "encoding": "string",
      "key": "\"ledger0\".\"note\"",
      "type": "MADDataTypeString"
    }
  ],
  "documentRevisionSha256": "228966e02436a3a39f2f3195ce2c03afe8e88e530cac8566d1312d42eb3e7510",
  "execution": {
    "executedAt": "2026-12-27T00:00:00Z",
    "id": "1a718046-8bbe-4a58-b62b-2af56936a98b"
  },
  "executionContext": {
    "binding": "6b26802be2f38b38e217d87d48d5a9f2a0ab093346a6ca9d44c2dbc692e0fe67",
    "keyId": "c9d5443161f6a9e5dbc8e646df8d0a1d26feef58da4b252fae889b7096ab2aca",
    "scheme": "MAD-EXECUTION-CONTEXT-V1",
    "scope": "user-local"
  },
  "executionDefinition": {
    "digest": "3653994684b5ae9b1f27d11c0845b0473f8af11ed5dbc591d7dd59dbf1602c44",
    "scheme": "MAD-EXECUTION-DEFINITION-V1"
  },
  "generation": "f069027c-b600-434c-a6ab-191cf66934fe",
  "integrity": {
    "columnMapBytes": 1022,
    "columnMapSha256": "9cfa066a606799dfd46407a7e4f5550b5f407bcca09d8178325d9ccd6dc04cac",
    "rowFileBytes": 16384,
    "rowFileSha256": "cf6673f753443683d78df285af0e08423929067f8ef33d027ad5b2eb01d384fa"
  },
  "integrityAlgorithm": "sha-256",
  "metadataSha256": "d698f0ec847d9b3b08b3f18146c2b08e796f93b88464353ddf892e01ec813ad1",
  "nodes": {},
  "publication": {
    "state": "committed"
  },
  "publicationId": "198b4209-43d6-4df7-ae23-8785af19469d",
  "publishedAt": "2026-12-27T00:05:00Z",
  "queryIdentifier": "0",
  "requiredCapabilities": [
    "content-integrity-sha-256",
    "execution-context-binding-v1",
    "execution-definition-digest-v1",
    "publication-associations-v1",
    "receipt-metadata-sha-256",
    "row-storage-mad-sqlite-result-v1"
  ],
  "rowCount": 12,
  "rowFile": "f069027c-b600-434c-a6ab-191cf66934fe.maddb",
  "rowStorage": {
    "format": "mad-sqlite-result",
    "version": 1
  },
  "sources": [
    {
      "driver": "sqlite3",
      "identity": {
        "algorithm": "hmac-sha256",
        "digest": "5e3e367ce35c42db6f7c358ac5698ca3885eb43c9ce3b90d665d1d5b1fbfdac4",
        "keyId": "c9d5443161f6a9e5dbc8e646df8d0a1d26feef58da4b252fae889b7096ab2aca",
        "scheme": "MAD-SOURCE-IDENTITY-V1"
      }
    }
  ],
  "version": 3
}
```

**B. Parameterized report (5 rows; keyed parameter identity; no plaintext values).**

```json
{
  "columnMapFile": "7e1f51ab-8bb2-4dea-a0fb-b5706540bb99.mdcache",
  "columns": [
    {
      "encoding": "number",
      "key": "\"ledger0\".\"entry_id\"",
      "type": "MADDataTypeInteger"
    },
    {
      "encoding": "decimal-string",
      "key": "\"ledger0\".\"amount\"",
      "scale": 2,
      "type": "MADDataTypeDecimal"
    }
  ],
  "documentRevisionSha256": "25feade55be41da40480039a573ae2b61d24afcc93fab6a3470913bee634803b",
  "execution": {
    "executedAt": "2026-12-27T00:01:00Z",
    "id": "1d1f4068-0ed4-422c-b474-1c6637ce237b"
  },
  "executionContext": {
    "binding": "28450da9a45e30bcc2e5841ad6686575cc9ba4175436fc669f88864b02a68b77",
    "keyId": "d653473f4d472de634c335f9a7c607d2c12808133f6198e1483627d827b98fb2",
    "scheme": "MAD-EXECUTION-CONTEXT-V1",
    "scope": "user-local"
  },
  "executionDefinition": {
    "digest": "c6369d03dc1e0a314c068cc1536c03020aed9cf2280ce982d2e490ee8ca05f9b",
    "scheme": "MAD-EXECUTION-DEFINITION-V1"
  },
  "generation": "7e1f51ab-8bb2-4dea-a0fb-b5706540bb99",
  "integrity": {
    "columnMapBytes": 865,
    "columnMapSha256": "f6b3b9f3dd41152a9033d007efcecf03806e71637482e65bccecbdaefed339f9",
    "rowFileBytes": 16384,
    "rowFileSha256": "e68f447eefcc15ef99f0ab81dd3dcfbfc6dbde7dd5e40087e76c78c42b16da73"
  },
  "integrityAlgorithm": "sha-256",
  "metadataSha256": "de37f5b2c9c0ce5046cb7188d7cbaa9a3dd2cf88d4a335a3302a669a44af2aaa",
  "nodes": {},
  "parameter": {
    "declarationDigest": "d5b4cf7fe93b4e30f53f35788819c717f688e0f8a5dae48461dede5cb5393f09",
    "valueFingerprint": {
      "algorithm": "hmac-sha256",
      "digest": "40f2ea57839b333f8d633a2552dab50c81648ddcef704349c7d60c2df937f1a1",
      "keyId": "5ed6183e931162018c22dac7ede42d7371176e57d330c107f73a28c9a251302e",
      "scheme": "MAD-PARAM-VALUES-V1"
    }
  },
  "publication": {
    "state": "committed"
  },
  "publicationId": "3434edbc-7473-403f-b700-fe135ceaf861",
  "publishedAt": "2026-12-27T00:06:00Z",
  "queryIdentifier": "0",
  "requiredCapabilities": [
    "content-integrity-sha-256",
    "execution-context-binding-v1",
    "execution-definition-digest-v1",
    "publication-associations-v1",
    "receipt-metadata-sha-256",
    "row-storage-mad-sqlite-result-v1"
  ],
  "rowCount": 5,
  "rowFile": "7e1f51ab-8bb2-4dea-a0fb-b5706540bb99.maddb",
  "rowStorage": {
    "format": "mad-sqlite-result",
    "version": 1
  },
  "sources": [
    {
      "driver": "sqlite3",
      "identity": {
        "algorithm": "hmac-sha256",
        "digest": "b192b720de9ae69ae95c5921cecce5a269ace45d4910f76f27bdd434a31ce7c1",
        "keyId": "d653473f4d472de634c335f9a7c607d2c12808133f6198e1483627d827b98fb2",
        "scheme": "MAD-SOURCE-IDENTITY-V1"
      }
    }
  ],
  "version": 3
}
```

**C. Composed report (root plus nodes 12 and 13; identical node schemas demonstrate map-marker association checks).**

```json
{
  "columnMapFile": "d9eefa7b-0c3f-40a9-bd26-56523b98a2a4.mdcache",
  "columns": [
    {
      "encoding": "number",
      "key": "\"root0\".\"order_id\"",
      "type": "MADDataTypeInteger"
    },
    {
      "encoding": "decimal-string",
      "key": "\"root0\".\"total\"",
      "scale": 2,
      "type": "MADDataTypeDecimal"
    }
  ],
  "documentRevisionSha256": "faa1a1315ded77aa704788233d02c25f0fd084ed0983bc4b8882033c99cdd9b9",
  "execution": {
    "executedAt": "2026-12-27T00:02:00Z",
    "id": "208b5918-9900-4917-9bed-0af74635f368"
  },
  "executionContext": {
    "binding": "443e66b5a1bf512e7bb6006a462ced6cfdf99570804039d11694ace5ae3cc31f",
    "keyId": "d3621d217a8b16dcb18b39c790b66efae98041052ce4ebf9e39bdb7a26983344",
    "scheme": "MAD-EXECUTION-CONTEXT-V1",
    "scope": "user-local"
  },
  "executionDefinition": {
    "digest": "cfe5750ef01114caa63fdd2c8199d8792999cc0decfdf295249c9e2a7b1d7a1a",
    "scheme": "MAD-EXECUTION-DEFINITION-V1"
  },
  "generation": "d9eefa7b-0c3f-40a9-bd26-56523b98a2a4",
  "integrity": {
    "columnMapBytes": 853,
    "columnMapSha256": "e350e8369aec514c1a7056b0b44e2de78988c847c6398839a13c60430a142896",
    "rowFileBytes": 16384,
    "rowFileSha256": "160a4ea6b550790d013bbe9dd8a36a23a71684c9d01be44ae19891a9b7504f93"
  },
  "integrityAlgorithm": "sha-256",
  "metadataSha256": "a6deb624bd32550267d6a63dbce19ed3d2d8c22c1023fa80c6095ac748b2a088",
  "nodes": {
    "12": {
      "columnMapFile": "3cad02c4-3e91-444e-8333-a4f89512ee0a.mdcache",
      "columns": [
        {
          "encoding": "number",
          "key": "\"node0\".\"id\"",
          "type": "MADDataTypeInteger"
        },
        {
          "encoding": "decimal-string",
          "key": "\"node0\".\"amount\"",
          "scale": 2,
          "type": "MADDataTypeDecimal"
        }
      ],
      "generation": "3cad02c4-3e91-444e-8333-a4f89512ee0a",
      "integrity": {
        "columnMapBytes": 852,
        "columnMapSha256": "c2f40fca5139432cbe2b64b3ce20e4aa49dff8c47f29c655c23a4d632795e38e",
        "rowFileBytes": 16384,
        "rowFileSha256": "31fe22e0dcc1c60908727b5e02a4c607074a010ed5e19cf4b558a8040b72c915"
      },
      "queryIdentifier": "12",
      "rowCount": 4,
      "rowFile": "3cad02c4-3e91-444e-8333-a4f89512ee0a.maddb"
    },
    "13": {
      "columnMapFile": "00b7352f-df8a-4b61-9644-f22ee9d2bcbc.mdcache",
      "columns": [
        {
          "encoding": "number",
          "key": "\"node0\".\"id\"",
          "type": "MADDataTypeInteger"
        },
        {
          "encoding": "decimal-string",
          "key": "\"node0\".\"amount\"",
          "scale": 2,
          "type": "MADDataTypeDecimal"
        }
      ],
      "generation": "00b7352f-df8a-4b61-9644-f22ee9d2bcbc",
      "integrity": {
        "columnMapBytes": 848,
        "columnMapSha256": "cf4ea77d649cfa82972ffb1b2286810409bd464e8187e79caec18985227ab1b4",
        "rowFileBytes": 16384,
        "rowFileSha256": "8ae9af395e5afcd96a4b75b54a5cbed75ebd7778f7826a04ce8805b9190f3a96"
      },
      "queryIdentifier": "13",
      "rowCount": 3,
      "rowFile": "00b7352f-df8a-4b61-9644-f22ee9d2bcbc.maddb"
    }
  },
  "publication": {
    "state": "committed"
  },
  "publicationId": "7e51ff5a-609c-43e8-a2fa-4c2bb55d0eaa",
  "publishedAt": "2026-12-27T00:07:00Z",
  "queryIdentifier": "0",
  "requiredCapabilities": [
    "content-integrity-sha-256",
    "execution-context-binding-v1",
    "execution-definition-digest-v1",
    "publication-associations-v1",
    "receipt-metadata-sha-256",
    "row-storage-mad-sqlite-result-v1"
  ],
  "rowCount": 6,
  "rowFile": "d9eefa7b-0c3f-40a9-bd26-56523b98a2a4.maddb",
  "rowStorage": {
    "format": "mad-sqlite-result",
    "version": 1
  },
  "sources": [],
  "version": 3
}
```

**D. Zero-row result (valid finalized SQLite file with empty result table; rowCount 0).**

```json
{
  "columnMapFile": "0f0a9f6a-6fa4-43b7-b4aa-19836c05ceb8.mdcache",
  "columns": [
    {
      "encoding": "number",
      "key": "\"ledger0\".\"entry_id\"",
      "type": "MADDataTypeInteger"
    },
    {
      "encoding": "decimal-string",
      "key": "\"ledger0\".\"amount\"",
      "scale": 2,
      "type": "MADDataTypeDecimal"
    }
  ],
  "documentRevisionSha256": "0578dfd60cc99249843d78a3eae22a073acd92b51a5fc0d832bdabceb8e4c792",
  "execution": {
    "executedAt": "2026-12-27T00:03:00Z",
    "id": "57799b91-e94d-49b4-8a0d-8a1a01578bf1"
  },
  "executionContext": {
    "binding": "63c3be48d3a9f7f2f5ace62b4b5e103e2f929e686cfe28c9d9af1906a8a1c3fc",
    "keyId": "ea59280045f348df6e3517519540dba44f82aeda27dfbf363c1c0e03252cafdb",
    "scheme": "MAD-EXECUTION-CONTEXT-V1",
    "scope": "user-local"
  },
  "executionDefinition": {
    "digest": "ef9c226d4921e413a3d0a8616567ab204090b97573c4120539a05244e1f9fb64",
    "scheme": "MAD-EXECUTION-DEFINITION-V1"
  },
  "generation": "0f0a9f6a-6fa4-43b7-b4aa-19836c05ceb8",
  "integrity": {
    "columnMapBytes": 854,
    "columnMapSha256": "0c33454e63eeb391541a069be5a6ca1508aedd75e27dc2a523bdb89d48435aeb",
    "rowFileBytes": 16384,
    "rowFileSha256": "b0273d27b2b33435095376fb3a7f46903867960fa2f64088b0a203c38b9f783c"
  },
  "integrityAlgorithm": "sha-256",
  "metadataSha256": "0257c9ecc24495836825ab6dfd3f5bedbbcae1357134cfe8ccc95f68377b5d52",
  "nodes": {},
  "publication": {
    "state": "committed"
  },
  "publicationId": "f1df419b-cb1d-4a63-9724-440984abce81",
  "publishedAt": "2026-12-27T00:08:00Z",
  "queryIdentifier": "0",
  "requiredCapabilities": [
    "content-integrity-sha-256",
    "execution-context-binding-v1",
    "execution-definition-digest-v1",
    "publication-associations-v1",
    "receipt-metadata-sha-256",
    "row-storage-mad-sqlite-result-v1"
  ],
  "rowCount": 0,
  "rowFile": "0f0a9f6a-6fa4-43b7-b4aa-19836c05ceb8.maddb",
  "rowStorage": {
    "format": "mad-sqlite-result",
    "version": 1
  },
  "sources": [],
  "version": 3
}
```

---

## 6. Verification policy, states and delivery guarantees

### 6.1 Explicit verification states and meanings

The previous draft mixed metadata-only inspection with "every data consumer
refuses unscanned mutations". The states are now explicit and orthogonal where
needed; a state never implies a stronger check than was performed.

| State | What has been established | What is **not** established | Allowed operations / labels |
|---|---|---|---|
| **Publication discovered** (`discovered`) | Receipt/publication location exists and was read/attempted; no semantic validation yet | Envelope/metadata validity, file presence/structure/content, node completeness, context compatibility | Discovery/diagnostics only; no availability/rowCount claim, no rows; errors reported as read/parse failures |
| **Metadata validated** (`metadata: valid`) | Strict envelope/schema/unsupported checks, `metadataSha256`, capability list, timestamp ordering, execution-definition/parameter/context/source bindings, node plan/completeness, unique identities/filenames/associations structurally valid | File existence/regularity/sidecars/lengths, map/SQLite structure/count, content digest | Metadata/diagnostic display may say metadata valid; **no** `available`/observed `rowCount` claim yet unless structure is also validated; rowCount, if shown from receipt, is labelled **declared**, not observed; no rows |
| **Structure validated** (`structure: valid`) | Receipt-named files exist as regular non-symlink files without sidecars; exact byte lengths match; map binary plist parses; SQLite header/ordinary-rowid table/physical columns/declared types/count and map/receipt column/count checks pass; observed SQLite row count equals declared | Whole-file content hashes/sidecar-free byte identity beyond structure checks; runtime cell values beyond structural checks (deeper cell validation occurs on consumption) | Metadata/inspection may report `available: true`, observed `rowCount`, `rows: "not-read"`, `content: "unchecked"`; never label content verified; no row bytes presented as verified |
| **Content unchecked** (`content: "unchecked"`) | Content dimension value: no current content-verified epoch exists (newly structurally validated, epoch invalidated by identity/selection change, or not requested) | Content digest/length match current bytes | Metadata/structure-only outputs with explicit `content: "unchecked"`/`not-checked`; data/export/print require content verification below (or explicit historical policy) |
| **Content verifying** (`content: "verifying"`) | Streaming SHA-256/length verification in progress over owned descriptors/pinned content | Match result not yet known | Cancellable; **no row output**; no destination change; progress may be reported |
| **Content verified** (`content: "verified"`) | Metadata+structure valid; streaming SHA-256 and byte lengths of row file and retained map matched receipt v3 for the entry; map/columns parsed from verified bytes; verification epoch/identity current; connections/leases bound through verified-result ownership | Authenticity against coherent rewrite; immutability after verification boundary; live provider authorization; future corruption; semantic calculation correctness | Rows/metadata/export/print per operation table and ownership contract; in-session reuse subject to identity/operation checks; apply residual TOCTOU disclosure |
| **Content invalid** (`content: "invalid"`) | Confirmed mismatch/damage: digest or length mismatch, malformed/damaged map/SQLite structure, missing file/sidecar, failed verified-result identity/connection binding after verification, confirmed read error | Not all invalid states are malicious; some are I/O/environment failures | Refuse affected entry's rows/exports/print/preview; withdraw/clear displayed result; preserve document/edits/destinations/evidence; offer explicit refresh/recovery; never substitute generation or downgrade to legacy |
| **Unverified historical** (`unverified_historical`) | v1/v2 receipt, genuine legacy stable-map cache, session result, or imported/preserved unbound historical result: no v3 content binding exists (or stream was explicitly imported); existing structural/schema checks may be validated | Content identity; origin context binding for legacy; live authorization | Read-only inspection labelled unverified; data/export/print only under explicit acknowledgement/opt-in policy where supported and labelled; unattended processing refuses; confirmed invalidity cannot be overridden; preserved snapshots are labelled historical and read-only |
| **Unsupported** (`unsupported`) | Known-future/newer receipt version/capability/storage/algorithm/type not understood by this build | Nothing about data | Refuse without legacy fallback; message suggests newer build or explicit refresh |
| **Context incompatible** (`context_incompatible`) | Receipt valid but execution-context binding absent/unknown/mismatched for current principal/profile/source/session | No assumption that current user may consume prior result | Refuse automatic rows/export/print; metadata inspection may explain; explicit refresh or labelled historical/share path only |
| **Cancelled** (`cancelled`) | Operation cancelled before completion | No verified state promoted; persist no partial verification/selection | No rows/destination change; clean staging/leases; retry allowed |

**Transitions:** `discovered → metadata-validated → structure-validated →
content-unchecked → (content-verifying → content-verified | content-invalid |
cancelled)`; `content-verified → content-unchecked` on identity change,
selection/receipt change, epoch reset, process restart or explicit re-verify;
`content-verified → content-invalid` when a fresh check/identity binding fails
content verification; any metadata/structure/association failure → refusal
state (`malformed_receipt`/`inconsistent_metadata`/`structural_damage`/
`incomplete_publication`/`unsupported_publication`/`definition_incompatible`/
`context_incompatible`) before any verified label; v1/v2/legacy/session/imported
unbound → `unverified_historical` (never promoted to `content-verified` in
place; a new explicit execution/publication creates a new v3 entry).
`content-invalid` and `unsupported` are terminal for that entry/selection until
explicit refresh/new selection/recovery; identity mismatch never silently
upgrades a state.

**Availability and rowCount semantics before content verification:**

- `present`: receipt/files path existence observation; not a content claim.
- `available`: true only after metadata **and** structure validation for the
  entry (or publication unit policy); content remains `unchecked` until
  verified. `inspect`/`result --summary`/`serve node-result` summary may report
  metadata/structure state honestly; they never report `content: verified`
  unless verification was actually performed for the current epoch.
- `rowCount`: before structure validation, only the receipt's **declared**
  count (labelled declared, not observed) may be reported with metadata status;
  after structure validation the observed SQLite count (must equal map/receipt)
  may be reported with `rowCountSource: "observed"` and `rows: "not-read"`.
- `available: false` (or refused error) when metadata/structure invalid,
  unsupported, context-incompatible, or content invalid; metadata diagnostics
  may still explain the failure without rows.
- Acceptance tests must prove no metadata-only command/response claims content
  verification, and unscanned same-count/corruption mutations are caught only
  at a content-verification boundary—never incorrectly reported as verified.

### 6.2 Shared verified-reader contract

Every consumer (CLI, `serve`, native apps/engine adapters, renderers/exporters)
uses the single engine contract in §3.4 and the validation order in §5.6:

1. Select under the short publication lock: validate receipt metadata/plan,
   resolve requested entry/entries, acquire durable pins, capture immutable
   receipt/entry expectations and publication/definition/parameter/context
   binding, release lock before long hashing.
2. Validate metadata (may be reported independently on metadata surfaces).
3. Validate structure (files/sidecars/lengths/map/SQLite structure/count) and
   report `available`/observed count with `content: unchecked`.
4. Stream content verification over engine-owned verified descriptors/private
   snapshot with bounded buffer/cancellation; verify row and map digests/lengths;
   parse map from verified bytes; check markers/associations; record verified
   epoch bound to publicationId, entry content hashes/lengths, file identity
   snapshot.
5. Acquire connections/enumerators only through the verified-result
   connection factory; map/columns from verified bytes; existing R1.0B
   schema/cell checks; identity/epoch checks before consumption.
6. Revalidate at operation boundaries; fresh full verification for exports/
   reviewed exports/print/full enumeration per policy; reuse in-session record
   only while all ownership/identity/epoch conditions hold. Pins never establish
   content identity; identity checks alone never promote to verified.

### 6.3 Operation matrix

| Operation | Metadata | Structure | Content verification | Rows/output | Notes |
|---|---|---|---|---|---|
| `inspect` (CLI/serve metadata) | Yes | Yes for available/observed rowCount | No by default; reports `content: unchecked` | No row bytes | If an in-session verified epoch already exists and is current, may report verified; otherwise never claims it. Unavailable/invalid metadata surfaces report reason; metadata-only output never implies content verified |
| `result --summary` / `serve` summary | Yes | Yes | No by default (`content: unchecked`/`not-checked`) | No row bytes | Same labels; `rows: not-read`; declared vs observed count as §6.1 |
| `result` first/limited/random-access page | Yes | Yes | Whole entry verified before first row output (or current in-session verified epoch with identity check); fresh process pays full verification | Rows through verified ownership contract | No output on verification failure/cancel; residual same-inode post-boundary TOCTOU disclosed |
| Full enumeration / all rows | Yes | Yes | Fresh whole-entry verification at operation start | Streaming/complete output per §6.5 | Staging/destination policy |
| Cached CSV/JSON/NDJSON/text/table etc. exports | Yes | Yes | Fresh whole-entry verification at export start (do not rely on earlier session verification; C6-03b post-pin mutation) | Destination from verified entry; per-channel delivery §6.5 | File destinations staged/atomic; stdout streaming caveats |
| HTML/PDF/json-report rendered exports/print/render | Yes | Yes | Fresh whole-entry verification before rendering; renderer consumes verified rows via shared contract | Staged destination/file | Derived layout v2 never authorizes unverified rows; print spool limits per §6.5 |
| Native viewing/open/selection | Yes | Yes | Whole entry verified before first page presented; cancellable; UI remains usable | Pages after verification; in-session navigation reuses current epoch with identity check | On failure withdraw/clear display and offer recovery; no known-invalid rows shown as trusted |
| Native print | Yes | Yes | Fresh verification before print job/render begins | Print output | Cannot retract physical pages already emitted; UI-095 direct-print spool limit remains; failure before job avoids output |
| `serve` node-result summary | Yes | Yes | No by default | No rows | Provenance/verification labels honest; `content: unchecked` |
| `serve` node-result rows/paged | Yes | Yes | First row request verifies; subsequent pages reuse same session epoch with identity check; full-row/export request fresh verification | Complete buffered response or staged response per §6.5 | Structured errors on failure; never success with invalid data; reviewed export verifies requested entries |
| `serve` reviewed generation export | Yes | Yes | Fresh whole-entry verification under reviewed manifest/pins for every exported entry | Destination/stream policy | No substitution; post-pin same-count mutation detected |
| CLI `--generation` / reviewed generation | Yes | Yes | Fresh whole-entry verification of requested retained generation if in verified manifest/receipt | Rows/export | Refusal when not retained; no fallback |
| Composed root/node selection | Yes | Yes | Requested entry verified; node entries verified when selected (or whole-publication verification policy per owner decision) | Requested entries | Whole receipt metadata/relationship/completeness always validated; root consumption does not read node files unless policy requires |
| Legacy/v1/v2/session/historical | Existing structural checks where supported | Existing structure only | No content binding (`unverified_historical`) | Labelled read-only inspection; data/export/print explicit opt-in policy; unattended refuses | Never promoted to verified; confirmed invalidity non-overridable |

### 6.4 Composition, root/node ownership and publication-unit policy

Receipt v3 metadata/associations validate the **whole publication unit**:
root always present; node identifiers exactly match the document execution
definition's required node plan; node entries carry matching `queryIdentifier`
and unique generations/files; all retained maps present markers matching the
same `publicationId`/entry/generation/queryIdentifier; columns/row counts match
maps and SQLite structure. **Content verification** is per entry by default:
selecting/reading the root verifies the root entry (and any entries it actually
consumes through the renderer/export source); selecting a node verifies that
node; reviewed-generation export verifies every entry it exports; a composed
layout/renderer that consumes root and node entries binds layout identity to
all consumed entries (§9.1) and verifies them. A damaged unrelated node does
not make a healthy root's bytes unverified, but whole-publication metadata/
completeness failures refuse the publication unit; alternative fail-closed
whole-publication content verification is compatible with the schema and can be
chosen as stricter owner policy. Node invalidation semantics remain DESIGN-014
scope.

### 6.5 Streaming delivery, destinations and partial-output guarantees

**Current behavior at `bef96a590` (source inspection):**

- `MADCLIDeliverContent` (`CLI/Source/Commands/MADCLIReportCommands.m`
  around 1832–1935): stdout `json` uses `MADCLIWriteContentAtomicallyToStdout`
  (`CLI/Source/Output/MADCLIRowOutput.m` around 401–455), spooling to a
  temporary file and copying only after complete success; other stdout formats
  (CSV, NDJSON, text/table etc.) invoke the content writer directly on stdout
  and may emit rows incrementally.
- `--out` destinations for all formats stage to a sibling
  `.mad-export-<uuid>-<pid>-<startToken>.part` and atomically replace the
  destination only after complete success.
- Result command JSON output uses the atomic stdout helper; other stdout
  formats may stream; native exporters/renderers use staging and destination
  replacement on success.
- `serve node-result` (`MADCLIServe.m` around 2365–2490) builds the rows array
  in memory and writes a complete JSON response after computation; a failure
  while loading/reading returns a structured error rather than a partial success
  body. Large result memory cost remains a serve consideration outside this
  design.
- Native printing cannot withdraw pages already sent to the print subsystem;
  UIKit direct-print spool limitations (UI-095) remain.

**Proposed delivery guarantees (per channel):**

| Output channel | Initial verification rule | Failure/cancellation guarantee | Bytes already delivered / destination | Notes |
|---|---|---|---|---|
| Metadata-only output (`inspect`/summary/node-result summary) | Metadata/structure as reported; no row content | Refuses/explains; never implies content verified | No row bytes | `content: unchecked` unless verified epoch current |
| File destination (`--out`, native file export/render/PDF/HTML/CSV/etc.) | Full required content verification completes **before** first row/render work and before destination modification | Any verification/structure/binding/read/decode/cancel failure aborts; remove staging; destination sentinel/previous file unchanged; no partial destination | Atomic sibling staging + final validation + atomic replace after complete success | Existing `.mad-export-*.part` staging/atomic replacement preserved; final identity/epoch check before replace where policy requires |
| Stdout JSON (existing contract) | Verify before generation; helper spools complete output | On failure/cancel nothing copied to stdout by helper; exit nonzero | Existing atomic-stdout spooling; cannot retract bytes written after helper starts copying if process killed mid-copy | Preserve existing CLI JSON contract/exit codes |
| Stdout CSV/NDJSON/text/table/TTY streaming | **No byte of data output before initial full content verification completes**; metadata/structure/content failure or cancel during verification yields zero data bytes and nonzero exit | Late failure during enumeration (SQLite read/decode error, identity change detected at boundary, cancellation after emission started) aborts with error and nonzero exit, but **bytes already written cannot be withdrawn**; consumers must treat nonzero exit as failure/incomplete and not trust partial output; no success terminator is invented for old formats | Partial stream possible only after initial verification passed and emission began; document explicitly; optional **staged output mode** (flag/capability) spools complete output then emits after success, reducing late-failure partial bytes except external interruption during final copy | Machine contract tests characterize partial output and exit status; existing formats/contracts remain; JSON atomic helper is precedent |
| Served responses (HTTP/stdio JSON) | Verify required entries before constructing/sending response; node-result keeps complete-response buffering/staging | Complete buffered response yields structured error status/message on failure, no partial success body; if future streaming/chunked large responses are introduced, they must emit an explicit versioned completion/failure protocol and cannot retract bytes; clients must not treat truncated/failed stream as success | Current complete JSON response written after computation; large streaming is future design requiring protocol change | Reviewed generation export follows file/stream rules above; session errors remain structured and keep server operational |
| Terminal human output and printing | Verify before first output/print job | Before output: no bytes/pages; mid-render/print/platform failure: already emitted terminal lines or physical pages cannot be recalled; show error/abort print job where platform supports; clear partial PDF/preview files per D1; UI-095 limitation remains | Printing not atomic; document in UI/help | Never claim delivered pages/bytes can be withdrawn; recover by explicit refresh/re-export |

**Rules that apply everywhere:** initial integrity verification completes
before any data output or destination change; file destinations are atomic;
late stream failures are reported accurately through exit status/structured
error and never disguised as success; no automatic refresh/reconnect/
substitution on failure; cancellation cleans staging/leases and preserves the
destination. Additive machine options (e.g., staged stdout) are proposals
pending owner approval; existing CLI JSON atomic behavior and exit codes
(`E_GENERATION` 4 for receipt/content/structural integrity, `E_OUTPUT` 5 for
row decode/read, existing cancellation behavior) are preserved unless the owner
approves extensions.

### 6.6 Concurrency, cancellation, interruption, offline and residual TOCTOU

- Concurrent publication writes new UUID files and atomically replaces the
  receipt; selected/pinned generations remain valid while pinned; prune honors
  pins/leases; a reader that has not selected re-reads the current receipt under
  lock.
- Replacement/identity change after verification: identity/epoch checks at
  operation boundaries refuse or re-verify; descriptor/snapshot connections
  cannot switch to replacement bytes; never silently use the new content under
  the old verification.
- Post-pin in-place mutation: fresh verification at export/reviewed export/
  print/full-read boundaries; ordinary page navigation may reuse epoch (no
  per-page full rehash); documented residual same-inode post-boundary window
  (§3.5) unless verified private snapshot/stronger platform control used.
  Deterministic hooks test boundaries; no row returned after a failed check.
- Cancellation: verification polls cancellation between bounded reads (1 MiB
  chunk); stops without touching files even when holding no lock; discards
  partial state; cleans staging; preserves destination/previous generation.
  Cancellation after receipt commit handled per §4.4.  An export operation's
  thread-local `MADReportExportCancellation` token (R1.0D3D correction,
  `517b7ffcd`) also cancels a verified-result observation between bounded
  reads without invalidating the handle or previously verified entries;
  unrelated operations and retries remain usable.  Repeated fresh hashes on an
  already-open descriptor/private snapshot also poll the operation token
  (`baa894b58`): operation-only cancellation stops between bounded chunks
  without invalidating the handle, marking the entry, or changing the prior
  valid observation/epoch; only the open-time callback keeps its invalidating
  semantics.  The handle's open-time cancellation callback keeps its existing
  invalidating semantics.
- Process interruption: verification is read-only and leaves existing
  pin/lease/staging rules; crashed candidate cleanup via leases; committed
  receipt authority reconciled on restart.
- Offline: local reads only; no provider/credential lookup/refresh/repair;
  context compatibility uses stored local binding, never live permission query
  (§2.5); failure offers explicit refresh guidance.
- Repeated reads: reuse only under §3.4/§6.2 conditions; never share verified
  state across processes without re-verification; identity-only check triggers
  re-verification/refusal, never promotion.

---

## 7. Saving, editing and promoting results

### 7.1 Current restamp behavior and source findings

At `bef96a590`, `MADocument` calls
`-[MADDocumentExecution restampReceiptAfterSaveFromDigest:toDigest:error:]`
(`MAD/Source/MADocument.m` around 1255–1280; implementation
`MAD/Source/MADDocumentExecution.m` around 1266–1355) only when:
`resultVerified` is true, `queryChangeRevision == resultQueryChangeRevision`,
and the `.mad` bytes digest changed on same-path save. The method, under the
publication lock, checks the receipt generation equals the current result
identifier and its `definitionSha256` equals the pre-save digest, replaces
`definitionSha256` with the new document bytes digest, atomically writes the
receipt, re-validates via `MADPublicationReadReceiptWithParameters` (restoring
the previous bytes on validation failure), and updates the in-memory manifest.
It does **not** change `publishedAt`. Save As rebinds document URL/cache
namespace, clears verification/session cache, and does not restamp. Serve
preview promotion stages the session result as a new publication with a new
`publishedAt`; headless authoring does not restamp.

**Findings:**

- For classic documents, `_queryChangeRevision` advances when entities with
  prefix `RptqQuery`/`RptqDatabase` (and selected relationships) change
  (`RptqStoreContext.m`); presentation-only edits excluded from
  `MADStoreRelationshipChangeAffectsQueryResults` do not advance it, so
  same-path presentation saves can preserve data and restamp the receipt.
  `MADPublicationRowSemanticsFingerprint` (`MAD-ROW-SEMANTICS-V2`) and
  `MADocumentRowSemanticsSnapshot` cover query/database/tables/links/
  predicates/groups/sort/parameters but do not include every potentially
  execution-affecting element (for example selected output-field list in the
  fingerprint, MADQL program definition, or relative source resolution); they
  are used in refresh validation/snapshots. `RptqMADQL*` tables are written
  directly by `MADQLDocumentPersistence.m` and do not match the
  `RptqQuery`/`RptqDatabase` prefix predicate, so whether every MADQL
  definition edit advances the `queryChangeRevision` path used by restamp was
  not established. **BUG-084 (Investigate)** records this gap; no confirmed
  silent-wrong-result reproduction was performed in this documentation-only
  review.
- Even where classic restamp is safe today, mutating a committed receipt's
  definition binding in place conflates saved revision with execution
  provenance and cannot express presentation-only reuse, preview promotion
  provenance, or future field semantics. V3 must not restamp.
- Preview promotion currently assigns publication time as `publishedAt` and
  preserves the generation UUID; it does not record an explicit original
  execution time/ID, so promoted data can appear as fresh as the promotion
  unless execution provenance is captured earlier.

### 7.2 Change classification: when may existing result data remain valid?

The classification depends on **where** a feature is evaluated/stored. When
the layer or equivalence cannot be established from the approved execution-
definition contract, the conservative default is **execution-affecting**
(refresh/new execution required). No full semantic query canonicalization or
SQL equivalence prover is in scope.

| Change | Layer / execution effect | May existing materialized data remain valid? | Derived layout/render | Required behavior |
|---|---|---|---|---|
| Logo/image asset, move/resize element, pagination, paper/margins, fonts, colors, text labels, section geometry | Layout/presentation definition; not query output | **Yes** (presentation-only) when it does not alter data-bound calculations | Layout identity changes; rebuild/re-render from verified rows | No data refresh/restamp; keep original execution provenance/freshness; current document `executionDefinition` digest unchanged; display "layout edited since execution" if document revision differs |
| Numeric/date/currency display format, decimal display rounding, locale formatting | Presentation/formatting over stored values | **Yes** for materialized values; stored exact values/formats contract unchanged | Render output recomputed; layout identity may include formatter options | Never change/claim stored values; no data refresh; formatting policy remains separate from content identity |
| Layout-level formula/calculated label evaluated during rendering from existing fields (if such layer exists and is proven presentation-only) | Presentation calculation; does not change query projection/materialization | **Yes only if** evaluation layer/equivalence is proven not to affect query output; otherwise **No** (conservative) | Derived layout/render invalidated/recomputed | Propose `executionDefinition` contract rules per layer; until formula layer semantics approved (DESIGN-004), conservative execution-affecting treatment and tests |
| Query-level formula/calculated column/filter/join/aggregation/distinct/limit/projection/selected output fields | Query execution definition; changes SQL/materialized rows | **No** | All derived outputs invalid | Refresh/new execution/new generation; never restamp old rows |
| Grouping/sorting at query/SQL layer (`GROUP BY`, query ORDER BY, query grouping affecting materialization/order/aggregates) | Execution-affecting | **No** | Invalidated | Refresh |
| Grouping/sorting performed only at render/layout presentation layer over unchanged result rows (if proven presentation-only) | Presentation; materialized row set unchanged (rendering order/sections change) | **Maybe/Yes only if** layer is proven render-time and element/formatter dependencies do not alter query; query-level grouping is not this case | Derived layout identity/options change; rebuild from verified rows | Conservative policy treats unproven layer as execution-affecting; no semantic query canonicalization project |
| Parameter declarations, types, defaults, scopes, names contract | Execution-affecting definition and receipt declaration digest | **No** (definition/binding changes) | Invalidated | New execution/publication; declaration changes never relabel old rows |
| Parameter runtime values selected by user | Execution inputs | **No for old rows under new values**; old result remains valid only for its recorded values | Context/result label shows parameter context | Change inputs → explicit refresh/new execution; never silently display old result under new inputs; same values may reuse verified entry only within context/policy |
| Data-source endpoint/driver/host/port/database/instance/credential binding/session overrides/trust policy changes | Execution context/definition; authorization/source resolution changes | **No** for automatic reuse; explicit historical read only if labelled | Layout can render verified historical rows only if content verified under policy; context mismatch otherwise refused | New execution/context; password-only change for same principal may keep context binding compatible; source config changes digest/context |
| Effective database identity changes (same endpoint now reaches a different database/server; relative SQLite file replaced/relocated; database snapshot swapped) | Effective execution source/context differs even if document bytes unchanged | **No** for assuming same data; offline cannot detect later source changes; local context binds effective source at execution | N/A | Explicit refresh/new execution; offline result remains historical provenance, not claim of current source state; no silent reconnect |
| Relative SQLite source location/document move changes resolved source path or resolves to different file | Execution-affecting resolution/context | **No** (or requires explicit context-compatible reuse policy if same resolved file/context proven) | N/A | Resolve relative paths into definition/context binding; move requires explicit refresh/context check; no implicit path transfer |
| Composition relationships, query links, attached sources, node membership/dependencies | Execution-affecting definition/plan | **No** | Node/root layouts invalidated per consumed entries | Refresh/new publication; node completeness plan changes validated |
| Document path/Save As/authoring UI/window state | Not execution-affecting by itself; storage namespace changes | Existing rows remain valid for original execution definition/context; Save As does **not** implicitly transfer them to new namespace/context | Layout caches namespace-scoped | New namespace has no current published result unless explicit share/refresh; old result stays associated with original namespace/provenance; no receipt restamp |

### 7.3 Proposed v3 policy (immutable receipts, no restamp, promotion)

1. **Committed v3 receipts are immutable.** No save/edit/promotion path mutates
   `documentRevisionSha256`, `executionDefinition`, `publishedAt`, `executedAt`,
   `publicationId`, content digests or markers in place. The v1/v2 restamp path
   must never operate on v3 receipts; its future retention/restriction for
   legacy v1/v2 is part of implementing §10 (BUG-084 investigation first).
2. **Compatibility uses execution-definition identity, not whole-file
   revision.** A v3 result remains usable/current when current document's
   canonical `executionDefinition` digest (and parameter declarations/values,
   context) matches the receipt under the approved scheme, even if the saved
   `.mad` revision changed for presentation-only reasons. UI/machine metadata
   reports original `documentRevisionSha256`, `executedAt`, and a non-blocking
   provenance note when current revision differs; freshness remains
   `executedAt`, never save time.
3. **Execution-affecting change requires a new execution/publication.** If
   `executionDefinition` differs, scheme/version unsupported or equivalence
   unproven, refuse as `definition_incompatible`/stale; preserved old generation
   remains evidence/historical, never relabelled as current; explicit refresh
   creates a new execution ID/`executedAt`, generation(s), publication ID and
   receipt.
4. **Presentation-only change reuses verified rows without restamping.** The
   current document supplies new presentation/layout; render/export uses
   verified rows from the unchanged execution definition and current layout
   identity v2 (which binds consumed entries/content identity); derived caches
   rebuild; receipt stays as originally committed.
5. **Save As / move.** Save As creates/binds a new document namespace without
   copying/re-publishing old cache entries or clearing provenance silently;
   the new namespace has no current verified result unless the user explicitly
   refreshes or an approved explicit share/import path is added. Same-path save
   preserves receipt and provenance; opening/saving never refreshes.
6. **Preview promotion.** Promoting a working/session preview to a managed v3
   publication creates a new publication ID and commit-attempt `publishedAt` timestamp; it
   preserves the recorded `execution.id`, `executedAt`, execution-definition/
   parameter/context provenance from when the preview executed. Execution
   provenance must be captured when the session result is produced. If a
   session/legacy preview lacks recorded provenance, v3 promotion refuses or
   requires explicit refresh rather than fabricating `executedAt` or claiming
   newness. Promotion stages finalized rows/maps/markers for the new
   publication, verifies content, and follows §4 commit semantics. Headless
   authoring/publish uses the same contract; it never promotes via metadata
   restamp.
7. **No full semantic canonicalization project.** The execution-definition
   contract is a conservative, versioned projection with explicit included/
   excluded fields and tests; unproven equivalence defaults to changed. If a
   future optimization proves more changes presentation-only, it publishes a
   new digest scheme version/capability with tests rather than silently changing
   meaning.

### 7.4 Save/edit/promotion acceptance cases

- Presentation-only save (logo/move/pagination/display format proven
  presentation-only) changes `documentRevisionSha256` but not
  `executionDefinition`: existing verified result remains usable without
  restamp; `executedAt`/`publishedAt` unchanged; layout rebuilt; provenance
  notice shown; receipt bytes unchanged.
- Execution-affecting edit (filter/projection/group/sort at query layer/
  formula at query layer/parameter declaration/source endpoint/composition
  link): result incompatible; no restamp; explicit refresh new IDs/time;
  old result preserved/labelled.
- Parameter value change for display/export: never relabels old result; new
  execution required; mismatch refusal preserves destination.
- Save As: no implicit result/context transfer; new namespace refresh required;
  original publication untouched.
- Preview promotion: new publication ID/time, preserved execution ID/time/
  definition/context; missing provenance refuses/fresh required; content/map
  markers verified; no fake new `executedAt`.
- Restamp method called on v3 receipt path is refused/not reachable; v1/v2
  legacy behavior documented/investigated under BUG-084.

### 7.5 R1.0D3C internal implementation progress (2026-12-29)

Merged in PR #155 at `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2` (base PR #154
merge `d6867762b`; tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`):
the shared engine implements
`MAD-EXECUTION-DEFINITION-V1` in
`MAD/Source/MADExecutionDefinition.{h,m}` for classic single-query/composed
graphs and MADQL stored programs, with deterministic canonical binary encoding,
fixed independent vectors and Apple/Linux/Windows tests. Its documented
included fields cover execution-affecting query graph/tables/fields/output
projections/links/filters/groups/sort/parameters, the stable owning database
identifier for each classic/composed query (so rebinding a reachable leaf to
another stored database cannot keep one identity), stored source configuration
and classic row-limit policy; presentation-only layout geometry, styling, static
display text/formatting, paper/page settings, naming/metadata and recovery/UI
state are excluded (classic layout field references enter only through the
compiler's active-field projection). Ambiguous/unprovable definitions refuse as
unavailable evidence rather than matching.

`MAD-EXECUTION-SOURCE-CONTEXT-V1` observes effective source resolution through
the existing SQLite relative resolver and MADQL descriptors; per-source
canonical descriptors are exposed so a trusted internal caller can derive
opaque keyed source identities. Compatibility decisions reuse existing receipt
categories and warnings (`definition_incompatible`, `context_incompatible`,
`inconsistent_metadata`, unavailable evidence and
`presentation_only_revision_difference`). `MADExecutionProvenance` captures
immutable execution facts and `MADExecutionPreviewPromotionCreate` produces a
new-publication plan preserving original execution ID/time, refusing missing or
incomplete provenance, incoherent source key/ordered driver or declaration
facts (including a missing required parameter fingerprint), an active session
source override whose effective endpoint the stored snapshot cannot establish,
invalid identity/order and changed definition/source without a writer or
fabricated `executedAt`. Direct source-context comparison reports an active
session override as unavailable evidence
(`session_source_override_evidence_unavailable`) rather than a match.

The UIKit `MADocument` same-path save path now captures/compares the definition
digest and validates the complete candidate legacy receipt before restamp;
non-string `generation`/`definitionSha256` JSON values are validated before
comparison or mutation (a present null or number refuses cleanly instead of
raising through the save path), and v3/unknown/malformed receipts are refused
before any write/replacement. The
test-only compiled harness derives engine definition/source facts and trusted
synthetic source/context tokens; committed v3 receipts survive presentation-only
same-path writes unchanged and fresh trusted selection reuses them with the
revision-difference warning, while changed definition/parameter/context/source
or omitted required nodes refuse without output/provider contact. Internal v3
result/export age checks use `executedAt`; `publishedAt` remains the actual
publication time, and ordinary v1/v2 age behavior remains publication-time
based. `BUG-084` was reproduced through the real save API; the classic
stale-restamp and unsupported-receipt write defects were fixed in PR #155
(merged at `02ac9a19b`), while the entry remains open pending remaining MADQL
same-path authoring reachability. `BUG-087` and `BUG-088` (owning-database
identity and coherent preview evidence/session override refusal) were corrected
and merged with PR #155 and archived in `BUGS_FIXED.md`. No persistent format,
public response field, v3 writer/public activation or native UI is changed;
owner decisions in §11 remain pending.

### 7.6 R1.0D3D internal implementation progress (2026-12-29)

On branch `feat/r10d3d-native-selection-export` (base merged PR #155
`02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`; review-ready; not merged), the
shared verified-result delivery binding/observation/consumption class extracted
from the CLI (`MAD/Source/MADVerifiedResultDelivery.{h,m}`) is reused by the
macOS AppKit document/Viewer export path through a test-only provider. The
selected documented query/node, publication, generation, effective parameters,
document fingerprint and context remain bound through fresh whole-entry
verification and the final staged destination replacement; data exporters
consume the engine-owned verified export source and preserve schema/order/
scale, while rendered formats refuse without fallback. Ordinary macOS
`exportToURL` now forwards the selected query (refusing non-root selections for
root-only exporters) and ordinary node-scoped export preserves declared schema
scale (`MADReportExportSource`); `BUG-091` and `BUG-092` record those defects.
The UIKit `MADocument` export-eligibility path and
`MADViewerController+PrintingAndExport` handoff were exercised with a test spy
to refuse unsupported/corrupt publications before PDF sharing or print; no iOS
CSV UI is added. Windows continues to use the existing `serve` reviewed-
generation guard verified with the native engine; WPF and the public protocol
are unchanged. Public receipt v3 consumption/writing, v3 writer activation,
native verification presentation/recovery, derived layout identity and
historical snapshots remain inactive; `BUG-073`/`BUG-079`/`BUG-080` remain
open and `BUG-089`/`BUG-090` were fixed on this branch (`1e940f149` separates
the row-semantics fingerprint from the captured definition digest so UX.3
incomplete-layout previews and D3C verified/restamp checks both hold;
`63d6ddbc3` declares explicit fixture driver metadata, with missing metadata
still refusing `driver_identifier_unavailable`). `BUG-093` records the
pre-existing actual-resolver SQLite fallback for missing driverID. Synthetic
v3 publications/evidence remain test-only; the shipping applications and
`mad` still refuse v3.

**PR #156 correction (2026-12-29, code/test commits `517b7ffcd`,
`fe239b5ac`, `4dd9f1833`; shared/Apple suites tested at `fe239b5ac`, native
macOS smoke rerun after `4dd9f1833`, which reuses the validated document digest
and localizes the source-context refusals):** the reviewed identity is now
captured at save-panel open by shared production capture code
(`MADMacReviewedExport`): document/owner lifetime, namespace, query, actual
ordinary or verified selection kind, result/publication/generation, effective
parameters, store/source context and paper guards.  Agreement is required at
acceptance, on return from async verification and immediately before
replacement; acceptance never resolves a provider and never infers review from
nil ordinary results (`BUG-094`).  Session-source compatibility is rechecked
for existing deliveries at bind, use and commit using
`MADExecutionCompatibility evaluateCapturedSourceContext:currentSourceContext:`
so a session connection override installed after binding refuses with
`session_source_override_evidence_unavailable` without ordinary fallback
(`BUG-095`).  Export timing pushes the Viewer's operation-scoped
`MADReportExportCancellation` around background fresh verification so
cancellation stops the bounded scan without invalidating the handle/entry;
detached, cancelled or superseded completions do not write (`BUG-096`).
Per-operation export cleanup closes only its source connections/fallback table
in `@finally`; the engine delivery, handle, pins, leases and snapshot remain
owned by the document until close or retirement.  Native verification stays
off the main thread; the existing exporter/writer streaming, final
revalidation and atomic replacement remain on the main thread (measured on a
3,500-row fixture: background verify 0.53–0.60 ms, main-thread export phase
85.8–135.0 ms, cancellation latency 1.4–2.5 ms; see correction evidence).

**PR #156 second review correction (2026-12-29, code/test commit `baa894b58`):**
verified review selection is now an explicit, engine-metadata-backed operation
(`MADMacDocument -selectVerifiedResultForReviewForQuery:owner:publicationId:generation:error:`),
which resolves the delivery, validates the requested publication/generation
entry via `metadataViewForQueryIdentifier:error:`, and binds live owner, query,
delivery/handle, provider, publication and generation; attaching a provider,
resolving a delivery or requesting export never establishes selection.
Capture, readiness, display freshness, the document helper, Viewer direct
export and legacy verification use one authoritative selection decision: an
explicit verified selection when present, otherwise an ordinary result only
when no verified delivery is provisioned; a provisioned verified result with no
selection refuses `reviewed_selection_missing` with no ordinary fallback and no
B write (`BUG-094`).  Warm repeated row hashing threads operation cancellation
through `revalidateEntryStateLocked` and skips structural/epoch recording for
operation-only cancellation, preserving prior valid observations and unrelated
entries while the open-time callback remains invalidating (`BUG-096`); a
test-only follow-up (`8f2ffca`) additionally verifies absent-destination and
sentinel/staging cleanup for warm cancellation on descriptor and private
snapshot.

### 7.7 R1.0D4 internal writer and publication commit lifecycle (2026-12-31)

On branch `feat/r10d4-receipt-v3-writer` (base merged master
`82eb191ad0b2633e9c34e00c13e7c53f229c8264`, which includes PR #163;
implementation commit `8dca369d4ba121089cc676edb6d08c8a476bc591`; test-only
harness portability/determinism fixes `0cdd60777` and `5d499d6ac`; Windows
local source path canonicalization and Windows writer sharing/peak-RSS fixes
`b0e9c7f9ea888eb21d392fb624e492c6e1187170` and
`a18a8dcf9b04e4301f31cd4f5e4b2c83318a66a4`; test-only export serve stderr
fix `ee6ba2f85`; review-ready, not merged), the internal receipt-v3 writer and publication commit lifecycle are
implemented under the owner's approval of DESIGN-014 §11 items 1, 4 and 7
only. No persistent wire/storage schema, public response field, native UI
workflow or production activation is changed.

- **Writer and capture.** `MAD/Source/MADReceiptV3Writer.{h,m}` and
  `MADReceiptV3WriterInternal.h` implement the internal writer.
  `MADDocumentExecution` captures an immutable `MADReceiptV3CapturedExecution`
  when a result is produced (root and required node generations, document URL,
  document revision SHA-256, D3C definition/context/source snapshots, effective
  typed parameter declaration/fingerprint, fresh execution ID and UTC
  `executedAt`); complete evidence is required for published results and
  unavailable/inconsistent evidence refuses before publication. Session
  previews retain the snapshot for save-time promotion.
- **Private staging and outside-lock preparation.** Each staged generation is
  written under a live staging lease; row SQLite connections are closed,
  WAL/journals checkpointed and sidecars refused, row and retained-map files
  are synced, and retained maps carry `madPublication` markers. Preparation
  copies/maps as required, holds owned read-only descriptors and file
  identities, streams exact lengths and SHA-256 digests with bounded buffers
  and cooperative cancellation, and builds/validates the provisional receipt
  template outside the shared publication lock.
- **Commit authority.** Under the short shared publication lock the writer
  revalidates the expected base receipt or absence, ownership/file identities/
  sidecars, lease presence, generation/publication-ID uniqueness, execution
  definition, trusted context/source identities, effective typed parameters,
  document commit validation, required node completeness and candidate bytes;
  it finalizes `publishedAt` and `metadataSha256` immediately before durable
  atomic replacement of `generation.json`. Outcomes distinguish
  `failed_before_commit` (previous publication/absence remains authoritative),
  `unconfirmed_possibly_committed` (new receipt may be visible; inspect/
  recover, never report nothing published) and `committed` (maintenance
  warnings do not roll back). Commit-attempt `publishedAt` is separate from
  execution `executedAt`.
- **Post-commit maintenance and recovery.** Stable compatibility map, format
  marker, telemetry sidecar and pruning are reconciled only after re-reading
  the authoritative receipt and confirming its publication ID and metadata
  digest under the lock; a delayed maintenance pass after a newer publication
  is superseded and never overwrites newer state. `MADReceiptV3WriterInspectCache`
  classifies absent/legacy/valid-v3/invalid-modern state without modifying
  files or contacting sources; `MADReceiptV3WriterRecoverCache` refuses invalid
  modern state without modification, never rolls back a confirmed receipt,
  removes only dead owned leases/temporaries, and restores auxiliary state
  from the receipt. `MADReceiptV3WriterPromoteCapturedResult` implements §7
  preview promotion: a distinct publication ID/commit time, preserved
  execution ID/`executedAt`/definition/context/parameter facts with target
  cache parameter key re-fingerprinting, no re-execution, explicit refresh when
  provenance is missing, and refusal for Save As (different path).
- **Test-only boundary and production isolation.** Configurations and trusted
  synthetic identity fixtures are attached only by the test-only compiled
  `mad-verified-delivery-harness` provider (`MADCLIAttachReceiptV3WriterConfiguration`
  bridges the optional provider at document open/create/Save As and promotion);
  shipping `mad` passes no provider, keeps writing/reading v1/v2 receipts,
  refuses v3 without fallback and exposes no option, environment variable,
  preference or runtime switch. Test configurations also make v3 generation
  tokens canonical lowercase RFC 4122 v4 identifiers via platform secure random
  bytes (GNUstep `NSUUID` is not RFC 4122 v4).
- **Branch defect corrections.** `BUG-104`: `MADDocumentStoreVolumeIsCaseInsensitive`
  now probes stable directory components before falling back to file-component
  probing, resolving the R1.0B host-mount preview-promotion discrepancy where a
  stale alternate-case dentry after same-path atomic replacement changed the
  cache namespace hash; independent case-insensitive/case-sensitive controls
  confirm folding and namespace stability. `BUG-105`: GNUstep JSON integral
  numbers decoded as floating `NSNumber` values were rejected by publication
  marker parsing and v3 receipt classification; exact integral representations
  are now accepted for marker/receipt routing while strict canonical receipt
  parsing still validates integer syntax and bytes. `BUG-106`: equivalent
  Windows local SQLite path spellings (forward versus backslash separators and
  drive-letter case) produced different D3C source-context digests and opaque
  source identities; canonical local-path normalization in
  `MADExecutionDefinition` now yields one identity. Test-only harness updates
  replace POSIX-only `usleep` with portable `NSThread` sleeping, route spawned
  writer output through files with UTF-8 test streams, use a monotonic
  cancellation clock and an `NSFileHandle` candidate mutation that records
  applied status so Windows pipe buffers, console encodings and GNUstep's
  coarse uptime cannot deadlock or skip interlocks; retained Windows staging
  descriptors use explicit `_SH_DENYNO` sharing and the harness reports
  Windows peak working-set memory via `K32GetProcessMemoryInfo`.
- **Acceptance evidence.** Independent acceptance tests in
  `CLI/Tests/run-result-integrity-r10d4-tests.py` compute canonical receipt
  bytes, metadata digests, parameter declaration/value HMACs, map/row
  integrity, mutations, failure boundaries and timing expectations in Python.
  On macOS and Linux host-mount, sections `N R M P C F S` pass 100/0 (the
  unchanged base binary fails the `N` namespace-stability control); Linux
  container-local case-sensitive storage passes `N` 4/0 and R1.0B 457/0;
  Linux host-mount R1.0B 457/0, R1.0A 535/0, D3B 205/0, D3C 141/0 and export
  eligibility 254/0; Linux ASan/UBSan (`mad-linux:asan`,
  `ASAN_OPTIONS=detect_leaks=0:halt_on_error=1`) sections NRMCFSP pass 100/0
  with no sanitizer findings. Shared `MADReceiptV3Tests` writer configuration/
  inspection/recovery coverage passes on Linux (17 tests, 4,063 checks),
  native macOS `MADTests` passes 1,030 tests/0 failures, iOS Simulator
  `MADTests` passes 1,100 tests/0 failures and the native macOS app smoke test
  reports 80 PASS/0 FAIL. The clean Linux full gate (`./Linux/build.sh` from
  head `1fc224157`) passes 138/138 ctest tests with 0 failures (9 existing
  documented NEED skips). On Windows (clean source content of `a18a8dcf9` for
  engine/native and final harness `5d499d6ac`), the engine/native build reports
  `BUILD OK` for 138 executables with 0 failures (137 MADTEST suites, 1,734
  tests, 0 failed, 56 existing skips, 13 existing needs); the independent
  R1.0D4 suite passes 99/0 with the documented `fcntl` lock-timeout skip and
  small scaling passes 5/0 (3,000 rows, 52,142,080-byte row file, 0.934 s
  preparation, 35.3 ms lock hold, 49,184 KiB peak RSS, cancellation
  preparation 0.149 s; 40-logical-CPU Windows workstation). Windows CLI/serve
  regressions pass in a normal-ACL workspace: R1.0A 535/0/0, R1.0B 457/0,
  D3B 205/0/0, D3C 141/0/0 and export eligibility 254/0; Windows .NET suites
  pass (`Mad.Client.Tests` 43/0, `Mad.Designer.Windows.Tests` 408/0). The
  default Python 3.13 temp workspace creates an `OWNER RIGHTS` owner-only DACL
  that `MADWinSidIsAllowed` currently refuses for rendered-layout scratch
  caches (`BUG-107`, confirmed open; proposed ACL allow-list relaxation was
  not applied without owner security approval), causing rendered-format
  failures in the default-workspace R1.0B/export runs; the test-only export
  serve helper also had an undrained Windows stderr pipe deadlock fixed in
  `ee6ba2f85`. Full multi-GB scaling on Apple M4
  (10-core, 16 GiB, macOS 26.7.5) with 135,000 rows and 2,350,178,304-byte row
  files measured preparation 1.219–1.259 s, lock wait 0.32 ms, lock hold
  1.92–2.03 ms and peak RSS 37,248–37,280 KiB across two runs; a paused
  outside-lock hash allowed an independent verified read in 0.069–0.076 s
  while the writer stayed alive, and cancellation during preparation stopped
  at 0.176–0.209 s with cleanup (single large fixture per run, two
  repetitions, local SSD; not a broad benchmark campaign). Linux host-mount
  scaling at 3,000 rows/52,142,080-byte row file (6 vCPU container) also
  passed 5/0 with 1.169 s preparation, 16.6 ms lock hold and 62,200 KiB peak
  RSS (one repetition).
- **PR #164 corrective pass (review commit `ed9171e4a0deb6818eaa18498ee0f659c234b22f`, 2026-12-31; PR #164 open, not merged).** Following the Engineering Director review of PR #164 at `4d64240630ed936f1b9a8d1809deedf096952cb7`, five findings were corrected without changing the approved internal scope or activation boundary:
  * **Recovery revalidation and active leases.** `MADReceiptV3WriterRecoverCache` now reads and parses the authoritative receipt under the publication lock, distinguishes absence from unreadable state, revalidates the root retained map and every receipt-referenced row/map file (regular presence and recorded size) before any dependent mutation, and retries safely (bounded attempts) when a concurrent publication changes the state; it never performs cleanup, stable-map replacement, marker writes or pruning from a stale unlocked view. `MADPublication` tracks active in-process staging leases and protects them from pruning/release; recovery skips active same-process leases. Strict temporary-name parsing matches the real two-hyphenated-UUID stable form and receipt form, removing only dead owners while preserving live and malformed files. Deterministic barriers pause recovery before lock acquisition during initial A and absent states while another process publishes B, prove B root/child data, stable map, marker and idempotence, preserve an active same-process stage lease/files through recovery, and verify live/dead temporary cleanup. Recovery refuses to mutate auxiliary state when referenced data is missing and makes no verified-content claim.
  * **Uncertain commit classification.** Replacement failures are classified from error-aware readback: only confirmed previous bytes or confirmed initial absence are failed-before-commit (with normal cleanup); a visible candidate, unexpected bytes, missing previous receipt, unreadable readback or failed immediate readback are unconfirmed/possibly committed, preserving both generations, the candidate lease/temporary and protections and never reporting success. Deterministic fault injection covers visible replacement followed by failed readback, visible candidate, unexpected readback (restart recovery fails closed as invalid modern without mutation), confirmed prior state, confirmed initial absence and genuine pre-replacement failure for ordinary refresh and preview promotion; the independent Python file oracle checks receipt digests/bytes instead of self-comparison and detects a swapped retained map.
  * **In-memory result consistency.** `MADReceiptV3WriterResult` carries the exact committed manifest captured under the publication lock; `MADDocumentExecution` installs live A with that manifest and identity instead of re-reading `generation.json` after the writer returns (which could observe a competing B). The delayed-maintenance test verifies live A root/nodes, manifest, verified state, commit callbacks and root/node pins after B wins while a cold reader sees B.
  * **Compile-time test-only separation.** `MADReceiptV3Writer.h/.m` and `MADReceiptV3WriterInternal.h`, document-execution/refresh integration and CLI/provider attachment code compile only with `MAD_TEST_HOOKS`; the Xcode writer header is no longer Public. Linux/Windows shipping source inventories exclude the writer (CMake and the Windows build script add it only in explicit test-hooks builds), `Mac/build.sh` builds a separate test-hooks MAD framework in a separate DerivedData path, and the Windows build flushes hook-sensitive objects/harness when switching modes. Shipping binaries/frameworks/headers contain no writer symbols or test header; normal header/link consumers fail on macOS/Linux; shipping CLI/`serve` negative controls refuse v3 without fallback and preserve documents; the positive compiled harness path runs on macOS, Linux and Windows.
  * **Mount-boundary case probing.** `MADDocumentStoreVolumeIsCaseInsensitive` now probes only directory components whose lookup parent is on the target volume device, stops at mount boundaries, and uses the file-component fallback inside that volume. Real privileged Linux fixtures exercising reports directly inside a case-insensitive vfat mount under a case-sensitive parent (aliases converge, atomic same-path namespace identity, exact rows) and directly inside a case-sensitive bind mount under a case-insensitive vfat parent (distinct siblings and atomic identity) pass through the shipping CLI; the host-mount R1.0B fix remains green. The shared `MADExecutionDefinitionTestBody` adds Apple execution-definition path normalization coverage, passing in macOS and iOS Simulator `MADTests`.
  * **Verification.** macOS and Linux acceptance sections `NRMCFSP` pass 124/0 (macOS with one documented mount-fixture skip) and 126/0 (Linux privileged, including six mount-boundary checks and eight production-isolation checks) respectively; clean Linux shipping gate build passes 138/138 ctest (serial); Linux ASan/UBSan `NRMCFS` passes 118/0 with no sanitizer findings; hook unit `MADReceiptV3Tests` passes 17 tests/4,063 checks. Apple `MADTests` pass 1,029 tests/0 failures on macOS and 1,099 tests/0 failures on iOS Simulator (the writer unit test is intentionally absent from shipping test targets because it is compile-gated). Linux host-mount regressions pass R1.0A 535/0/0, R1.0B 457/0, D3B 205/0/0, D3C 141/0/0, export 254/0 and default large scaling 5/0 (135,000 rows, 2,350,178,304-byte row file, 2.970 s preparation, 1.154 ms lock wait, 5.783 ms lock hold, 62,476 KiB peak RSS, 0.220 s concurrent reader; cancelled-run preparationSeconds 0.429 s, process wall 21.54 s); container-local R1.0B 457/0 and small scaling 5/0 pass (52,142,080-byte row file, 0.104 s preparation, 3.33 ms lock hold, 62,472 KiB peak RSS; cancelled-run preparationSeconds 0.026 s, process wall 0.377 s). Windows final-source shipping/native build reports 138 executables/0 failures (137 suites, 1,733 tests, 13 needs, 56 skips, 0 failed); Windows D4 `RMCFS` 111/0 with the documented `fcntl` skip, small scaling 5/0 (52,142,080-byte row file, 0.910 s preparation, 9.40 ms lock wait, 34.70 ms lock hold, 48,572 KiB peak RSS, 0.522 s concurrent reader; cancelled-run preparationSeconds 0.142 s, process wall 1.404 s) and production isolation 7/0 with the Linux-only link-control skip; Windows CLI/serve regressions pass R1.0A 535/0/0, R1.0B 457/0, D3B 205/0/0, D3C 141/0/0 and export 254/0. macOS multi-GB scaling remains within the established envelope on the corrected tree (2,350,178,304-byte row file: final 1.413 s preparation, 0.344 ms lock wait, 3.747 ms lock hold, 37,472 KiB peak RSS, 0.0765 s concurrent reader, cancelled-run preparationSeconds 0.100 s, process wall 14.79 s; preceding corrected-tree run 1.395 s preparation, 2.21 ms lock hold, 37,408 KiB peak RSS, 0.089 s concurrent reader, cancelled-run preparationSeconds 0.222 s). Base-versus-candidate BUG-107 Windows comparison (identical Python 3.13.17 disposable temp fixtures, same user/toolchain, storage permissions untouched) shows both unchanged base `82eb191ad` and candidate fail rendered HTML identically under the `OWNER RIGHTS` temp DACL (exit 5, sentinel preserved) and both succeed identically in the normal inherited-ACL control (exit 0, 15,210 bytes), confirming BUG-107 is pre-existing rather than a regression. `BUG-104` remains the mount/case-probe correction; `BUG-108` records the internal temporary-name cleanup fix found by the new tests.

- **PR #164 staging-lifecycle corrective pass (implementation/tests commit `702cd2c5d1bd053ffffdc19abd59e5b8b7dce110`, 2026-12-31; PR #164 open, not merged).** Following the second Engineering Director review of PR #164 at `b7139a179`, staging ownership was made explicit across refresh, composed refresh and preview promotion. Previously `MADDocumentExecution` registered the refresh root and `MADOperationRefreshComposed` registered each node, while `MADReceiptV3Writer` registered every entry again for both promotion and ordinary publication and released once after maintenance; successful publications never ended the caller registration, leaving one active registration and retained protected generation per entry for the process lifetime, so obsolete generations were protected from pruning indefinitely. `MADPublicationEndStaging` also removed the physical `.mad-stage-*` marker before decrementing the active count, dropping cross-process marker protection while another in-process owner remained. Three in-process refreshes before correction reproduced `activeStageTotal` 1→2→3, retained all generation files and left no stage markers. Ordinary and composed publications now rely on caller-owned staging leases (writer validates them under the commit lock and does not begin/release them for non-promotion entries); preview promotion owns target leases with an explicit per-entry acquired flag and releases after maintenance or failure cleanup; `MADDocumentExecution` releases root and node staged ownership after a confirmed v3 install before `didCommit`; `MADPublicationEndStaging` removes marker/protection only on the final release; and `MADOperationRefreshComposed` preserves node files/leases when the publication reports `MADCLIPublicationRollbackFailed`. Section `L` persistent-process tests (9 checks) cover six successive ordinary and composed publications with baseline return, current+previous retention, pin survival/release then prune without restart, cancellation/failed preparation/failed publication without leaks, ordinary and composed unconfirmed protection through same-process recovery and fresh-process reconciliation, active-writer same-process recovery, nested begin/end marker ordering, three successive preview promotions, and shipping v1/v2 ordinary/composed controls. Linux `MAD_TEST_HOOKS=ON`→`OFF` reconfiguration of the same build directory now removes stale writer header symlinks, harness executable/CMake target files and stale writer objects; a fresh switch check verified hook headers/harness/symbols followed by absent shipping headers/harness/objects and 0 writer symbols/strings. The Windows hook-build cache cleanup now also includes `mad_MADPublication.obj` and `mad_MADReportFormatter.obj` so hook and shipping objects are never mixed after the new test-only staging diagnostics/fault seams. Test-only diagnostics (`MADPublicationActiveStageRegistrationsForTesting`, `MADPublicationProtectedGenerationsForTesting`) and harness `--staging-session` compile only under `MAD_TEST_HOOKS`. Verification at `702cd2c5d`: macOS `NRMCFSPL` 133/0 (1 documented mount-fixture skip), macOS/iOS `MADTests` 1029/0 and 1099/0, Linux clean shipping `ctest` 138/138 serial, Linux privileged `NRMCFSPL` 135/0 (includes real mount fixtures), Linux ASan/UBSan `NRMCFSL` 127/0 with no sanitizer findings, Linux `MADReceiptV3Tests` 17 tests/4,063 checks/0 failed, Linux host-mount shipping regressions R1.0A 535/0/0, R1.0B 457/0, D3B 205/0/0, D3C 141/0/0, export 254/0, Windows final-source shipping/native build 138 executables/0 failures (137 suites, 1,733 tests, 13 needs, 56 skips, 0 failed), Windows D4 `RMCFSL` 120/0 with the documented `fcntl` skip, small scaling 5/0, production isolation `P` 7/0 with the Linux-only link-control skip, Windows CLI/serve regressions R1.0A 535/0/0, R1.0B 457/0, D3B 205/0/0, D3C 141/0/0 and export 254/0, and Windows hook→shipping cache switch-back removing harness/marker and stale hook objects with no writer/diagnostics strings; `BUG-109`/`BUG-110` record the staging-ownership and Linux build-output fixes pending merge.

- **Unchanged activation boundary.** Public receipt-v3 writing/consumption,
  shipping reader coverage, D5 safe rendering/verified bypass, D6
  invalid-result withdrawal, legacy/context policy and remaining owner
  decisions are not activated or decided by this progress. PR evidence and
  the private engineering review record the tested revisions, platform matrix
  and remaining limitations.

---

## 8. Receipt metadata integrity, historical results and compatibility

### 8.1 Metadata integrity classification and association cases

**Correction to first draft:** `publishedAt` is **not** merely informational.
`MADCLICheckResultAge` (`CLI/Source/Commands/MADCLIReportCommands.m` around
3154–3224) reads `MADCLIManifestPublishedAt(manifest)` for `--max-age-seconds`
and reports stale/future-clock errors; serve also tracks publication times for
reviewed state. Corruption or manipulation of the timestamp can change
freshness/staleness decisions and audit displays. In v3:

- `publishedAt` (commit-attempt timestamp of the successfully published
  receipt, finalized under the lock after precondition revalidation immediately
  before the commit rename, §4.2) and `execution.executedAt` (data produced
  time) are both integrity-protected by `metadataSha256` and strict semantic
  validation (UTC validity, `executedAt <= publishedAt`).
- **Freshness semantics proposal:** v3-capable result-age checks use
  `executedAt` as the age of the data; `publishedAt` remains commit/audit time
  and never claims when a later durability operation completed.
  Promotion of an old preview then has a new `publishedAt` but correctly old
  `executedAt`, so it cannot appear newly refreshed. Existing v1/v2 behavior
  remains `publishedAt`-based (`content: not-checked`); the owner should approve
  this split (§11).
- Neither timestamp is allowed to be restamped on save; document revision time
  is not execution/publication time.
- **R1.0D3C internal implementation (branch `feat/r10d3c-result-compatibility`,
  not merged):** internal v3 result/export age checks now consume `executedAt`
  while preserving the actual `publishedAt` in output/inspection/reviewed
  result metadata; missing execution time refuses stale rather than falling
  back to publication time. Ordinary v1/v2 publication-time checks are
  unchanged, and no public wire field or v3 flag was added.

**Receipt-level integrity mechanism (proposed):**

- `metadataSha256` (§5.2) over canonical serialization of all receipt fields
  except itself, domain-separated, using established SHA-256 (existing system/
  portable primitives); no new crypto/key management, no signature, no
  authenticity claim.
- Semantic cross-checks anchor metadata to independent facts: execution
  definition/parameter/context against the current document/context; sources
  against execution definition; node set/query IDs against document plan;
  columns/rowCount/generation/file names against verified maps and SQLite;
  markers inside digest-bound maps against receipt `publicationId`,
  generation, queryIdentifier; timestamps order/format. `metadataSha256` alone
  detects accidental semantically valid metadata edits; cross-checks detect
  coherent-per-field changes whose external binding remains old (e.g.,
  refreshing `metadataSha256` after pointer substitution still fails map
  markers/plan/context checks).
- **Accidental vs coherent replacement:** accidental corruption (bit flips,
  truncation, partial writes, software bug changing one field, valid timestamp
  edit without recomputation, swapped entries without recomputation) is
  detected by schema/canonical digest/checks/associations. A party or coherent
  process that rewrites receipt, maps, data and cross-checked external state
  consistently is outside D3/authenticity; no signing/keys project is
  proposed.

**Prototype cases (private semantic validation experiment; 60/60 passed in
R1.0C revision 2, revalidated 65/65 in R1.0D1 revision 3; see §3.7 and §5.7):**
the following table maps review-requested cases to prototype results:

| Case | Expected / observed outcome | Mechanism |
|---|---|---|
| Ordinary/parameterized/composed/zero-row valid bundles | Accepted; metadata+structure valid, content verified | Full validation chain |
| Swapped complete node entries with identical schemas (entries under keys swapped, `metadataSha256` recomputed) | Rejected `inconsistent_metadata` | `queryIdentifier`/key mismatch and map markers identify generations; schema alone cannot |
| Swapped node entries with `queryIdentifier` also adjusted to new keys, `metadataSha256` recomputed | Rejected `inconsistent_metadata` | Retained map markers still carry original queryIdentifier/entryGeneration |
| Coherent swap of node rows, maps with rewritten markers, receipt entries and metadata digest | Accepted — **disclosed boundary** | Deliberate coherent rewrite is outside accidental integrity; authenticity out of scope (no keys/signing) |
| Missing required node `"13"` | Rejected `incomplete_publication` | Node completeness against execution plan |
| Extra node not in plan | Rejected `inconsistent_metadata` | Node set exact match |
| Substituted existing generation (valid files/digests copied from another publication into node slot with recomputed metadata) | Rejected `inconsistent_metadata` | Map marker publicationId/queryIdentifier/generation association |
| Duplicate generation/files across entries | Rejected `inconsistent_metadata` | Unique ID/file checks |
| `publishedAt` changed to another valid UTC value without digest update | Rejected `inconsistent_metadata` | `metadataSha256` |
| `publishedAt` valid changed and `metadataSha256` recomputed (no external anchor) | Accepted — **disclosed boundary**; metadata digest is accidental-corruption detection, not authenticity; freshness consumers rely on semantic timestamp constraints | Coherent replacement boundary |
| `executedAt > publishedAt` (even with recomputed digest) | Rejected `inconsistent_metadata` | Semantic timestamp order |
| Key reordering/whitespace pretty-print | Accepted | Semantic canonical digest is key-order independent; strict canonical byte policy is a separate optional check |
| `executionDefinition` digest changed (recomputed metadata) | Rejected `definition_incompatible` | Document/plan binding |
| Parameter value fingerprint/declaration mismatch | Rejected `inconsistent_metadata` | Declared parameter/effective value binding |
| `executionContext.binding` mismatch | Rejected `context_incompatible` | Current context binding |
| Source classification/opaque identity mismatch (`driver`/`MAD-SOURCE-IDENTITY-V1`/`keyId` or HMAC digest) | Rejected `inconsistent_metadata`; context-key mismatch `context_incompatible` | Execution definition declared sources and `executionContext` key binding |
| Raw source endpoint field (host/port/database/instance) persisted in `sources` | Rejected `malformed_receipt` | Schema allows only `driver` + opaque `identity`; privacy contract §2.3/§5.3 |
| Capability unknown / unsorted | `unsupported_publication` / `inconsistent_metadata` | Capability contract |
| Retained map marker missing/wrong publicationId/rowCounter/column order/name | Rejected `inconsistent_metadata` | Map marker/map-receipt cross-check |
| Row/map byte length/append/same-size mutation (including zero-row file) | Rejected `content_digest_mismatch` | Whole-file SHA-256/length |
| WAL sidecar / missing file / symlink | Rejected `structural_damage` | Structure rules |
| Observed SQLite count differs from receipt/map | Rejected `inconsistent_metadata` | Structure/count check |
| Stale auxiliary stable map (other publicationId) | Accepted with warning | Post-commit maintenance failure must not roll back committed receipt |
| Delayed maintenance for publication A after newer B committed | Abandons A auxiliary writes; B's auxiliary state preserved | Current publicationId revalidation before every auxiliary maintenance write (§4.2/§4.3) |
| Current stable map marker disagrees with root receipt entry | Rejected `inconsistent_metadata` | Association check |
| Duplicate JSON key | Rejected `malformed_receipt` | Strict parser |
| Newer receipt version / unknown column type | Rejected `unsupported_publication` | Version/capability/type refusal |
| Presentation-only document revision differs (same execution definition/context/params) | Accepted with provenance warning | Save/edit policy §7 |

JSON Schema alone accepted document-dependent cases such as `parameter`
presence mismatch or node completeness; the semantic validator rejects them
(60-case R1.0C schema/semantic suite; revision 3 revalidation 65/65 recorded in
R1.0D1 private raw results, including opaque source identity/keyId checks and
raw source-field rejection). No production validator was implemented.

### 8.2 Three result categories

| Category | Owner / location | Verification | Lifetime / deletion | Sharing | Examples |
|---|---|---|---|---|---|
| **Working/session result** | Operation/process user session; in-memory or private temp/session cache; no v3 receipt | Unverified (`unverified_historical` session label); structural checks only | Disposable on replace/exit; never pruned as managed publication; explicit promotion creates managed publication preserving provenance | Never implicit; private session | Designer preview, refresh-in-progress, unreviewed result grid |
| **Managed published result** | Private local cache store per execution context; receipt v3 (or retained v1/v2 legacy) | v3 content-verified through shared contract when consumed; v1/v2/legacy `unverified_historical`/`content: not-checked` | Cache generation disposable when unreferenced/unpinned per prune policy; previous/current preserved while needed; confirmed evidence preserved; not a historical archive | Private by default; explicit share/export required; no cache directory sharing | Current report result in local cache; reviewed/pinned generation |
| **Explicitly preserved historical snapshot** | Future user-created immutable bundle independent of cache/pruning (DESIGN-016) | Snapshot manifest/content identity captured at creation; reopened read-only offline; historical label; v3 content binding can verify digest of captured bytes if present; no claim of current authorization | User-controlled retention/deletion; cache pruning never deletes it | Explicit user sharing/export only; private by default | Quarterly closing preserved with definition/layout revision, provenance, rows, optional PDF |

### 8.3 Historical/compatibility policy matrix (proposal; D2/D5 pending)

Owner direction D2/D5 boundaries remain: preserve existing historical offline
results where practical; no permanent baseline designated; no new migration
infrastructure; no automatic destruction/reinterpretation. Confirmed invalid
modern data cannot be consumed via legacy opt-in.

| State | Evidence | Proposed treatment | Automatic data consumption? |
|---|---|---|---|
| v3 publication | Valid committed receipt v3 + bound files/markers | Validate metadata/structure/associations; content verification per §6; `content: verified` only after match; `defined_incompatible`/`context_incompatible` refused separately | Yes as verified when all checks/context pass; refusal otherwise |
| v1/v2 receipt | Valid v1/v2 receipt (unparameterized/parameterized) | Existing identity/parameter/schema/count/cell checks; compatibility retained where practical; no content binding → `unverified_historical`/`content: not-checked`; never called content-verified; explicit refresh creates new v3 execution | Under existing behavior with honest label where supported; unattended verified contexts treat as unverified; no permanent maintenance commitment |
| Genuine pre-receipt legacy cache | Stable map + row file only; no receipt, no marker, no retained modern map, no `madPublication` map marker | Labelled read-only recovery/`unverified_historical`; offline local checks only; never verified | Read-only inspection labelled; data/export/print/print preview require explicit acknowledgement/meaningful opt-in capability where supported; unattended must not silently accept; no auto deletion/refresh |
| Stripped v3 modern publication | Receipt/marker/retained files removed but stable map carries `madPublication` marker | Incomplete/modern invalid — never legacy | No (confirmed modern invalidity cannot be overridden by legacy option) |
| Partially removed/damaged modern publication | Marker committed without receipt; retained map/row without receipt; missing/damaged map/row; sidecar; receipt invalid/incomplete/digest mismatch | `incomplete_publication`/`structural_damage`/`content_digest_mismatch`; fail closed; preserve evidence; previous healthy generation may be explicitly selected if valid | No (no substitution, no legacy override) |
| Newer unsupported implementation | Version >3, unknown required capability, rowStorage/algorithm/column type | `unsupported_publication`; no legacy fallback; suggest newer build/explicit refresh; no network | No |
| Context-incompatible v3 | Valid v3 receipt/context binding not matching current context/key/principal/source | `context_incompatible`; metadata diagnosis only; no silent row display | No; explicit refresh or explicit labelled historical/share path |
| Confirmed invalid data under legacy opt-in | Any confirmed content digest/structural/association invalidity | Confirmed invalidity is never overridable by legacy opt-in or context option | No |
| Stripped all modern evidence (including map marker) | Only stable map + row file indistinguishable from genuine legacy | Documented residual ambiguity BUG-079; treated as legacy unverified row above; never labelled verified | Only explicit labelled recovery policy; unattended refuses |
| Future explicit historical snapshot | Snapshot manifest + captured definition/layout/provenance/content/field versions/optional rendered artifact | Read-only offline open/validation per snapshot schema/DESIGN-016; historical label/provenance; no current-result or provider permission claim | Explicit user open; unattended requires explicit snapshot acceptance/trust configuration; never merged into current cache as verified current result |

**Explicit opt-in/recovery policy (recommendation for D5):**

- Read-only metadata inspection of historical/legacy results is always
  available offline and labelled `unverified_historical`/`legacy`/
  `content: not-checked`.
- Data consumption/export/print/preview of legacy/v1/v2/imported historical
  rows requires explicit user opt-in/acknowledgement negotiated by capability
  (CLI option, serve capability/flag, native confirmation); output/response
  carries unverified/historical label. Default in verified contexts is
  refusal.
- **Unattended/automated processing must not silently accept unverified
  historical data:** without explicit configured opt-in/capability, scripts,
  background export, `serve` automation and Windows Viewer via serve refuse
  rows and expose structured verification state. They never auto-refresh,
  reconnect, acquire credentials or substitute.
- Preservation: never automatically delete legacy/historical/unconfirmed
  results or evidence; existing prune protections remain; explicit snapshots
  independent (§8.4); no new migration/readers for development-era caches
  beyond retained practical legacy compatibility; no permanent baseline until
  field-type/storage architecture stable + separate release decision
  (DESIGN-015).
- v1/v2 read support may be dropped in a future release under the approved
  compatibility decision without violating a baseline (none designated);
  until then label honestly.

### 8.4 Future historical snapshot requirements (record in DESIGN-016; not designed/implemented)

Owner direction D4/future product proposal: explicit user-managed preserved
historical runs (e.g., quarterly closings) that reopen offline. This document
does **not** design or implement a snapshot format, file extension, UI or save
defaults. Requirements to capture in `DESIGN-016`/related UI coverage:

1. **Original report definition/layout revision:** embed exact `.mad` bytes or
   a lossless captured definition/layout snapshot sufficient to render/read
   without the original file; stable revision identifier; layout/engine version
   requirements; no dependency on current working edits or mutable cache.
2. **Execution provenance:** execution ID, original `executedAt`, original
   `publicationId`/`publishedAt` if published, source classification plus
   opaque source-identity provenance (no raw hostnames, ports, database paths/
   names, instance names or account names; v3 receipts never persist them),
   effective parameter declaration digest/values policy, and
   `executionContext` provenance/confidentiality representation that does not
   require the original machine key for read-only historical viewing.
3. **Result generations and content identity:** root and all contributing node
   entries, ordered columns/types/encodings/scales, row counts, content SHA-256/
   byte lengths and storage version; manifest integrity over the snapshot
   contents; verified from a v3 publication where available; if created from
   unverified/v1/v2/session result, clearly marked unverified historical (never
   promoted to verified).
4. **Logical field semantics and physical storage version:** capture each
   entry's logical field contract version/capabilities and `rowStorage` version
   so a future reader can determine support or refuse unsupported rather than
   reinterpret (ties to §9.3).
5. **Confidentiality of parameter/source context:** snapshots contain business
   data and possibly sensitive parameter context; never include credentials,
   local parameter/context keys, `.publication-param.key`, session tokens or
   raw secrets, and never persist raw hostnames, ports, database paths/names,
   instance names or account names from execution sources. Parameter values
   policy must be decided by DESIGN-016 (default omit or store only
   user-approved non-sensitive display labels; if values are needed to
   reproduce/filter, require explicit consent/protection; no key management
   project here). Retain source classification and any user-approved
   non-sensitive labels; opaque local keyed identities are not portable
   provenance outside their machine/store.
6. **Optional preserved rendered artifact:** user may include frozen PDF/HTML
   (and possibly source rendered layout) for exact historical appearance;
   clearly separate from rows; optional; not a substitute for definition if
   interactive read-only viewing requested.
7. **User-controlled retention/deletion:** explicit snapshot management,
   storage location/size/creation time, clear disposable caches separately,
   user deletion only (no automatic deletion solely by age/cache pruning);
   access permissions private by default; explicit transfer/email/export.
8. **Explicit sharing/export:** snapshot sharing/export is user-initiated;
   recipient sees historical/imported label and provenance/confidentiality
   notice, not automatically a current verified result under their context;
   optional password/encryption not required here unless DESIGN-016 approves.
9. **Read-only opening without network reconnection:** open/validate
   manifest/content offline with zero provider/credential events; if definition
   or renderer version unsupported, refuse/render frozen artifact rather than
   reconnect; never refresh/update snapshot in place; new execution creates new
   result/publication.
10. **Portability and not-a-cache-copy:** a snapshot is an explicit bundle
    (definition/layout, provenance, result files/maps, manifest, optional
    rendered artifact), not a copy of the machine-local cache directory. It
    must not depend on local parameter HMAC key, context key, stable map,
    telemetry, `.madac` caches or absolute machine paths. Because v3
    `parameter.valueFingerprint` and `executionContext.binding` are local-keyed
    and non-portable, the snapshot must record that these local bindings are
    provenance/unverifiable on another machine rather than copying keys or
    claiming value/context verification; content integrity and manifest
    integrity remain independently verifiable. Whether to store additional
    portable non-secret parameter metadata is a DESIGN-016 decision.
11. **Compatibility/format boundary:** snapshot manifest has its own version
    independent of mutable cache receipt; embeds receipt/field/storage versions;
    unknown versions/capabilities refused rather than guessed; no requirement
    to keep every development-era snapshot format permanently (§9.3,
    DESIGN-015).
12. **UI coverage:** proposed UI row `UI-115` (create/open/manage/export
    historical snapshots, clear disposable cache separately, historical
    labelling, offline read-only behavior, confidentiality consent) records
    future interface work; recording does not authorize implementation.

---

## 9. Derived layouts, field-type evolution and runtime parameter UX

### 9.1 Derived-layout identity bound to consumed authoritative entries

Current `MADReportFormatter -layoutDependencyDigest`
(`MAD/Source/MADReportFormatter.m`) hashes `MAD-LAYOUT-DEPENDENCY-V1`:
engine revision, platform, OS version, locale, document filename/path,
override identifier, render/query/document-model/root-query/default-database/
default-query identifiers, database class, render result generation identifier
and row count, ordered result column metadata, formatter options, page/paper/
margins geometry and canonical effective definition digest (including unsaved
edits). Derived stores `<legacyIdentifier>_v2_<identityDigest>.madac` use
`MADPG001` page records, manifest/coverage checks, per-page checksum,
transactional `completed=1` publication and one offline rebuild from pinned
rows on corruption. It includes generation token/row count but **not row
content**; healthy layout reused after in-place row damage presents corrupt
values (C5-05/BUG-080). It also binds root render result identity without a
complete per-node content dependency set.

**Revised proposal (`MAD-LAYOUT-DEPENDENCY-V2` / layout version 2):**

1. **Verified rows are primary control.** Rendering/printing/export obtains
   rows only through shared verified-reader/ownership contract (§3.4, §6);
   healthy derived layout never authorizes unverified/corrupt rows. Verification
   failure fails the operation with confirmed-integrity error, preserves
   destination, withdraws display, offers recovery.
2. **Actual consumed entries are identity inputs.** The formatter records the
   exact authoritative result entries a derived store depends on, including
   non-root node entries for subreports/nested/composed layouts and any node
   queried by formulas/aggregates. For each consumed entry include:
   role/`queryIdentifier`, generation UUID, `rowFileSha256`/`rowFileBytes`,
   `columnMapSha256`/`columnMapBytes`, receipt/publication identity or
   explicit `unbound` marker, storage/column contract/capability tokens, and
   verification class (`content-verified` vs `unbound/session/historical`).
   Root-only content binding must not authorize reuse of a layout whose data
   inputs include node entries whose content changed/unverified; if a layout
   consumes only root, only root is required; if consumed-entry dependency set
   cannot be determined for a legacy/unknown render node, conservatively
   include all publication entries or mark unbound/rebuild.
3. **Definition/layout inputs remain:** effective definition digest (including
   unsaved layout edits), render node/document/query identifiers, formatter
   options, engine/platform/locale/geometry/column declarations; layout
   identity's version domain changes so old v1 derived caches are disposable
   and rebuilt rather than reinterpreted.
4. **Unverified layouts never acquire verified status.** Layout cache internal
   checksums/`MADPG001` validate the derived store only, not authoritative
   facts. A layout built from unverified/v1/v2/legacy/session/historical rows
   records `verificationClass: unbound` and is never reported/presented as
   verified; if later rendered under a verified result, identity changes and
   the layout is rebuilt from verified rows (or rendered directly) with
   `content-verified` binding. Historical preserved rendered artifacts
   (snapshot optional artifact) are labelled historical/frozen, not current
   verified layouts. Session layouts live in session scratch/private namespace,
   cleared with session, never shared as verified cache. Changed content digest/
   generation/definition/schema/platform/locale/geometry/engine or transition
   to invalid/cancelled discards only that identity's `.madac` namespace and
   rebuilds once from verified rows; second failure returns existing
   `MADReportRenderErrorDerivedLayoutCorrupt`, preserving destination. Layout
   stores never modify `.maddb`/receipt/map.
5. **Partial build/cancellation:** existing one-transaction `completed=1`
   publication remains; build reads only verified rows; verification failure or
   cancel rolls back derived transaction, leaves authoritative files/destination
   unchanged; later explicit render verifies again/rebuilds. Existing 64 KiB
   decoded-page LRU/resource bounds unchanged. Content changes occur only via
   explicit refresh or corruption; conservative invalidation on content identity
   changes is acceptable and correct.
6. **Activation prerequisite (Engineering Director clarification):** D4
   activation requires safe rendering of v3 results. If D5 is incomplete at
   activation, incompatible derived layouts must be bypassed (not reused) and
   rebuilt exclusively from verified authorized inputs, or activation must
   wait until D5 safe rendering is available. A stale/legacy derived layout
   never authorizes rendering at activation.

### 9.2 Separate version boundaries

| Boundary | Current/proposed identifier | Owner/meaning | Change/compatibility rule |
|---|---|---|---|
| **Receipt envelope** | `version: 3`; proposed schema file | Publication metadata/provenance/associations/entry integrity; `metadataSha256`; capabilities | New fields/semantics require new receipt version or capability-gated extension; unknown refused unsupported; v1/v2 read support may be retained/dropped per DESIGN-015, no permanent baseline |
| **Physical row storage** | `rowStorage = {"format":"mad-sqlite-result","version":1}` + capability `row-storage-mad-sqlite-result-v1` | SQLite ordinary-rowid table/columns/declared types/cell encoding; R1.0B rules | A new physical representation (typed temporal columns/new decimal encoding/etc.) publishes new version + capability; old readers refuse unsupported; v3 envelope can reference new storage version only with reader capability; historical v3 receipts remain byte-verifiable while reader supports recorded version |
| **Logical field contract** | Current v1: ordered `columns` key/type/encoding + optional authoritative scale; capability `field-contract-v1` (conceptual; baseline capabilities cover current) | Logical semantics: kinds, exact decimal scale/precision, nullability, temporal semantics, binary/Unicode/encoding | Additions (precision/nullability/temporal kinds) via explicit new capability/field-contract version and receipt extension/version (v4 or capability-gated column contract); v3 readers refuse unknown rather than guess; no speculative mandatory fields in v3; changes coordinated with DESIGN-008/3E.3C |
| **Derived layout identity** | `MAD-LAYOUT-DEPENDENCY-V2` / layout store version 2 | Consumed entry content identities + verification class + layout/definition/render inputs | Version domain changes on identity fields/content semantics; derived caches disposable; reader rebuilds/refuses version mismatch; never authority for rows |
| **Future historical snapshot** | DESIGN-016 snapshot manifest version (unassigned) | Immutable bundle: definition/layout revision, provenance, entries/content identity, field/storage contract versions, confidentiality policy, optional rendered artifact, user retention | Own version independent of cache receipt; embeds/refuses unsupported receipt/field/storage versions; readers refuse unknown; format not designed/authorized here |

Map marker schema `mad-publication-map-marker-v1` is tied to receipt envelope
capability/version; if marker fields change, new marker schema/receipt version
required; old marker not guessed.

### 9.3 Field-type evolution and capabilities

- **Scale now:** v3 emits `scale` only where authoritative (Decimal/Number
  map positive precision and declared document schema positive decimals);
  absence means no authoritative scale (DESIGN-008/DESIGN-014 scope remains
  for undeclared/zero-scale ambiguity). `precision`/`nullable`/temporal
  semantics are **not** emitted because the current model lacks authoritative
  values; adding guessed fields would violate correctness.
- **Future additions:** DESIGN-008/3E.3C determines exact logical contract
  (decimal precision/scale, nullability, date/time/timestamp/timestamptz
  semantics/range/precision/zone, binary/Unicode). When approved, publish an
  explicit new logical field-contract version/capability (and receipt schema
  extension/version—commonly v4 or capability-gated column contract) that:
  lists supported capabilities/required versions; includes only authoritative
  metadata; validates producer/document/schema consistency; refuses unknown
  capabilities on old readers; allows new readers to understand historical v3
  receipts under their recorded v1 field contract and row storage while
  refusing ones requiring unsupported new contracts. No mandatory support for
  speculative fields; no silent reinterpretation of old columns.
- **Storage vs logical separation:** physical SQLite v2 and logical field
  contract v2 can evolve independently but each new pair records required
  capabilities; a reader must support both to consume; layout identity includes
  field-contract/storage versions of consumed entries; snapshots capture them.
- **Old receipts/history:** v3 receipts remain byte-verifiable as long as
  their recorded rowStorage/field contract are supported; dropping support is
  a compatibility decision (none permanent baseline yet); no migration
  infrastructure for development-era caches; explicit refresh creates current
  generation.

### 9.4 Runtime parameter UX and records

**Current recorded state (`UI_COVERAGE.md` UI-027, source at `bfa9cbfd…`,
reviewed 2026-12-21):** typed declared parameters exist in engine (`MADQL
ParameterDeclaration`; receipt v2 declaration digest + keyed value fingerprint;
values never stored in documents/caches/receipts/logs), CLI (`run/check/plan/
refresh/export` `--param`/`--params`; parameterized receipt tests) and serve
(`open`/`refresh`/`node-result`/`export` parameters, mismatch refusal). Native
coverage is `M` (missing): iOS/macOS Viewer/Designer have no parameter entry UI
or caller (macOS engine property exists but no UI); Windows `EngineService`
refresh/export lacks parameter option and UI offers none. No native app can
refresh/verify a parameterized document today—significant cross-platform gap.

**Required future UX recorded for the applicable native apps and future
processing (no GUI implementation in R1.0C):**

1. **Interactive refresh-time parameter entry** in iOS, macOS and Windows
   Designer/Viewer (and Viewer open/refresh flows) using the same typed
   declaration model as CLI/serve: validate typed values (integer, decimal,
   text, boolean, date/time/timestamp/timestamptz) before credential/connection/
   publication; secure handling/no persistence in `.mad`, caches, receipts,
   logs or diagnostics; missing/invalid values handled before execution;
   support choosing parameter values for offline cached reads and new explicit
   refresh; show mismatch/context errors actionably.
2. **Shared declaration model across surfaces:** the same parameter
   declarations/types/defaults drive interactive viewers/designers, CLI,
   `serve`, and future scheduling/centralized processing; no per-surface
   semantic forks; parameters select input under authorization, not
   authorization itself; future scheduler resolves parameters per authorized
   job/tenant and records provenance.
3. **Visible parameter context for displayed results:** UI and machine output
   must clearly identify which parameter context a displayed/verified result
   represents (parameter names/types plus safe labels/summary or non-sensitive
   values/fingerprint; mask/summarize sensitive values rather than exposing
   raw secrets unnecessarily). A result remains associated with the values it
   was executed with.
4. **No silent relabelling:** changing input values in the UI/CLI/serve must
   not relabel existing data as if executed with new values; it either requires
   explicit refresh/new execution (with new generation/provenance) or clearly
   shows that the displayed result is for the previous context. Mismatch
   refusal preserves destinations/documents; values are not persisted.
5. **Accessible labels/localization and error presentation** are part of
   native implementation scope later; registers record proposed UI-027 update
   and UI-104/UI-114/UI-115 presentation needs. Acceptance evidence future:
   native parameter entry/validation/context label/refusal tests at least one
   Apple simulator suite and Windows, plus shared CLI/serve contract tests.

---

---

## 10. Implementation roadmap and acceptance criteria (proposal)

### 10.1 Revised R1.0D sequence and activation conditions

The first draft placed writer construction before the verified-reader/
ownership contract and suggested hashing under the publication lock. The
revised sequence makes the **digest component independent**, requires **required
readers to consume v3 safely before any build makes v3 the default emission**,
and removes permanent dual-writing.

| PR / stage | Scope | Must not do | Exit / activation gate |
|---|---|---|---|
| **D1 — Streaming SHA-256 component (independently reviewable)** | Shared streaming digest interface with bounded buffer, cancellation polling, platform backends (CommonCrypto; OpenSSL where already built/linked per approved dependency stance; Windows CNG BCrypt; portable `MADSHA256` fallback), test vectors, cross-platform backend equivalence on real fixtures, RSS/throughput benchmark record. No format/behavior change. | Must not touch publication receipts, SQLite row handling, cache layout or commit ordering; no new third-party dependency without approval | Identical digests across macOS/Linux/Windows; bounded RSS; cancellation; existing builds/tests green; component reviewable/mergeable alone; no production behavior change until consumed later |
| **D2 — Receipt v3 read contract, identity model and verified-result ownership** | Proposed schema/parser/strict semantic validation (`metadataSha256`, timestamps, execution/document/definition/parameter/context/source binding, node completeness, map marker/association validation), execution-definition/context digest scheme definitions and tests, execution provenance capture hooks, verified-result handle/connection factory/map-from-verified-bytes, enumerator/export-source connection ownership refactor; readers understand/refuse v3 correctly; writer still emits **v1/v2 only** | Must not emit v3 yet; must not weaken R1.0A/R1.0B checks; must not mutate v1/v2 behavior beyond declared compatibility labels | v3 receipts validate/refuse correctly with deterministic fault injection; **mandatory deterministic replacement-after-digest-before-SQLite-open test** and per-adapter demonstration that new connections/enumerators consume verified bytes or refuse (identity checks alone not equivalent; fallback documented/tested); no uncontrolled pathname reopen inherits verified status; map from verified bytes; v1/v2 existing reads unaffected; schema/example/semantic tests (including §5.7/§8.1 cases) pass on macOS/Linux/Windows |
| **D3 — Verified consumption, delivery guarantees, save/edit semantics and private context** | Shared verified-reader consumption across engine/CLI/serve/native engine adapters; explicit verification states/availability/rowCount; operation timing/reuse; streaming destination semantics/atomic file output/staged mode if approved; context binding and owner-private cache permissions; save/edit compatibility (`executionDefinition`, no v3 restamp), provenance/promotion policy; legacy/unverified label/opt-in/refusal contracts per owner decision; error categories/verification object capability negotiation | Must not make v3 default or remove v1/v2 readers prematurely; must not claim streaming bytes retractable; must not silently accept legacy/context-incompatible data in unattended paths | All required reader surfaces (shared engine, CLI, serve, Windows/macOS/iOS engine paths that ship with the build) safely consume v3 (verify/refuse/label) without legacy fallback, refused invalid data, preserved destinations, correct states; context/permission tests; save/edit/promotion tests; v1/v2 labels correct |
| **D4 — v3 writer, commit lifecycle, lock-free preparation and activation** | v3 writer/staging leases/markers; finalize/close writers; digest/preparation outside publication lock; short commit lock revalidation/preconditions/supersession; finalize `publishedAt` + small metadata checksum under lock immediately before commit; atomic durable receipt commit; non-rolling-back maintenance/reconciliation with identity revalidation before auxiliary writes; unconfirmed-durability outcome reporting; promotion provenance; remove v1/v2 restamp path for v3 (disable legacy restamp for remaining v1/v2 or fix per BUG-084/owner decision); fault injection/commit recovery tests | Must not enable default v3 emission while any required production reader can still fail to consume v3 safely; must not keep user-visible/indefinite dual-writing; must not hash result files under the shared publication lock; must not roll back confirmed commit on maintenance failure; must not allow delayed maintenance for A to overwrite auxiliary state of newer B; must not activate while safe rendering is missing or BUG-083 owner-private storage is unaddressed | **Activation gate:** D1+D2+D3 merged and passing; all reader surfaces/targets in the release build pass v3 reader/ownership/consumption/delivery tests on macOS/Linux/Windows; **safe rendering of v3 results is required**: if D5 is incomplete at activation, incompatible derived layouts are bypassed and rebuilt exclusively from verified authorized inputs, or activation waits for D5; essential invalid-result withdrawal and safe refusal are available on all shipping native surfaces **before activation on those platforms** (broader parameter UX may remain separate); **BUG-083 owner-private storage is addressed before production v3 activation**; **BUG-084 remains Investigate pending reproduction**; no v3 receipt can fall back to legacy; v1/v2/v3 compatibility tests; schema/commit/lock/fault tests pass. In test builds v3 writer may be exercised behind a temporary test-only gate; **activation PR** makes v3 the only emitted receipt format and retires v1/v2 writer emission in the same change (no permanent dual-write). Until activation, production/default paths emit v1/v2 and cannot publish v3 |
| **D5 — Derived-layout identity v2 and verified render reads (BUG-080)** | `MAD-LAYOUT-DEPENDENCY-V2`: consumed root/node entry content identities, verification class, definition/layout/render inputs; invalidation/rebuild/cancellation; renderer row source through verified reader/ownership; layout tests/BUG-080 regression | Must not let layouts authorize unverified rows or bind only root when nodes consumed; must not promote unverified layouts to verified; must not let legacy/stale derived layouts authorize rendering during D4 activation | Healthy layout + damaged/unverified rows refuses; per-node change/damage invalidates corresponding layout reuse; rebuilds produce identical output; partial/cancel rolls back; session/historical layouts labelled/isolated; if incomplete at D4 activation, incompatible layouts bypassed and rebuilt only from verified authorized inputs (or activation waits) |
| **D6 — Native UI presentation, withdrawal/recovery and parameter workflows** | Per UI-104/UI-114/UI-027 proposed rows: verified/unverified/invalid/context labels, withdrawal/clear/disable export/print, recovery actions, progress/cancel, desktop/mobile parameter entry/context display; platform runtime tests | Must not claim source-audited paths are verified; no broad redesign beyond approved UI scope; no value persistence in documents/receipts/logs; essential invalid-result withdrawal/safe refusal must not ship after v3 activation on any native surface | Essential invalid-result withdrawal and safe refusal available on every shipping native surface **before activation on that platform**; broader parameter authoring/entry UX may be separate; runtime tests on iOS Simulator/macOS/Windows for invalid withdrawal, preserved document/edits/destination, legacy opt-in labelling, offline zero-provider behavior, native parameter entry/validation/mismatch and context display; UI_COVERAGE updated |
| **R1.0E — Pinned verification and bounded acceptance** | Deterministic fault injection at verification/identity/commit/delivery boundaries; C6-03b post-pin mutation; serve session reuse/export re-verification; native print/export; cross-platform parity matrix; memory/performance acceptance on small/331k/100 MiB/1 GiB fixtures; remaining DEBT-017 tests; legacy/unverified/context acceptance matrix | No expansion into formal verification, long-duration reliability campaign, authenticity/keying or new features | All §10.2 categories pass headless/compiled CLI across platforms and native runtime where applicable; performance baselines recorded and compared; residency/RSS bounded; limitations/DEBT-016 recorded |
| **R1.1 / 3E.3C / DESIGN-016 (separate approvals)** | R1.1 independent numerical/calculation verification; 3E.3C field-type/storage contract design/versioning; future historical snapshot format/UI (DESIGN-016) | Not implied/authorized by R1.0D/E; no snapshot format/UI in R1.0D; no scheduler/central server | Separate owner-approved assignments/stages |

**Dependency/sequence notes:** D1 is independent and can land first/reviewed
alone. D2 and D3 are required before D4 activation; D2/D3 can proceed in
parallel with D1 once interfaces are stable, but production v3 emission never
precedes reader/consumption readiness. **D4 activation requires safe rendering
of v3 results:** D5 depends on D2/D3 verified reader and may follow D4
activation only if incompatible derived layouts are bypassed and rebuilt
exclusively from verified authorized inputs; otherwise activation waits for D5.
BUG-080 remains open until D5 accepted. D6 essential invalid-result withdrawal
and safe refusal must be available on all shipping native surfaces before
activation on those platforms; broader parameter authoring/entry UX can be its
own approved PR, and native apps must not ship a build that cannot safely
consume v3 before D4 activation on that platform. **BUG-083 owner-private
storage must be addressed before production v3 activation; BUG-084 remains
Investigate pending reproduction.** Adaptive work under D4 may itself be split
into reviewable PRs (writer core, commit/faults, activation) provided the
test-only gate is unreachable in production/default paths and is removed at
activation; no permanent dual writer.

### 10.2 Objective acceptance tests

| Category | Required objective cases and assertions |
|---|---|
| Schema and semantic validation | Four complete synthetic examples validate against proposed schema; negative schema cases rejected (including raw source endpoint fields and malformed source identity); canonical JSON/`metadataSha256` independently recomputed (key order, escaping, integer rules, duplicate-key rejection, single-LF file form); semantic prototype/implementation cases cover metadata digest/timestamps/capabilities/parameter/context/definition/source classification/opaque source identity/keyId binding, node completeness/swaps/missing/substituted/coherent boundary, map markers/order/count/names/associations, duplicate IDs/keys, file presence/symlink/sidecar/length/digest, same-size and zero-row mutations, SQLite count/schema, stale/current auxiliary maps, delayed-maintenance identity revalidation, presentation-only revision compatibility; JSON Schema is not treated as sufficient alone |
| Same-count and offsetting mutations | Single-cell text/integer/decimal/NULL/Unicode changes (same/different length), late rows, group keys, offsetting +x/−x totals, row swaps/duplicates in disposable copies: v3 content verification detects digest mismatch; every data/export/print/preview consumer refuses with documented error; inspect/summary report content unchecked/invalid honestly, never verified/available content; file sentinel/staging unchanged; v1/v2 behavior documented `content: not-checked` |
| Cross-generation/file substitution and map damage | Swap row/map files between valid generations, replace with same-size valid DB/map, replace retained map/columns/scale/caption/order, remove/alter markers, substitute existing generation into root/node, duplicate generation/file names: rejected via digest/association/marker/plan checks even when schemas identical or metadata digest recomputed for receipt-only edits; no fallback; healthy generation unaffected |
| Metadata integrity and associations | Change publishedAt/executedAt/executionId/publicationId/source/columns/capabilities without recomputation → detected; valid timestamp with recomputed metadata → accepted coherent boundary disclosed; executedAt > publishedAt rejected; publishedAt is the commit-attempt timestamp finalized under lock after revalidation and never asserts future durability completion; unknown/unsorted capabilities storage/algorithm/type rejected unsupported/inconsistent; map markers current/stale rules; missing required nodes/extra nodes/root query ID wrong rejected; no raw hostnames/ports/database paths/names/instance/account names/credentials/parameter values persisted in receipt sources; documents explain accidental vs authenticity boundary |
| Verified-result ownership/file identity | Mandatory deterministic replacement-after-digest-before-SQLite-open test; every platform adapter demonstrates **new** connection/enumerator consumption of verified bytes or controlled refusal (already-open-connection experiments are not sufficient evidence; identity checks alone are not equivalent to guaranteed descriptor-bound consumption; documented fallback is snapshot or controlled refusal); deterministic hooks: replace pathname after digest before SQLite open, between open/enumerator creation, before/after map parse, during enumeration before destination commit, two connections, release/invalidation/cancel: no B rows through verified path; descriptor-bound/snapshot behavior verified per platform; unverified path cannot inherit verified status; map/columns from verified bytes; pins/lease ordering; destination preserved; residual same-inode post-boundary window characterized and disclosed |
| Commit semantics and failure states | Fault injection at every §4.5 stage (staging/close/fsync/digest/receipt template/lock timeout/preconditions/publishedAt+metadataSha256 finalization/rename/fsync receipt+dir/stable map/marker/prune/telemetry/cancel/crash): before commit preserves previous publication; rename failure not committed; replacement succeeded with durability failure reports indeterminate/possibly committed, preserves both generations/evidence, retry inspects current receipt, never says nothing published; confirmed commit never rolled back or deleted by maintenance failures; delayed maintenance for A revalidates current publicationId and cannot overwrite newer B auxiliary state; stale aux reconciled; restart recovery; cancellation before/after commit accurate |
| Lock duration and scaling | Instrumented multi-GB digest/preparation proves publication lock is not held during hashing/prep; concurrent publication/selection progress while digest outside lock; commit critical section time independent of row-file size and below agreed budget; staging ownership/supersession/precondition revalidation tested; no correctness degradation; default 30s lock timeout unaffected by result size |
| Verification states and metadata-only honesty | `discovered`, metadata-validated, structure-validated, content-unchecked, verifying, verified, invalid, unsupported, context-incompatible, unverified-historical, cancelled transitions tested on CLI/serve/native engine; metadata-only never claims content verified; `available`/declared-vs-observed rowCount/rows/content labels correct before/after content verification; unscanned same-count mutation only caught at content boundary and never falsely verified |
| Streaming delivery and destinations | Initial verification failure/cancel produces zero data bytes on stdout/serve/file; file destinations for all formats staged/atomic with sentinel preserved on late failure/cancel; stdout JSON atomic helper preserved; stdout CSV/NDJSON/text/table streaming late failure gives nonzero exit/clear error and characterized partial output (bytes not retractable); optional staged stdout mode zero partial before final copy; serve complete response structured error; print partial-page limitation documented/tested where platform supports; exit codes preserved |
| Save/edit/promotion | Presentation-only changes (logo/move/pagination/display format/proven proven layers) keep data valid/verified without restamp; documentRevision differs note; execution-affecting changes (query formula/filter/projection/group/sort/parameter declarations/source/DB identity/composition/nodes) refuse/refresh with new IDs/time; parameter value change never relabels; Save As no implicit transfer; preview promotion new publicationId/publishedAt preserving execution ID/executedAt/definition/context or refusing without provenance; committed v3 receipt bytes unchanged; restamp unreachable on v3 |
| Private execution/context | Modes/ACLs private under umask variations; network/shared/unowned cache refused; different OS user/session/DB account/profile/source override/copied cache/roamed directory → context_incompatible; same principal/password change compatible; no raw credentials/params/sensitive values in receipts/files/filenames/logs/diagnostics; explicit share only; offline zero provider events; unattended refuses unverified/context-incompatible |
| Historical/legacy/compatibility | v1/v2 readable where practical labelled unverified/content not-checked; genuine legacy read-only inspection/opt-in labelled and unattended refusal; stripped v3 map marker → incomplete modern never legacy; stripped all markers ambiguity documented; missing/damaged/partial modern refused; unsupported newer refused no legacy fallback; confirmed invalid non-overridable by opt-in; no auto deletion/refresh; preservation; future snapshots requirements covered by DESIGN-016 not implemented |
| Derived-layout reuse (per consumed entries) | Healthy `.madac` with damaged/unverified rows refuses; layout identity includes every consumed root/node entry content identity/verification class; changing/damaging node invalidates only layouts consuming it; root-only binding never authorizes unrelated node; healthy node layout unaffected when root changes if not root-consumed; rebuild from verified rows identical output; partial/cancel rolls back; session/historical/unverified layouts never gain verified status |
| Field-type/version boundaries | v3 envelope/row storage/logical field contract/layout/snapshot version checks; unknown capability/storage/column contract refused before consumption; future capability fixtures refused by old readers/no reinterpretation; no speculative precision/nullability emitted; scale only authoritative; historical receipts verified under recorded supported versions |
| Runtime parameter UX (future native) | Native typed parameter input/validation/context display/mismatch refusal/preservation/no persistence across Apple simulator and Windows; CLI/serve/shared declaration parity; changing values never silently relabels; scheduler/centralized future uses shared declarations (design/acceptance only, not implemented here) |
| Offline and concurrency | Cached v3/v1/v2/legacy read/export with provider unavailable: zero provider/credential events; concurrent publication/selection/pin/prune races; same-size post-pin mutation detected at fresh boundaries; in-session reuse invalidated by identity change; cancellation cleanup/staging/leases; process crash/restart recovery |
| Cross-platform/performance | Same fixtures/vectors produce identical SHA-256/rows/exports on macOS/Linux/Windows; R1.0D1 shared streaming component bounded memory, checked byte counts/cancellation/backend equivalence; zero-row/all-NULL/Unicode/exact decimal/negative/empty values; whole-file verification with accelerated backends/fallback meets approved latency/RSS budgets on small/331k/100 MiB/1 GiB; lock critical section independent of size; no new machine-contract regressions for existing consumers; limits disclosed honestly (Windows Broadwell 1 GiB ~3.7 s, no integrated new-writer benchmark yet) |

### 10.3 Practical stopping point and deferred items

R1.0 result-integrity work is complete for its approved scope when receipt v3
(content binding + metadata/associations + execution/document/context identity)
and verified-result ownership/consumption are implemented and accepted across
macOS/Linux/Windows headless suites and compiled CLI; BUG-073, BUG-079,
BUG-080 (and BUG-083/084 as approved) are resolved or explicitly dispositioned
within the approved policies; §10.2 categories pass; DEBT-017 permanent tests
exist; documentation/coverage updated.

**Stop here for accidental storage integrity.** Do not expand into:

- authenticity/signing/key management (even though metadataSha/context/params
  use local keyed/plain digests for integrity/binding—not signatures);
- keyed authenticity/coherent-replacement resistance, unless later threat model
  changes and owner approves a separate design;
- canonical logical row digest or full semantic query canonicalization without
  concrete interoperability/product need (3E.3C/owner approval);
- segmented/lazy verification or full custom SQLite VFS unless explicit
  latency/security budget approved;
- new migration infrastructure/permanent compatibility baseline for
  development-era caches;
- user-managed historical snapshot format/UI (DESIGN-016 future approved
  project) or centralized scheduler/enterprise authorization/service result
  distribution;
- long-duration power-loss/reliability campaign (DEBT-016 deferred; no
  unmeasured power-loss guarantees claimed);
- general formal verification or speculative UI features.

---

## 11. Required owner/Engineering Director decisions (recommendations, not approvals)

| # | Decision | Recommendation | Evidence/impact |
|---|---|---|---|
| 1 | Approve receipt v3 revision-3 envelope (identity/provenance fields, canonical JSON/`metadataSha256`, opaque `MAD-SOURCE-IDENTITY-V1` sources with no raw endpoints, `publicationId`, `execution`, `executionDefinition`, `executionContext`, map markers, capabilities/version boundaries) and revised field/validation contract | Approve as proposed; v1/v2 remain read-optional with `content: not-checked`/unverified historical; v3 only emission after activation; no final baseline | §1, §5, §8, §9; schema+semantic validation experiment; simplest correct D3/ED direction |
| 2 | Approve streaming SHA-256 backend/linkage stance (CommonCrypto; existing OpenSSL on Linux/Windows if approved; Windows CNG; portable `MADSHA256` fallback) and build optimization expectation | Approve accelerated backends with fallback; no new third-party dependency; keep fallback; note Linux/Windows product `-O0` portable throughput is inadequate at GiB sizes | §3.7 original measurements; D1 independent component |
| 3 | Approve verified-result ownership/connection contract and platform adapters: POSIX descriptor-bound connection where valid, mandatory connection factory/no pathname inheritance, per-adapter new-connection proof of verified consumption or controlled refusal, fallback snapshot/refusal (identity checks alone not equivalent), residual same-inode TOCTOU boundary | Approve mandatory engine ownership + A/C where valid + D/refusal fallback where stronger isolation required; do not require full VFS; disclose residual; choose Windows default policy/copy cost budget | §3.3–§3.6; identity/Windows experiments; D2/D3 |
| 4 | Approve commit semantics/lock discipline: receipt atomic durable commit authority, commit-attempt `publishedAt`/metadata checksum finalized under lock immediately before commit, maintenance identity revalidation before auxiliary writes, auxiliary maintenance non-rollback, indeterminate durability reporting/recovery, staging lease/outside-lock digest/preconditions, supersession policy | Approve §4 sequence/failure state table; no automatic rollback after confirmed/visible commit; maintain correctness critical section; no power-loss claim (DEBT-016 deferred) | §4; measurements indicate 3.7 s/GiB Windows digests cannot hold shared lock |
| 5 | Approve verification states/delivery/legacy contracts: metadata-only `content: unchecked`/states, initial verify before output, atomic file staging, non-retractable standard stream caveat, optional staged stdout/serve complete response, exit codes; D5 legacy/v1/v2 opt-in/unattended refusal, confirmed invalid non-overridable, v3 map marker | Approve §6/§8 policies; preserve CLI JSON/exit codes; owner may approve additive staged options/capabilities; no silent acceptance in unattended paths | §6, §8; prototype/operation matrix; UI-104/UI-114 |
| 6 | Approve private execution context/default-private store design and key/context scope: owner-only modes/ACLs, opaque `MAD-EXECUTION-CONTEXT-V1` descriptor fields/key rotation, explicit sharing/import boundary, no server/scheduler/auth build; update UI/CLI/register plans | Approve requirements/recommendation; decide exact descriptor/key governance, Windows ACL/network-share policy, whether context label visible; no aggregation of raw sensitive values in receipts/logs | §2; BUG-083 observation; DESIGN-017 |
| 7 | Approve save/edit/promotion semantics and restamp disposition: v3 immutable receipts, execution-definition compatibility, provenance/freshness split (`executedAt` freshness, `publishedAt` commit), no restamp, preview provenance required, legacy restamp investigation/fix per BUG-084 | Approve §7; direct implementation to remove v3 restamp and restrict/fix v1/v2 restamp; decide schema/projection exact included fields via implementation tests; no semantic canonicalization project | §7; source inspection; BUG-084 Investigate |
| 8 | Approve derived-layout identity v2 per consumed entries, separate version boundaries/capability-gated field contract, parameter UX records, revised D1–D6 activation sequence (D4 safe rendering/layout bypass, native withdrawal/refusal, BUG-083 storage remediation, BUG-084 Investigate), and record future snapshot requirements in DESIGN-016 (no snapshot implementation) | Approve sequence/requirements; no v3 default before required readers/consumption ready; no permanent dual-write; owner decides when DESIGN-016 snapshot format/UI or field-type contract work is assigned | §9, §10, §8.4; UI-027/104/114/115, DESIGN-008/014/015/016/017 |

None of these is recorded as approved or implemented by this document.

---

## 12. Diagrams

GitHub-compatible Mermaid diagrams for the revised architecture; structural
syntax checked with the private Mermaid syntax checker where available. Visual
rendering is checked only where disclosed in PR evidence. The published PR
artifact mirrors these diagrams.

### 12.1 Identity and ownership overview (§1)

```mermaid
flowchart TD
  DOC["Report document .mad"] --> REV["Saved document revision digest for provenance"]
  DOC --> EXDEF["Execution-affecting definition digest"]
  EXDEF --> RUN["Execution or run: execution id and executedAt"]
  PARAM["Typed runtime parameter values and declaration binding"] --> RUN
  CTX["Execution context binding: private local scope"] --> RUN
  RUN --> PUB["Publication commit: publicationId and publishedAt"]
  PUB --> REC["Receipt v3: metadataSha256 and associations"]
  PUB --> GEN["Root and node result generations: row DB and retained map"]
  GEN --> CONTENT["Content identity: whole-file SHA-256 and byte lengths"]
  REC --> CONTENT
  REC --> LAYOUT["Derived layout identity v2: consumed entries and verification class"]
  GEN --> LAYOUT
  DOC --> SNAP["Future explicit historical snapshot: definition revision and provenance"]
  GEN --> SNAP
  LAYOUT --> SNAP
  CTX -.->|"not portable, keys excluded"| SNAP
```

### 12.2 Publication commit, lock discipline and failure states (§4)

```mermaid
flowchart TD
  A["Stage generation files and maps with publicationId markers under staging lease"] --> B["Close all writer handles and fsync row and map files"]
  B --> C["Outside publication lock: stream SHA-256 and lengths, prepare receipt template without final publishedAt or checksum"]
  C --> D["Acquire short publication lock and revalidate lease, identities, definition, parameters, context, supersession, capabilities"]
  D -->|"precondition or pre-commit failure or cancel"| X["Old receipt remains authoritative, clean staged generation, report not committed"]
  D --> E0["Finalize publishedAt and metadataSha256, write and fsync small prepared receipt"]
  E0 --> E["Atomic rename of prepared receipt over generation.json, fsync receipt and parent directory"]
  E -->|"rename failed"| X
  E -->|"rename succeeded, durability confirmation failed or cancelled after rename"| U["Outcome unconfirmed or possibly committed, keep both generations and evidence, inspect current receipt on retry or restart"]
  E -->|"confirmed"| F["Committed: receipt is authoritative, install memory result"]
  F --> G["Post-commit maintenance after revalidating current publicationId: stable map, format marker, prune, telemetry cleanup"]
  G -->|"maintenance fails"| H["Commit remains committed, success with maintenance warning, reconcile later"]
  G -->|"maintenance succeeds"| I["Success, auxiliaries consistent"]
```

### 12.3 Verified-result ownership and pathname replacement (§3)

```mermaid
flowchart LR
  SEL["Reader selects entry under lock and acquires pins"] --> META["Metadata and structure validation"]
  META --> VERIFY["Open verified row and map descriptors and stream SHA-256"]
  VERIFY --> MATCH{"Digest and length match"}
  MATCH -->|"no"| BAD["Content invalid: refuse entry and preserve destination"]
  MATCH -->|"yes"| MAP["Parse retained map from verified buffer and check marker associations"]
  MAP --> CONN["Connection factory opens connections bound to verified descriptor or verified snapshot"]
  CONN --> IDCHK{"File identity matches verified descriptor before any read"}
  IDCHK -->|"no, including pathname replaced by same-size database"| BAD
  IDCHK -->|"yes"| READ["Rows through owned connections and enumerators while pins and epoch hold"]
  READ --> BOUND["Fresh verification at export, print, reviewed export and full read boundaries"]
  BOUND -->|"late failure"| BAD
```

### 12.4 Verification states and delivery gates (§6)

```mermaid
flowchart TD
  D["Discovered: no readiness claim"] --> M["Metadata validated: declared count only, no available claim"]
  M --> S["Structure validated: available true, observed rowCount, content unchecked"]
  S --> C{"Data or export operation"}
  C -->|"metadata or summary only"| OUTM["Report content unchecked and rows not-read"]
  C -->|"consumption requested"| V["Content verifying over verified descriptors"]
  V -->|"mismatch, damage, cancel"| FAIL["Refuse or cancel: no row output, no destination change"]
  V -->|"content verified"| GATE{"Delivery channel"}
  GATE -->|"file destination"| ATOMIC["Stage complete output then atomic replace after final checks"]
  GATE -->|"atomic stdout JSON or buffered serve"| BUF["Spool or buffer complete output, emit after success"]
  GATE -->|"streaming stdout or terminal"| STREAM["Emit after initial verification, late failure aborts with nonzero result, delivered bytes cannot be withdrawn"]
```

### 12.5 Compatibility, context and historical decisions (§2, §8)

```mermaid
flowchart TD
  R["Read publication receipt"] --> V{"Receipt exists and version supported"}
  V -->|"unknown future"| UNSUP["Unsupported: refuse, no legacy fallback"]
  V -->|"v3"| META{"Metadata, associations, definition, parameters, context valid and compatible"}
  META -->|"no: corrupt or invalid"| INV["Incomplete or invalid: refuse, preserve evidence, never legacy"]
  META -->|"context mismatch"| CTX["Context incompatible: refuse automatic rows, explicit refresh or share only"]
  META -->|"yes"| VER["Structure and content verification per state model"]
  V -->|"v1 or v2"| HIST["Unverified historical: labelled read-only, explicit opt-in for rows, unattended refuses"]
  V -->|"no receipt"| LEG{"Modern marker or retained modern map present"}
  LEG -->|"yes"| INV
  LEG -->|"no"| LEGACY["Genuine legacy or stripped-all ambiguity: labelled read-only recovery, explicit acknowledgement, unattended refuses"]
  VER -->|"verified"| OK["Content verified rows allowed under ownership contract"]
  VER -->|"failed"| INV
```

---

## 13. Non-authorization

This document records proposed architecture, design, register updates and
bounded private research from an independent review reconciliation. It does not
authorize production source, test, persistent format, public API, UI,
dependency, CI, script, AGENTS.md, skill or `TODO.md` changes; it does not
authorize R1.0D/R1.0E implementation, snapshot design/implementation,
centralized service work, compatibility baseline adoption, issue creation or
merge. Register entries recorded alongside it are findings/follow-ups and
proposed coverage, not remediation instructions. All owner/Engineering
Director directions are provenance; every specific schema/field/policy remains
a proposal awaiting approval unless explicitly recorded as already approved in
the authoritative records.
