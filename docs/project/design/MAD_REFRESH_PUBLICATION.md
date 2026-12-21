# Refresh publication, cancellation commitment and telemetry

**Status:** implemented in `MADOperationRefresh.m`, `MADDocumentDataProtocol.h`,
`MADocument.m`, `MADHeadlessDocument.m` and `MADRefreshTelemetry.{h,m}`.
This record states the contract the refresh operations expose and the rules
the Viewer, CLI, tests and harness rely on. Stage 3C notes on shared
publication locks/pins, strict receipts and parameter identity are recorded in
§6; the CLI receipt and publication implementation remains the
`MADCLIGenerations`/`MADCLIPublication` layer (or the shared publication service
once its integration lands).

## 1. One commit point

Every refresh stages into its own generation (UUID-named row table and column
map) and leaves the previous generation (`G1`) as the document's
`currentResult` until publication commits.  Publication is
`-publishPendingResult:installingNodeResults:refreshTelemetry:error:`, whose
commit point is the overridable
`-writePublishedColumnMapData:toURL:error:` call that atomically replaces the
document's stable column map with the staged generation's map.

For a composed report the commit installs the root result, the per-node
results dictionary and the publication telemetry together under the
document's publication lock.  Readers see either all of `G1` (root, nodes,
telemetry) or all of `G2`; a failed publication leaves every `G1` part
untouched.  The previous `publishPendingResultWithError:` and a separate
`setNodeResults:` remain for compatibility, but the refresh operations use the
atomic form.

`publishPendingResult:` accepts only the document's current staged result.  If
another refresh staged a newer result while an old refresh was preparing, the
old publication is refused with `MADOperationRefreshErrorStale` and the newer
staging is left alone.  `discardPendingResult:(MADDataResult *)` detaches and
removes only the staged result it is given.

## 2. Cancellation versus publication

Each refresh operation owns a small `MADRefreshCommitGate` protected by a lock
that is held only for state transitions — never across database calls, file
I/O or callbacks.

| Moment of `-cancel` | Gate outcome | Operation result | Document state |
|---|---|---|---|
| Before the commitment decision | Cancellation wins | Finishes once with one `MADOperationRefreshErrorCancelled` error (`isCancelled == YES`); `cancelledBeforeCommit == YES`; `lateCancellationIgnored == NO` | Staged root/intermediates removed; `G1`, its node results and telemetry kept; no `G1` means `currentResult` stays `nil` |
| At/after the commitment decision (during or after `writePublishedColumnMapData:`) | Late cancel ignored | Publication reports its own outcome: success with no errors (`isCancelled == NO`, `lateCancellationIgnored == YES`), or the publication failure error | A successful commit exposes `G2` root, nodes and telemetry; a failed commit keeps `G1` |

The commitment decision is the overridable operation method
`-commitStagedPublicationWithError:`: its superclass implementation enters the
gate (which atomically rejects a pending cancellation and marks the commit
reached) before calling the document publication.  A test subclass or swizzle
may pause at that method's entry to exercise cancellation-before-commit,
or inside the document's `writePublishedColumnMapData:toURL:error:` override to
exercise late cancellation during/after the commit.  These are ordinary
overridable methods; there is no environment-triggered fault injection in the
produced engine.

State transitions of an operation: `Initialized -> Pending ->
EvaluatingConditions -> Ready -> Executing -> Finishing -> Finished`.  Inside
`Executing` the refresh is either preparing/fetching/composing (cancellable) or
committing (cancellation late and ignored).  `-finish:` is called once after
all owned cleanup completes.

## 3. Cleanup ordering and surfaces

No refresh helper calls `-finish`.  Leaf and composing helpers return their
error/cancellation status to the top-level `execute`, which:

1. closes and removes every intermediate leaf/composer table it created,
2. discards only the staged root it owns (if any), closing its handles and
   removing its staged row and column-map files,
3. records cleanup failures separately in `cleanupErrors` and appends them
   after the primary error in `errors`, so cleanup never hides the original
   outcome,
4. closes the commit gate and finishes once, notifying observers after the
   filesystem work is complete.

A pre-execute cancellation (cancelled while pending) cleans the staged result
owned by its `MADOperationRefreshInitializeMainDataTable` dependency before
finishing.

## 4. Refresh telemetry

`MADRefreshTelemetry` is an immutable value attached to every result of a
successful refresh (`MADDataResult.refreshTelemetry`); the root and all
per-node results of a composed refresh share the same object.  It is also
written beside the derived cache as `<generation>.telemetry.json` (not in the
portable `.mad` document) before the publication commit and removed if the
publication fails, so a published generation always has its sidecar.  The
sidecar records the publication's child generation identifiers so a reopened
or pinned node generation recovers the producing refresh's details, and
`refreshTelemetryForResult:` loads it.  A malformed or generation-mismatched
sidecar is ignored; a result with no verified telemetry reports none.

