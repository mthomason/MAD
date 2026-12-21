//
//  MADVisiblePageAggregateScheduler.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Visible-page scheduler for expensive report-scope and group-scope SQL
//  aggregates.  The ordinary synchronous render paths (headless, CLI, print,
//  export and non-visible page reads) never consult a scheduler and stay
//  unchanged.  A Viewer render session may attach one scheduler to the
//  document's render data source and bracket the visible page's draw with
//  -beginDeferral/-endDeferral (via MADDocumentPageController and
//  MADReportPageView): while a visible page is being drawn, an expensive
//  aggregate whose value is not already cached returns
//  MADVisiblePageAggregatePending and is evaluated by one global serial worker
//  queue on a private offline pinned document.  Completion is delivered on the
//  main thread only when the generation/layout context, visible page and
//  request token still match; stale completions are ignored (the exact value is
//  retained only for the matching context cache).
//
//  Ownership is one scheduler per render session; all state methods are main
//  thread only.  The compute block runs on a worker queue and must capture only
//  immutable inputs and its own private read-only handle; completion blocks run
//  on the main queue.
//

#ifndef MAD_MADVisiblePageAggregateScheduler_h
#define MAD_MADVisiblePageAggregateScheduler_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Sentinel returned from the render data source while an aggregate value is
/// pending.  It is never a numeric or text value; page elements render an
/// explicit localized pending state for it instead of formatting a fabricated
/// zero/NULL.
@interface MADVisiblePageAggregatePending : NSObject <NSCopying, NSSecureCoding>
+ (instancetype)pendingAggregate;
@end

typedef NS_ENUM(NSInteger, MADVisiblePageAggregateStatus) {
	/// The request was not eligible (scheduler inactive, deferral not active,
	/// different page/context, or unsupported value): the caller must evaluate
	/// synchronously.
	MADVisiblePageAggregateStatusNotScheduled = 0,
	/// The value is queued or running; render the explicit pending state and
	/// redraw when the delivery handler fires.
	MADVisiblePageAggregateStatusPending = 1,
	/// The exact typed value is ready in @c outValue.
	MADVisiblePageAggregateStatusReady = 2,
	/// Evaluation failed; @c outError holds the failure to display.
	MADVisiblePageAggregateStatusFailed = 3,
};

/// Computes one aggregate value on the worker queue.  It must not touch renderer,
/// UI or shared mutable document state; a private read-only document pinned to
/// the same generation is the intended handle.  Return an immutable/copyable
/// value or nil with @c error set.
typedef id _Nullable (^MADVisiblePageAggregateComputeBlock)(NSError * _Nullable __autoreleasing * _Nullable error);

/// Called on the main thread when the active worker operation finishes.
/// @c accepted is NO when navigation, context/generation change, cancellation,
/// replacement or dismissal made the completion stale; callers must not redraw
/// or publish stale values when it is NO.
typedef void (^MADVisiblePageAggregateDeliveryBlock)(NSUInteger pageIndex,
													 id<NSCopying> key,
													 id _Nullable value,
													 NSError * _Nullable error,
													 BOOL accepted);

@interface MADVisiblePageAggregateScheduler : NSObject

- (instancetype)init NS_DESIGNATED_INITIALIZER;

/// Main-thread identity of the current render context (generation identifier,
/// render node, definition revision and page geometry).  A change invalidates
/// cached and pending values; completion is checked against it at delivery.
/// Nil/empty is a valid single context.
@property (nonatomic, copy, nullable) NSString * _Nullable (^contextProvider)(void);

/// Main-thread callback for completion delivery (accepted or stale).  Set by the
/// Viewer render session; tests may inspect completions through it.
@property (nonatomic, copy, nullable) MADVisiblePageAggregateDeliveryBlock deliveryHandler;

/// The currently visible zero-based page index.  Changing it drops pending
/// requests for the previous page and marks an active request obsolete while it
/// still occupies the single active slot until its worker finishes.
- (void)setVisiblePageIndex:(NSUInteger)pageIndex;

/// Main-thread draw deferral bracket.  Requests are only scheduled while the
/// deferral depth is positive, which confines pending placeholders to the
/// Viewer's visible page draw and keeps print/export/thumbnail/off-page reads
/// synchronous.  Balanced begin/end pairs are required.
- (void)beginDeferral;
- (void)endDeferral;
@property (readonly, nonatomic) NSUInteger deferralDepth;

/// Cancel pending work and cached values for the current context and reject any
/// in-flight completion.  The worker's own query is not interrupted mid-flight;
/// its result is discarded when it completes (the worker owns its private
/// connection and never interrupts another operation's connection).
- (void)invalidate;

/// Requests, coalesces or retrieves one exact aggregate value key.
/// @c key must be immutable/copyable and equality-compatible with the render
/// aggregate cache key (function, field, scope, group/page identity, generation,
/// layout context).  @c computeBlock is invoked at most once for a given key in
/// the current context while active/pending; repeated requests coalesce.
- (MADVisiblePageAggregateStatus)requestValueForKey:(id<NSCopying>)key
										  pageIndex:(NSUInteger)pageIndex
									   computeBlock:(MADVisiblePageAggregateComputeBlock)computeBlock
										   outValue:(id _Nullable __autoreleasing * _Nullable)outValue
										   outError:(NSError * _Nullable __autoreleasing * _Nullable)outError;

/// Same request against the scheduler's current visible page index (the form
/// used by the render data source while a visible page draw is deferred).
- (MADVisiblePageAggregateStatus)requestValueForKey:(id<NSCopying>)key
									   computeBlock:(MADVisiblePageAggregateComputeBlock)computeBlock
										   outValue:(id _Nullable __autoreleasing * _Nullable)outValue
										   outError:(NSError * _Nullable __autoreleasing * _Nullable)outError;

/// Looks up a cached exact value/failure without scheduling.  Returns Ready,
/// Failed or NotScheduled (cache miss/inactive context).
- (MADVisiblePageAggregateStatus)lookupValueForKey:(id<NSCopying>)key
										 outValue:(id _Nullable __autoreleasing * _Nullable)outValue
										 outError:(NSError * _Nullable __autoreleasing * _Nullable)outError;

/// YES when the visible page has an active or queued value for the current
/// context.  Used to keep pending pages from producing thumbnails or being
/// treated as settled content.
@property (readonly, nonatomic) BOOL hasPendingWorkForVisiblePage;

/// YES when no worker operation is active and no pending keys remain.
@property (readonly, nonatomic) BOOL idle;

/// Diagnostics for tests/diagnostics; not used by production logic.
@property (readonly, nonatomic) NSUInteger activeRequestCount;
@property (readonly, nonatomic) NSUInteger pendingKeyCount;
@property (readonly, nonatomic) NSUInteger cachedValueCount;
@property (readonly, nonatomic) NSUInteger peakPendingKeyCount;
@property (readonly, nonatomic) NSUInteger totalEvaluationCount;
@property (readonly, nonatomic) NSUInteger completedEvaluationCount;
@property (readonly, nonatomic) NSUInteger acceptedDeliveryCount;
@property (readonly, nonatomic) NSUInteger discardedDeliveryCount;
@property (readonly, nonatomic) BOOL lastEvaluationRanOnMainThread;
@property (readonly, nonatomic, copy) NSString *lastWorkerQueueLabel;

@end

NS_ASSUME_NONNULL_END

#endif /* MAD_MADVisiblePageAggregateScheduler_h */
