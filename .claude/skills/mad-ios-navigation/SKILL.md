---
name: mad-ios-navigation
description: "Use for UIKit Designer nested scrolling, gesture priority, zoom, automatic sizing, Viewer page scrubbing and interactive paging regressions."
---

# UIKit navigation

Identify the screen first. Keep Viewer navigation changes local to Viewer. A common report engine does not require identical native gesture handling. Preserve Designer interaction unless Michael explicitly authorizes a change.

## Designer

- MADDesignerScrollView owns outer pan and zoom. Its MADDesignerLayoutDesignView container is the zoom target. Preserve fit, automatic resizing, pinch zoom and the one-finger double-tap zoom cycle, including wraparound. Check transitions between zoom levels and the return from another tab.
- MADDesignerSectionView is a collection view. Preserve scrolling within overflowing sections, the ability to reach adjacent sections, and the existing size invalidation path as elements change. Check both axes where supported and both ends of a long section.
- Gesture priority is intentional. The outer pan and pinch wait for corresponding element recognizers to fail. Single taps defer to double taps. Inspect the controller, its collection-view category and section delegate together before touching recognizer dependencies. Avoid global gesture policies.
- Preserve element selection, move, resize, long press, popover placement and hit testing at different scales. Zooming and browsing alone must not alter saved element geometry or trigger source reads.

## Viewer

- Trace MADPageSlider through its delegate to MADViewerController. Keep right-edge scrubbing, page swipes and page zoom separate from Designer gestures. Preserve rapid live navigation, correct terminal page and accessibility. Check empty, single, small and very large reports, rotation, cancellation and exact endpoints. Distinguish zero-based indices from one-based visible numbers.
- Keep pending navigation bounded and prevent stale work from replacing the latest selection. Measure actual interactive frame pacing separately from layout lookup and offscreen drawing. Follow mad-performance for comparable builds and mad-verify for platform gates.
- Operation ownership and Viewer UI state are main-thread confined. Validate ownership again on main at the actual UI mutation, after any async dispatch in progress, error, display-active, page-controller or status-label paths—not only on the operation thread before dispatch. A superseded or cancelled operation must not mutate pages, controls, errors, progress, page counts, refreshing state or success indication; document replacement and controller removal (`setDocument:`, `willMoveToParentViewController:nil`) invalidate ownership immediately. A just-finished operation remains eligible only for queued terminal callbacks until a newer operation of either family takes ownership; clear terminal grace on new ownership, cancellation, replacement or dismissal. `completedSuccessfully` is YES only after an error-free, non-cancelled finish.
- Preserve zoom across page swaps: a replacement page controller may not have loaded or laid out its scroll view yet, so carry the visible scroller's zoom/viewport or the page attributes' intended values rather than reading zero/default from an unloaded view.

## Regression proof

Before changes affecting gestures or shared layout, capture a short baseline on a disposable grouped report with overflowing detail and adjacent sections. Repeat the same sequence after changes with the same simulator and viewport. Use real touch paths where feasible. Programmatic offsets alone cannot establish gesture arbitration.

1. Pan the outer document, then scroll an overflowing section to its last element and back. Continue to adjacent sections. Repeat while zoomed.
2. Pinch and double-tap on clear space. Select and manipulate an element, then undo. Check sizing after content changes and rotation. Switch Designer → Viewer → Designer and compare zoom and position with baseline.
3. In Viewer, swipe and scrub rapidly in both directions, release outside the track, then zoom and switch tabs. Check the destination, visible page and status agree. Verify no residual callbacks or gesture interference.
4. For visible-page acceptance, record the requested page index before invoking navigation separately from the delivered navigation result, installed visible page-controller identity and page number, the page actually drawn in its windowed page view, final status-label and slider agreement, and the time from final input through queued-work drain. Requested-index callback equality alone does not prove the visible page changed correctly. Keep display-link cadence, navigation requests, completed navigation, drawing and presentation distinct; fixed sleeps in a benchmark can dominate first-display timing, so measure phases directly when investigating variance.

For a Viewer-only change, keep Designer production files untouched and run a focused interaction smoke check. Record existing differences separately. Report actual coverage and skips.

## Source anchors

- `MADDesigner/Source/MADDesignerScrollView.m` — `handleTapDoubleGesture:`
- `MADDesigner/Source/MADDesignerViewController.m` — `viewForZoomingInScrollView:`
- `MADDesigner/Source/MADDesignerViewController+CollectionView.m` — `requireGestureRecognizerToFail:panGesture`
- `MADDesigner/Source/MADDesignerViewController+CollectionView.m` — `requireGestureRecognizerToFail:pinchGesture`
- `MADDesigner/Source/MADDesignerSectionView.m` — `invalidateIntrinsicContentSize`
- `MADDesigner/Source/MADViewerController.m` — `isCurrentOperation:`
- `MADDesigner/Source/MADViewerController.m` — `isCurrentDeliveryOperation:`
- `MADDesigner/Source/MADViewerController.m` — `operationDidFinish:`
- `MADDesigner/Source/MADViewerController.m` — `finishReload:`
- `MADDesigner/Source/MADViewerController.m` — `moveToPageAtIndex:`
- `MADDesigner/Source/MADOperationRefreshReload.m` — `completedSuccessfully`
- `MADDesigner/Source/MADDocumentPageController.m` — `viewDidLoad`
- `MADDesigner/Source/MADDocumentPageController.m` — `viewDidLayoutSubviews`
- `MADDesigner/Source/MADPageSlider.m` — `setNumberOfPages:`
