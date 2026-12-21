# Visible-page aggregate scheduler

This record covers the Stage 3E.3B.4 visible-page scheduler for the ordinary
UIKit Viewer and the shared engine seams it uses. It follows the bounded C3
proposal without changing headless, CLI, WPF/serve, print or export semantics.
**Status:** Merged in PR #135 at master `e53dd9c02` (fix commit `75ffc2d6c`);
`BUG-068` is fixed and moved to `BUGS_FIXED.md`; `DEBT-015` remains open for the
measured serial-worker cancellation/prioritization trade-off.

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
  required value. The general exact-value LRU holds 64 entries, while keys
  requested by the current visible page are protected from displacement until
  the page changes (and trimmed to 64 then), so a page with more than 64 distinct
  eligible keys settles once instead of evicting and re-evaluating its own
  values in a loop. Changing the visible page drops pending keys for the previous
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
- `MADReportPageView` participates in visible-page scheduling only while attached
  to a window; a detached/offscreen page view draws synchronously and cannot set
  the visible page index, enter the deferral bracket or take ownership from the
  onscreen page.
- Viewer lifecycle invalidation happens before the newly reloaded page is
  installed (`-finishReload:`), not again when the parent refresh/reload
  operation later delivers its terminal notification; invalidating after the new
  page's first draw discarded the visible page's own accepted value and stranded
  it on the placeholder. If a refresh fails after invalidating pending work on an
  unchanged visible page, `-setDisplayActive` redraws that pending page so it
  re-requests its aggregates. Shared JSON-report, HTML, HTML-flow and PDF
  exporters preserve and restore an already-open document's live formatter
  layout after their preview pass (`BUG-068`) so an in-process export does not
  repaginate the Viewer.
- Worker execution runs on the global serial queue using immutable copies of the
  aggregate inputs. It opens a private `MADHeadlessDocument` from the document's
  saved file URL, resets/loads its materialized cache, verifies the current
  result identifier equals the pinned generation, pins that result, calls the
  shared `dataForRows:...error:` path and unpins it. One private offline document
  session is reused across the visible page's compute blocks for the same saved
  file and pinned generation (opened once instead of once per placement; replaced
  when the URL or generation changes and released with its sessions), avoiding
  repeated per-key headless-document opens while keeping the document's own
  renderer/table untouched. It never refreshes, acquires credentials, mutates the
  Viewer/document renderer or shares a mutable SQLite connection; no provider
  connection owned by another operation is interrupted.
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
`MADVisiblePageAggregateSchedulerTests` (9 tests, 0 failures on Apple Debug):
single active slot and global cross-session bound, coalescing, multiple values
completing in order, navigation away dropping old pending work and rejecting
stale delivery, context/generation change rejecting stale values and clearing
cached data, deferral/visibility gating and invalidation, cached failure without
re-evaluation, the 64-entry cache bound, visible-page key protection beyond 64
keys without an eviction/re-evaluation loop (63, 64, 65 and 200 keys), heartbeat and
cost measurements. Live Release simulator acceptance on iPhone 17 Pro simulator
UDID `94952340-7629-4EBB-BBD3-6FEE068793B8` against the real 331,603-row ledger
fixtures exercised the production UIKit Viewer and SQLite aggregate path:

- `sched_stress` (6,659 pages; nested groups, duplicate placements, page/group/
  report aggregates): page-one report-header aggregate showed accessible
  `Calculating…` feedback after 2.95 ms loop time and completed to exact
  `83728901.1800`; final page showed pending feedback at 7.97 ms loop time, rendered 13 aggregate
  placements matching the independent oracle multiset
  (`262217.2500, 456.0300, 1307605.3600, 5181, 20314.8000 x2, 83728901.1800 x2,
  252.4974, 1.0000, 899.9100, 331603.0000, 1658015`), worker ran off the main
  thread on `com.everydayapps.mad.visible-page-aggregate`, 10 accepted deliveries
  (0 discarded), and the formatter was restored to 6,659 pages after pending-time
  JSON-report/HTML exports. Pending-time exports/print/thumbnail contained no
  placeholder and complete values.
- `agg_both` (7,541 pages): the unmatched synchronous final-page draw on the main
  thread took 520 ms draw / 527 ms settle; the scheduler showed pending feedback
  at 17 ms loop time, delivered exact `1307605.36` and `83728901.18` with the
  last pixels drawn at 511 ms (2 evaluations, 3 page draws), max main heartbeat
  gap 14.6 ms, main-thread CPU 0.031 s, process CPU 0.53 s; offscreen detached
  draw, zoom 2.0/offset `{37,118}`, and rotation left the visible page settled
  with 0 discarded deliveries.
- `agg_both` lifecycle: navigating away at 2.2 ms discarded the in-flight value
  and re-evaluating on return settled with exact values; reverse/near-end slider
  scrubs settled on the final page; production refresh during pending published a
  new generation, discarded the stale value and settled the refreshed page;
  replacing the document with `agg_group` moved to a new scheduler, discarded the
  old page value and rendered only `1307605.3600`; dismissal discarded pending
  work and accepted nothing further; removing the saved file made the page show
  `Could not render the report. The aggregate could not be calculated.` with
  alert/status error (not stranded pending), and restoring the file plus refresh
  recovered exact values; two simultaneous documents each ran their own scheduler
  and delivered exact values independently. Dirty-unsaved and scheduler-detached
  synchronous paths produced no placeholder and exact values (0 scheduler
  evaluations).
- `sched_stress` immediate-navigation measurement: with 10 distinct final-page
  aggregates and the single serial worker, first pending feedback was observed at
  6.7 ms, the first accepted value at 263 ms and all 10 values by 1,488 ms, with
  the final page drawn at 1,498 ms; max heartbeat gap 13.2 ms, p95 11.5 ms,
  main-thread CPU 0.048 s, process CPU 1.55 s. The extra wall time over the
  matched synchronous draw reflects the private offline document preparation and
  exact-decimal table scans; the UI remains responsive and the page shows
  progressive exact values. This measured trade-off (including head-of-line
  blocking of the single global worker by an obsolete query, which is not
  interrupted mid-statement) is recorded for owner review.
- Screenshots and a short simulator recording are retained in the private
  evidence directory; the recording covers pending/completed navigation,
  cancellation/replacement and failure/recovery. The simulator is not a physical
  device; no battery or thermal claim is made.