Collected while the refresh runs, from executed source fetches only:

* **Live databases queried** — distinct external database identities queried
  successfully for data: network identities are canonical driver + host +
  port + database (host is case-folded; usernames/passwords are not part of
  the identity, so multiple roles or queries on one database count once, while
  different databases on one server count separately); external SQLite files
  are identified by their standardized path and distinguished from network
  databases.  Metadata probes and internal composing workspaces are never
  recorded.
* **Rows received** — the rows delivered by each successful contributing leaf
  fetch, before local joins, filters and aggregation.  A shared node executes
  and counts once; independent repeated fetches each count once; internal
  composing reads, failed retries and discarded attempts are excluded.
* **Report rows** — a property of the selected node's logical result
  (`MADDataResult.numberOfRows`) before pagination; it is never inferred from
  layout sections or elements.  Pages are the rendered page count.
* **Timings** — `sourceExecutionSeconds` sums leaf statement execution
  durations (excluding connection setup); `localCompositionSeconds` sums
  composing-node execution durations; `totalRefreshSeconds` is the wall time
  from refresh start to the commit.  Rendering time is measured separately by
  the Viewer and none of these times is labelled network time.

## 5. Externally observable result

* Success: `document.refreshed == YES`, `currentResult` is the new generation
  with telemetry, composed `nodeResults` match it, `pendingResult == nil`, and
  the sidecar describes the same generation.
* Pre-commit cancellation: exactly one cancellation error in `errors`
  (domain `com.everydayapps.operation.refresh`, code 6, `E_CANCELLED`),
  `isCancelled == YES`, previous result and node results unchanged, no new or
  staged cache files left behind.
* Late cancellation on a committed publication: no error, `isCancelled == NO`,
  `lateCancellationIgnored == YES`, `G2` published.
* Publication failure: the publication error (plus any cleanup error after it)
  in `errors`, `G1` and its node results/telemetry unchanged, staged files
  removed, retry can publish `G2`.

## 6. Stage 3C publication identity, receipts and parameters

The engine refresh contract above is unchanged for ordinary, composed and
revision-5 MADQL documents; MADQL document refresh executes the stored definition
and stages/publishes through the same result and telemetry contract. The shared
publication layer (being integrated concurrently) adds durable pins, staging
locks and namespace canonicalization while preserving the documented guard
rules. At the receipt/identity level:

* **Receipt versions.** Unparameterized documents emit and read receipt
  **version 1** for compatibility. A document that declares parameters uses
  receipt **version 2** (§7.3 of `MADQL_PERSISTENCE.md`):
  `parameterDeclarationDigest` is the lowercase 64-hex SHA-256 over canonical
  declaration rows (order, decoded name, type/precision/scale/nullability), and
  `parameterValueFingerprint` is the exact object
  `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`.
  The digest is HMAC-SHA256 over a domain-separated, length-prefixed encoding of
  declaration identity and the canonical typed value (preserving NULL vs empty
  string, zero vs false, decimal scale and temporal distinctions). The HMAC key
  is a random 32-byte per-publication-cache secret stored outside documents and
  receipts; only its SHA-256 `keyId` is recorded. No plaintext runtime parameter
  value is stored in `.mad`, recovery snapshots, publication caches, receipts,
  telemetry or logs.
* **Verification.** Cached reads/exports (`result`, `export --cached`, serve
  node results, reviewed-result pins) pass the caller's effective parameter
  values into verification and recompute the declaration digest and keyed
  fingerprint; a missing/mismatched key, malformed/unknown-scheme fingerprint,
  unknown receipt version, or version-1 receipt read against a parameterized
  document fails closed with `E_GENERATION` and an actionable refresh message.
  A changed parameter value therefore cannot reuse or silently publish an earlier
  generation.
* **Preview promotion.** A parameterized session preview is not a verified
  publication of the saved document until the definition digest, parameter
  declaration digest, value fingerprint and source identities all match the
  intended saved definition and parameters; otherwise the save succeeds without
  promoting the preview and a refresh is required.
* **Cleanup and locking.** Shared lock/staging, retained-map ownership, strict
  receipt validation and prune rules keep the guarantee that a failed or
  interrupted publication leaves the previous valid generation intact; exact
  test outcomes belong to the Stage 3C evidence record, not this design note.

> **Result-integrity boundary (R1.0G, 2026-12-21):** Receipts v1/v2 establish
> identity, definition/parameter binding, column metadata agreement and row-file
> existence/non-zero size; they do not bind row content or validate SQLite
> schema/count against record. The confirmed R1.0 findings (`BUG-073`–`BUG-080`),
> owner-approved directions (D1–D4) and pending receipt v3/verification decisions
> are recorded in [`MAD_RESULT_INTEGRITY.md`](MAD_RESULT_INTEGRITY.md) and
> `DESIGN_ISSUES.md` DESIGN-014/DESIGN-015.
