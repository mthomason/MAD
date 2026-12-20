# Visible-page aggregate scheduler

This record covers the Stage 3E.3B.4 visible-page scheduler for the ordinary
UIKit Viewer and the shared engine seams it uses. It follows the bounded C3
proposal without changing headless, CLI, WPF/serve, print or export semantics.

## Platform coverage and behavior

- **UIKit Viewer (iOS/iPadOS).** `MADViewerController` owns one
  `MADVisiblePageAggregateScheduler` per document/render session and attaches it
  to the document's `MADDocumentRenderDataSource`. `MADReportPageView` brackets
  each visible page draw with the scheduler's deferral bracket and sets the
  visible zero-based page index; `MADDocumentPageController` exposes the
  scheduler and reports the pending state to accessibility.
- **Headless, CLI, WPF/serve, AppKit, print and export.** These paths have no
  scheduler attached (or draw outside the Viewer's deferral bracket), so every
  aggregate is evaluated synchronously as before. Headless exports and
  regression suites retain byte-identical results; no per-row logging or
  process-wide switches are added.
- **Requirements for deferral.** Only report-scope and section-scope SQL
  aggregates over a result with at least
  `scheduledAggregateRowThreshold` rows (default 10,000) are eligible. Page-scope
  aggregates, in-memory First/Last and smaller results stay synchronous.
  Eligibility also requires a verified result that is not stale for a query
  change and a clean saved document; otherwise the data source falls back to
  synchronous evaluation. The scheduler does not precompute hidden pages,
  thumbnails or report-wide values.

## Bounded ownership, coalescing and cancellation

- One scheduler belongs to one render session and one document/generation
  context. At most one worker operation is active per scheduler, and a static
  serial `dispatch_queue` bounds the total active work across all sessions to
  one compute at a time.
- Requests are keyed by the existing render aggregate cache key (generation,
  query/node, table, column, function, scope, group keys/types/order, page
  membership and sort sensitivity), so identical placements coalesce and exact
  typed values are cached independently of later per-placement formatting.
- While the visible page is drawn, its distinct pending keys are queued in
  order; a request never runs twice concurrently or duplicates an active/pending
  key. A visible page with several distinct aggregates eventually completes every
  required value. Changing the visible page drops pending keys for the previous
  page and marks the active operation obsolete without starting a second active
  operation; a newer visible page's latest keys wait for the single slot, so
  there is no unbounded per-cell task list and no starvation of the current page.
- Changing the render context (result generation, render node, store edit
  revision, page geometry or stale/verified state) or calling `invalidate`
  (refresh start, reload finish, document replacement, dismissal, memory
  lifecycle) clears cached values and pending keys and increments the epoch.
  Completion is delivered on the main thread only when the captured context,
  epoch, visible page and request sequence still match; stale values are
  discarded and never stored or delivered to the Viewer. Failures are cached and
  delivered to the main thread so the next draw shows the structured render
  error rather than a fabricated value.
- Worker execution runs on the global serial queue using immutable copies of the
  aggregate inputs. It opens a private `MADHeadlessDocument` from the document's
  saved file URL, resets/loads its materialized cache, verifies the current
  result identifier equals the pinned generation, pins that result, calls the
  shared `dataForRows:...error:` path and unpins it. It never refreshes, acquires
  credentials, mutates the Viewer/document renderer or shares a mutable SQLite
  connection; no provider connection owned by another operation is interrupted.
  Limitation: an in-flight worker SQLite query is not aborted mid-statement when
  the user navigates away; its result is discarded at delivery and the single
  global worker slot bounds waiting. This is recorded explicitly for owner review.

## Presentation and final-content guarantees

- `MADDocumentRenderDataSource` returns the `MADVisiblePageAggregatePending`
  sentinel while a value is pending (only inside the active visible-page draw).
  `MADPrintPageElementAggregate` renders the localized `Calculating…` text in
  the element's existing frame rather than formatting the sentinel as zero/NULL;
  the line geometry is unchanged. `MADReportPageView` exposes
  `hasPendingAggregate`; VoiceOver reads the localized pending value through
  `accessibilityValue`/`accessibilityPageContent`. The pending page is not
  treated as settled.
- On accepted delivery the Viewer redraws only the matching visible page (with an
  accessibility layout-changed notification); the data source stores the exact
  result in its prepared cache and the final page renders the real value. A page
  with pending values skips thumbnail capture; after final delivery the redraw
  regenerates the thumbnail from completed content.
- Print, PDF/HTML/JSON/CSV/flow exports and headless page walks draw outside the
  Viewer deferral and therefore receive complete synchronous values or an
  explicit failure; pending text never enters an exported artifact. Thumbnails
  are only generated from a draw with no pending values.
- Final-page identity, pinch zoom, scroll offsets, scrubber state and nested
  Designer scrolling are unchanged; the scheduler only defers aggregate reads
  during the existing page draw and redraws the same page view when a value is
  accepted.

## Evidence and limits

Deterministic barrier/race coverage is in
`MADVisiblePageAggregateSchedulerTests` (8 tests, 0 failures on Apple Debug):
single active slot and global cross-session bound, coalescing, multiple values
completing in order, navigation away dropping old pending work and rejecting
stale delivery, context/generation change rejecting stale values and clearing
cached data, deferral/visibility gating and invalidation, cached failure without
re-evaluation, and the 64-entry exact-value cache bound. The same test suite
measures a 400 ms worker compute against a 10 ms main-run-loop heartbeat:
first pending feedback was observed in 0.010 ms, the accepted value delivered at
400.045 ms, heartbeat count 39 with a 12.161 ms maximum gap, one evaluation for
duplicate requests, and 1.560 ms main-thread CPU; navigating away while pending
returned in 0.001 ms, the stale completion was observed and rejected at 0.023 ms
(`staleAccepted=0`), and the newer page request was accepted. The iOS MAD Viewer
scheme builds with the UIKit integration (`BUILD SUCCEEDED`) and the Linux
full source build/tests passed (135 tests, 0 failures, 9 expected `NEED`). No
live production UIKit simulator timing, screenshots or physical-device battery
claim is made for this candidate; the prior C3 prototype measured a ~456 ms
background real-SQLite aggregate scan on the 331,603-row ledger fixture with a
maximum main-thread heartbeat gap of ~11 ms and navigation away returning in
~1 ms, and the production scheduler retains the bounded ownership and main-thread
delivery safeguards described above.
