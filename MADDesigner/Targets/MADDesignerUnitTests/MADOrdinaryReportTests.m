//
//  MADOrdinaryReportTests.m
//  MADDesignerUnitTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Ordinary report lifecycle against real on-disk documents, the shared refresh
//  chain and generated SQLite sources.  Each fixture lives in its own empty
//  temporary directory; no test touches the user's documents or caches.
//

#import <XCTest/XCTest.h>
#include <time.h>

#import <MAD/MAD.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADocumentResult.h>
#import <MAD/MADExecutionDefinition.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQueryGroup.h>

#import <MADFoundation/MADOperationQueue.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MAD/MADActivityItemProviderPdf.h>
#import "MADViewerController.h"
#import "MADViewerController_Private.h"
#import "MADViewerController+PrintingAndExport.h"

@interface MADOperationRefresh (MADOrdinaryTestCommitHook)
- (BOOL)commitStagedPublicationWithError:(NSError * _Nullable * _Nullable)error;
@end

@interface MADocument (MADOrdinaryTestPrivate)
- (MADDocumentExecution *)execution;
- (void)captureCommittedResultIdentity;
@end

@interface MADViewerController (MADOrdinaryTestLoadState)
+ (NSString *)refreshRequiredMessageForLoadState:(MADDocumentPublicationLoadState)state;
@end

/// Representation classes whose headers are not part of the app test bundle's
/// public framework surface; the page walk returns them and exposes these methods.
@interface NSObject (MADOrdinaryRepresentationWalk)
- (NSArray *)allSections;
- (NSArray *)allRows;
- (NSArray *)allLines;
- (nullable NSString *)text;
@end

/// Pauses inside the execution host's pinned-render-result hook, which runs
/// after publish's first pending-identity check and before the publication gate.
@interface MADTestPausedPinDocument : MADocument
@property (atomic, assign) BOOL pauseAtPinnedResult;
@property (atomic, assign) BOOL pausedAtPinnedResult;
@property (atomic, assign) BOOL releasePinnedResult;
@end

@implementation MADTestPausedPinDocument

- (MADDataResult *)pinnedRenderResult {
	if (self.pauseAtPinnedResult && !self.pausedAtPinnedResult) {
		self.pausedAtPinnedResult = YES;
		while (!self.releasePinnedResult) {
			[NSThread sleepForTimeInterval:0.002];
		}
	}
	return [super pinnedRenderResult];
}

@end

/// Publishes through the shared execution directly so a test can replace the
/// generation receipt inside the commit observer, after the commit installed
/// the result but before the old post-gate manifest reread would have run.
@interface MADTestManifestSwapDocument : MADocument
@property (nonatomic, assign) BOOL swapManifestInCommitObserver;
@end

@implementation MADTestManifestSwapDocument

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(MADRefreshTelemetry *)telemetry
					   error:(NSError * __autoreleasing *)error {
	MADPublicationCommitObserverBlock observer = nil;
	if (self.swapManifestInCommitObserver) {
		observer = ^(NSURL *cacheDirectory, NSString * __unused rootGeneration) {
			NSDictionary *external = @{
				@"version": @1,
				@"generation": @"EXTERNAL-REPLACED-GENERATION",
				@"publishedAt": @"2026-12-18T00:00:00Z",
			};
			NSData *data = [NSJSONSerialization dataWithJSONObject:external options:0 error:NULL];
			if (data != nil) {
				[data writeToURL:[cacheDirectory URLByAppendingPathComponent:@"generation.json"]
						 options:NSDataWritingAtomic error:NULL];
			}
		};
	}
	BOOL published = [self.execution publishPendingResult:pendingResult
								   installingNodeResults:nodeResults
										 refreshTelemetry:telemetry
										   validateCommit:nil
											   didCommit:observer
													error:error];
	if (published) {
		[self captureCommittedResultIdentity];
	}
	return published;
}

@end

/// Pauses immediately before the publication commitment boundary.  Tests use
/// this to hold a refresh in flight while issuing a save, Save As, a second
/// document's refresh, or a cancellation without relying on timing guesses.
@interface MADTestPausedRefreshOperation : MADOperationRefresh
@property (atomic, assign) BOOL pausedAtCommit;
@property (atomic, assign) BOOL releaseCommit;
@end

@implementation MADTestPausedRefreshOperation

- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	self.pausedAtCommit = YES;
	while (!self.releaseCommit && !self.isCancelled) {
		[NSThread sleepForTimeInterval:0.002];
	}
	return [super commitStagedPublicationWithError:error];
}

@end

static double MADOrdinaryReportTestMonotonicSeconds(void) {
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) return 0.0;
	return (double)now.tv_sec + (double)now.tv_nsec / 1000000000.0;
}

static NSString * const MADOrdinaryReportTestErrorDomain = @"MADOrdinaryReportTests";

typedef NS_ENUM(NSInteger, MADOrdinaryReportTestErrorCode) {
	MADOrdinaryReportTestErrorFixtureSQL = 1,
	MADOrdinaryReportTestErrorFixtureArchive = 2,
	MADOrdinaryReportTestErrorOpenRejected = 3,
	MADOrdinaryReportTestErrorOpenTimedOut = 4,
	MADOrdinaryReportTestErrorCloseRejected = 5,
	MADOrdinaryReportTestErrorCloseTimedOut = 6,
	MADOrdinaryReportTestErrorRefreshPrerequisite = 7,
};

static NSString * const MADOrdinaryReportTestOperationKey = @"MADTestOperation";
static NSString * const MADOrdinaryReportTestCompletionStateKey = @"MADTestCompletionState";
static NSString * const MADOrdinaryReportTestElapsedKey = @"MADTestElapsed";
static NSString * const MADOrdinaryReportTestLimitKey = @"MADTestLimit";
static NSString * const MADOrdinaryReportTestDocumentStateKey = @"MADTestDocumentState";
static NSString * const MADOrdinaryReportTestPublicationStateKey = @"MADTestPublicationState";
static NSString * const MADOrdinaryReportTestCauseKey = @"MADTestCause";

static NSString *MADOrdinaryReportTestDocumentStateName(UIDocumentState state) {
	if (state == UIDocumentStateNormal) return @"normal";
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	if (state & UIDocumentStateClosed) [parts addObject:@"closed"];
	if (state & UIDocumentStateInConflict) [parts addObject:@"inConflict"];
	if (state & UIDocumentStateSavingError) [parts addObject:@"savingError"];
	if (state & UIDocumentStateEditingDisabled) [parts addObject:@"editingDisabled"];
	if (state & UIDocumentStateProgressAvailable) [parts addObject:@"progressAvailable"];
	NSUInteger known = UIDocumentStateClosed | UIDocumentStateInConflict | UIDocumentStateSavingError |
		UIDocumentStateEditingDisabled | UIDocumentStateProgressAvailable;
	NSUInteger unknown = (NSUInteger)state & ~known;
	if (unknown != 0) [parts addObject:[NSString stringWithFormat:@"unknown(0x%lx)", (unsigned long)unknown]];
	return parts.count > 0 ? [parts componentsJoinedByString:@"|"] : @"normal";
}

static NSString *MADOrdinaryReportTestPublicationStateName(MADDocumentPublicationLoadState state) {
	switch (state) {
		case MADDocumentPublicationLoadStateMissing: return @"missing";
		case MADDocumentPublicationLoadStateLegacy: return @"legacy";
		case MADDocumentPublicationLoadStateVerified: return @"verified";
		case MADDocumentPublicationLoadStateInvalid: return @"invalid";
	}
	return [NSString stringWithFormat:@"unknown(%ld)", (long)state];
}

/// Only error domain and code are reported: localized descriptions can embed
/// user paths or credentials, so they are deliberately never included.
static NSString *MADOrdinaryReportTestSanitizedCauseName(NSError * _Nullable cause) {
	if (cause == nil) return @"none observed";
	NSString *domain = cause.domain ?: @"";
	if (domain.length == 0 ||
		[domain rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\~"]].location != NSNotFound) {
		domain = @"(redacted)";
	}
	return [NSString stringWithFormat:@"domain=%@ code=%ld", domain, (long)cause.code];
}

typedef NS_ENUM(NSInteger, MADOrdinaryReportTestCompletionOutcome) {
	MADOrdinaryReportTestCompletionMissing = 0,
	MADOrdinaryReportTestCompletionSucceeded,
	MADOrdinaryReportTestCompletionRejected,
};

static NSString *MADOrdinaryReportTestCompletionStateName(MADOrdinaryReportTestCompletionOutcome outcome) {
	switch (outcome) {
		case MADOrdinaryReportTestCompletionSucceeded: return @"completed-YES";
		case MADOrdinaryReportTestCompletionRejected: return @"completed-NO";
		case MADOrdinaryReportTestCompletionMissing: return @"missing-by-deadline";
	}
	return @"missing-by-deadline";
}

typedef NS_ENUM(NSInteger, MADOrdinaryReportTestWaitState) {
	MADOrdinaryReportTestWaitStatePending = 0,
	MADOrdinaryReportTestWaitStateCompleted,
	MADOrdinaryReportTestWaitStateTimedOut,
};

/// Tracks one open/close completion callback by deadline. The callback only
/// records a completion whose monotonic timestamp is within the deadline; a
/// callback after the deadline or after resolution is ignored. A late callback
/// retains only this waiter, never shared test state or a subsequent operation,
/// so it cannot satisfy the next wait and is safe after the test moves on.
@interface MADOrdinaryReportTestOperationWaiter : NSObject
- (instancetype)initWithOperation:(NSString *)operation limit:(NSTimeInterval)limit;
@property (nonatomic, readonly, copy) NSString *operation;
@property (nonatomic, readonly) NSTimeInterval limit;
@property (nonatomic, readonly) MADOrdinaryReportTestCompletionOutcome outcome;
@property (nonatomic, readonly) NSTimeInterval elapsed;
- (void)completeWithSuccess:(BOOL)success;
- (void)wait;
- (MADOrdinaryReportTestCompletionOutcome)waitForResolutionWithTimeout:(NSTimeInterval)timeout;
- (NSError *)failureErrorWithDocument:(MADocument *)document code:(NSInteger)code;
@end

@implementation MADOrdinaryReportTestOperationWaiter {
	NSLock *_lock;
	double _startTime;
	double _deadline;
	MADOrdinaryReportTestWaitState _state;
	BOOL _completionSuccess;
	double _resolvedTime;
	BOOL _lateCompletionDelivered;
	BOOL _lateCompletionSuccess;
}

@synthesize operation = _operation;
@synthesize limit = _limit;

- (instancetype)initWithOperation:(NSString *)operation limit:(NSTimeInterval)limit {
	if (self = [super init]) {
		_operation = [operation copy];
		_limit = limit;
		_lock = [[NSLock alloc] init];
		_startTime = MADOrdinaryReportTestMonotonicSeconds();
		_deadline = _startTime + limit;
		_state = MADOrdinaryReportTestWaitStatePending;
	}
	return self;
}

- (void)completeWithSuccess:(BOOL)success {
	double now = MADOrdinaryReportTestMonotonicSeconds();
	[_lock lock];
	if (_state == MADOrdinaryReportTestWaitStatePending && now <= _deadline) {
		_completionSuccess = success;
		_state = MADOrdinaryReportTestWaitStateCompleted;
		_resolvedTime = now;
	} else if (_state != MADOrdinaryReportTestWaitStateCompleted && !_lateCompletionDelivered) {
		_lateCompletionDelivered = YES;
		_lateCompletionSuccess = success;
	}
	[_lock unlock];
}

- (void)wait {
	for (;;) {
		double now = MADOrdinaryReportTestMonotonicSeconds();
		[_lock lock];
		if (_state != MADOrdinaryReportTestWaitStatePending) {
			[_lock unlock];
			return;
		}
		if (now >= _deadline) {
			_state = MADOrdinaryReportTestWaitStateTimedOut;
			_resolvedTime = now;
			[_lock unlock];
			return;
		}
		[_lock unlock];
		NSTimeInterval slice = MIN(0.01, MAX(0.001, _deadline - now));
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:slice]];
	}
}

- (MADOrdinaryReportTestCompletionOutcome)waitForResolutionWithTimeout:(NSTimeInterval)timeout {
	double waitDeadline = MADOrdinaryReportTestMonotonicSeconds() + MAX(0.0, timeout);
	for (;;) {
		double now = MADOrdinaryReportTestMonotonicSeconds();
		[_lock lock];
		if (_state == MADOrdinaryReportTestWaitStateCompleted) {
			BOOL success = _completionSuccess;
			[_lock unlock];
			return success ? MADOrdinaryReportTestCompletionSucceeded : MADOrdinaryReportTestCompletionRejected;
		}
		if (_lateCompletionDelivered) {
			BOOL success = _lateCompletionSuccess;
			[_lock unlock];
			return success ? MADOrdinaryReportTestCompletionSucceeded : MADOrdinaryReportTestCompletionRejected;
		}
		if (now >= waitDeadline) {
			[_lock unlock];
			return MADOrdinaryReportTestCompletionMissing;
		}
		[_lock unlock];
		NSTimeInterval slice = MIN(0.01, MAX(0.001, waitDeadline - now));
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:slice]];
	}
}

- (MADOrdinaryReportTestCompletionOutcome)outcome {
	[_lock lock];
	MADOrdinaryReportTestCompletionOutcome outcome = MADOrdinaryReportTestCompletionMissing;
	if (_state == MADOrdinaryReportTestWaitStateCompleted) {
		outcome = _completionSuccess ? MADOrdinaryReportTestCompletionSucceeded : MADOrdinaryReportTestCompletionRejected;
	}
	[_lock unlock];
	return outcome;
}

- (NSTimeInterval)elapsed {
	[_lock lock];
	double end = (_state == MADOrdinaryReportTestWaitStatePending)
		? MADOrdinaryReportTestMonotonicSeconds() : _resolvedTime;
	[_lock unlock];
	double elapsed = end - _startTime;
	return elapsed > 0.0 ? elapsed : 0.0;
}

- (NSError *)failureErrorWithDocument:(MADocument *)document code:(NSInteger)code {
	MADOrdinaryReportTestCompletionOutcome outcome = self.outcome;
	NSString *completionState = MADOrdinaryReportTestCompletionStateName(outcome);
	NSTimeInterval elapsed = self.elapsed;
	NSTimeInterval limit = self.limit;
	NSString *documentState = MADOrdinaryReportTestDocumentStateName(document.documentState);
	NSString *publicationState = MADOrdinaryReportTestPublicationStateName(document.publicationLoadState);
	NSString *cause = MADOrdinaryReportTestSanitizedCauseName(document.publicationLoadError);
	NSString *message = [NSString stringWithFormat:
		@"%@ failed: operation=%@; completion=%@; elapsed=%.6fs; limit=%.6fs; documentState=%@; publicationState=%@; cause=%@",
		self.operation, self.operation, completionState, elapsed, limit, documentState, publicationState, cause];
	NSDictionary<NSString *, id> *userInfo = @{
		NSLocalizedDescriptionKey: message,
		MADOrdinaryReportTestOperationKey: self.operation,
		MADOrdinaryReportTestCompletionStateKey: completionState,
		MADOrdinaryReportTestElapsedKey: @(elapsed),
		MADOrdinaryReportTestLimitKey: @(limit),
		MADOrdinaryReportTestDocumentStateKey: documentState,
		MADOrdinaryReportTestPublicationStateKey: publicationState,
		MADOrdinaryReportTestCauseKey: cause,
	};
	return [NSError errorWithDomain:MADOrdinaryReportTestErrorDomain code:code userInfo:userInfo];
}

@end

/// Separates refresh eligibility from cleanup responsibility for one test
/// document. Completion callbacks touch only this per-document object and its
/// waiter, never the test case, so a late callback cannot mutate a later test's
/// state. Cleanup responsibility survives failed/timed-out open and close
/// operations; a late open completion after teardown abandonment requests one
/// cleanup close only when no close is in flight or confirmed.
@interface MADOrdinaryReportTestDocumentGuard : NSObject
@property (nonatomic, readonly, strong) MADocument *document;
- (instancetype)initWithDocument:(MADocument *)document;
- (BOOL)isRefreshEligible;
- (void)setRefreshEligible:(BOOL)refreshEligible;
- (MADOrdinaryReportTestOperationWaiter *)beginOpenWithLimit:(NSTimeInterval)limit;
- (MADOrdinaryReportTestOperationWaiter *)beginCloseWithLimit:(NSTimeInterval)limit;
- (nullable MADOrdinaryReportTestOperationWaiter *)openWaiter;
- (nullable MADOrdinaryReportTestOperationWaiter *)closeWaiter;
- (BOOL)isCloseConfirmed;
- (BOOL)isCloseInFlight;
- (void)noteCleanupCloseAttempted;
- (void)abandonCleanup;
- (void)recordOpenCompletion:(BOOL)didOpen;
- (void)recordCloseCompletion:(BOOL)didClose;
@end

@implementation MADOrdinaryReportTestDocumentGuard {
	MADOrdinaryReportTestOperationWaiter *_openWaiter;
	MADOrdinaryReportTestOperationWaiter *_closeWaiter;
	BOOL _refreshEligible;
	BOOL _openConfirmed;
	BOOL _closeConfirmed;
	BOOL _closeInFlight;
	BOOL _cleanupAbandoned;
	BOOL _cleanupCloseAttempted;
}

@synthesize document = _document;

- (instancetype)initWithDocument:(MADocument *)document {
	if (self = [super init]) {
		_document = document;
	}
	return self;
}

- (BOOL)isRefreshEligible {
	@synchronized (self) { return _refreshEligible; }
}

- (void)setRefreshEligible:(BOOL)refreshEligible {
	@synchronized (self) { _refreshEligible = refreshEligible; }
}

- (MADOrdinaryReportTestOperationWaiter *)beginOpenWithLimit:(NSTimeInterval)limit {
	MADOrdinaryReportTestOperationWaiter *waiter =
		[[MADOrdinaryReportTestOperationWaiter alloc] initWithOperation:@"open" limit:limit];
	@synchronized (self) {
		_refreshEligible = NO;
		_openWaiter = waiter;
		_openConfirmed = NO;
		if (!_closeInFlight) {
			_closeWaiter = nil;
			_closeConfirmed = NO;
		}
	}
	return waiter;
}

- (MADOrdinaryReportTestOperationWaiter *)beginCloseWithLimit:(NSTimeInterval)limit {
	MADOrdinaryReportTestOperationWaiter *waiter =
		[[MADOrdinaryReportTestOperationWaiter alloc] initWithOperation:@"close" limit:limit];
	@synchronized (self) {
		_refreshEligible = NO;
		_closeWaiter = waiter;
		_closeConfirmed = NO;
		_closeInFlight = YES;
	}
	return waiter;
}

- (nullable MADOrdinaryReportTestOperationWaiter *)openWaiter {
	@synchronized (self) { return _openWaiter; }
}

- (nullable MADOrdinaryReportTestOperationWaiter *)closeWaiter {
	@synchronized (self) { return _closeWaiter; }
}

- (BOOL)isCloseConfirmed {
	@synchronized (self) { return _closeConfirmed; }
}

- (BOOL)isCloseInFlight {
	@synchronized (self) { return _closeInFlight; }
}

- (void)noteCleanupCloseAttempted {
	@synchronized (self) { _cleanupCloseAttempted = YES; }
}

- (nullable MADocument *)takeAbandonedCleanupDocument {
	if (_openConfirmed && !_closeInFlight && !_closeConfirmed && !_cleanupCloseAttempted) {
		_cleanupCloseAttempted = YES;
		_closeInFlight = YES;
		return _document;
	}
	return nil;
}

- (void)closeForAbandonedCleanup:(nullable MADocument *)document {
	if (document == nil) return;
	[document closeWithCompletionHandler:^(BOOL didClose) {
		[self recordCloseCompletion:didClose];
	}];
}

- (void)abandonCleanup {
	MADocument *document = nil;
	@synchronized (self) {
		_cleanupAbandoned = YES;
		document = [self takeAbandonedCleanupDocument];
	}
	[self closeForAbandonedCleanup:document];
}

- (void)recordOpenCompletion:(BOOL)didOpen {
	MADocument *document = nil;
	@synchronized (self) {
		if (didOpen) _openConfirmed = YES;
		if (_cleanupAbandoned) document = [self takeAbandonedCleanupDocument];
	}
	[self closeForAbandonedCleanup:document];
}

- (void)recordCloseCompletion:(BOOL)didClose {
	@synchronized (self) {
		_closeConfirmed = didClose;
		_closeInFlight = NO;
	}
}

@end

typedef NS_ENUM(NSInteger, MADOrdinaryReportTestControlledMode) {
	MADOrdinaryReportTestControlledModeSuccess = 0,
	MADOrdinaryReportTestControlledModeFailure,
	MADOrdinaryReportTestControlledModeDeferred,
};

/// Test-only seam for the real open/close helpers. It controls when UIDocument's
/// completion arrives (YES, NO, never, or deferred for a late callback) without
/// replacing the helper under test or the integration tests using real documents.
@interface MADOrdinaryReportTestControlledDocument : MADocument
@property (nonatomic, assign) MADOrdinaryReportTestControlledMode openMode;
@property (nonatomic, assign) MADOrdinaryReportTestControlledMode closeMode;
@property (nonatomic, assign) UIDocumentState simulatedDocumentState;
@property (nonatomic, assign) MADDocumentPublicationLoadState simulatedPublicationLoadState;
@property (nonatomic, assign) BOOL simulatedHasUnsavedChanges;
@property (nonatomic, strong, nullable) NSError *simulatedPublicationLoadError;
@property (nonatomic, copy, nullable) void (^closeRequestHook)(void);
@property (nonatomic, copy, nullable) void (^closeCompletionHook)(void);
@property (nonatomic, readonly) NSUInteger openRequestCount;
@property (nonatomic, readonly) NSUInteger closeRequestCount;
@property (nonatomic, readonly) NSUInteger openCompletionDeliveries;
@property (nonatomic, readonly) NSUInteger closeCompletionDeliveries;
- (void)deliverPendingOpenCompletionWithSuccess:(BOOL)success;
- (void)deliverPendingCloseCompletionWithSuccess:(BOOL)success;
@end

@interface MADOrdinaryReportTestControlledDocument ()
@property (nonatomic, copy, nullable) void (^pendingOpenCompletion)(BOOL);
@property (nonatomic, copy, nullable) void (^pendingCloseCompletion)(BOOL);
@property (nonatomic, readwrite) NSUInteger openRequestCount;
@property (nonatomic, readwrite) NSUInteger closeRequestCount;
@property (nonatomic, readwrite) NSUInteger openCompletionDeliveries;
@property (nonatomic, readwrite) NSUInteger closeCompletionDeliveries;
@end

@implementation MADOrdinaryReportTestControlledDocument

- (instancetype)initWithFileURL:(NSURL *)url {
	if (self = [super initWithFileURL:url]) {
		_openMode = MADOrdinaryReportTestControlledModeSuccess;
		_closeMode = MADOrdinaryReportTestControlledModeSuccess;
		_simulatedDocumentState = UIDocumentStateClosed;
		_simulatedPublicationLoadState = MADDocumentPublicationLoadStateMissing;
	}
	return self;
}

- (UIDocumentState)documentState {
	return self.simulatedDocumentState;
}

- (MADDocumentPublicationLoadState)publicationLoadState {
	return self.simulatedPublicationLoadState;
}

- (BOOL)hasUnsavedChanges {
	return self.simulatedHasUnsavedChanges;
}

- (NSError *)publicationLoadError {
	return self.simulatedPublicationLoadError;
}

- (void)openWithCompletionHandler:(void (^)(BOOL))completionHandler {
	self.openRequestCount += 1;
	switch (self.openMode) {
		case MADOrdinaryReportTestControlledModeSuccess:
			if (completionHandler) {
				self.openCompletionDeliveries += 1;
				completionHandler(YES);
			}
			break;
		case MADOrdinaryReportTestControlledModeFailure:
			if (completionHandler) {
				self.openCompletionDeliveries += 1;
				completionHandler(NO);
			}
			break;
		case MADOrdinaryReportTestControlledModeDeferred:
			self.pendingOpenCompletion = completionHandler;
			break;
	}
}

- (void)closeWithCompletionHandler:(void (^)(BOOL))completionHandler {
	self.closeRequestCount += 1;
	void (^hook)(void) = self.closeRequestHook;
	if (hook != nil) hook();
	switch (self.closeMode) {
		case MADOrdinaryReportTestControlledModeSuccess:
			if (completionHandler) {
				self.closeCompletionDeliveries += 1;
				completionHandler(YES);
				void (^completionHook)(void) = self.closeCompletionHook;
				if (completionHook != nil) completionHook();
			}
			break;
		case MADOrdinaryReportTestControlledModeFailure:
			if (completionHandler) {
				self.closeCompletionDeliveries += 1;
				completionHandler(NO);
				void (^completionHook)(void) = self.closeCompletionHook;
				if (completionHook != nil) completionHook();
			}
			break;
		case MADOrdinaryReportTestControlledModeDeferred:
			self.pendingCloseCompletion = completionHandler;
			break;
	}
}

- (void)deliverPendingOpenCompletionWithSuccess:(BOOL)success {
	void (^completion)(BOOL) = self.pendingOpenCompletion;
	self.pendingOpenCompletion = nil;
	if (completion == nil) return;
	self.openCompletionDeliveries += 1;
	completion(success);
}

- (void)deliverPendingCloseCompletionWithSuccess:(BOOL)success {
	void (^completion)(BOOL) = self.pendingCloseCompletion;
	self.pendingCloseCompletion = nil;
	if (completion == nil) return;
	self.closeCompletionDeliveries += 1;
	completion(success);
	void (^completionHook)(void) = self.closeCompletionHook;
	if (completionHook != nil) completionHook();
}

@end

/// Records whether the refresh chain ever executed. The helper guard must refuse
/// to enqueue or execute it after a failed open.
@interface MADOrdinaryReportTestCountingRefresh : MADOperationRefresh
@property (atomic, assign) BOOL startedExecution;
@end

@implementation MADOrdinaryReportTestCountingRefresh

- (void)execute {
	self.startedExecution = YES;
	[self finish];
}

@end

static const NSTimeInterval MADOrdinaryReportTestTeardownTimeout = 5.0;

@interface MADOrdinaryReportTests : XCTestCase
@property (nonatomic, strong) NSMutableArray<NSString *> *createdDirectories;
@property (nonatomic, strong) NSMutableArray<MADOrdinaryReportTestDocumentGuard *> *documentGuards;
@end

static NSArray *MADocumentSortedObjectsForTest(RptqStoreContext *context, NSString *entity) {
	NSArray *objects = [context objectsForEntity:entity];
	return [objects sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
		long long l = [[left valueForKey:@"identifier"] longLongValue];
		long long r = [[right valueForKey:@"identifier"] longLongValue];
		return l < r ? NSOrderedAscending : (l > r ? NSOrderedDescending : NSOrderedSame);
	}];
}

@interface MADViewerController (MADTestExportEligibility)
- (BOOL)verifyResultForExportWithTitle:(NSString *)title;
@end

/// Test spy placed at the verification-failure handoff so invalid/unsupported
/// results prove they stop before any PDF share sheet or print presentation.
@interface MADTestExportSpyViewerController : MADViewerController
@property (nonatomic) NSInteger refusalCount;
@property (nonatomic, strong, nullable) NSError *lastRefusalError;
@property (nonatomic) NSInteger alertCount;
@property (nonatomic) NSInteger presentedCount;
@property (nonatomic) NSInteger pdfProviderRequestCount;
@end

@implementation MADTestExportSpyViewerController

- (MADActivityItemProviderPdf *)activityItemProviderPdf {
	self.pdfProviderRequestCount += 1;
	return [super activityItemProviderPdf];
}

- (void)presentVerificationFailureWithTitle:(NSString *) __unused title
									 error:(nullable NSError *)error
								  fallback:(nullable NSString *) __unused fallback {
	self.refusalCount += 1;
	self.lastRefusalError = error;
}

- (void)presentAlertWithTitle:(NSString *) __unused title message:(nullable NSString *) __unused message {
	self.alertCount += 1;
}

- (void)presentViewController:(UIViewController *) __unused viewController
					 animated:(BOOL) __unused flag
				   completion:(nullable void (^)(void))completion {
	self.presentedCount += 1;
	if (completion) completion();
}

@end

/// Spy activity item provider that selects a non-print activity without a
/// share sheet, so the PDF handoff refusal is observed before output.
@interface MADTestSpyActivityItemProviderPdf : MADActivityItemProviderPdf
@property (nonatomic, copy, nullable) UIActivityType spiedActivityType;
@end

@implementation MADTestSpyActivityItemProviderPdf
- (nullable UIActivityType)activityType {
	return self.spiedActivityType ?: UIActivityTypeCopyToPasteboard;
}
@end

@implementation MADOrdinaryReportTests

- (void)setUp {
	[super setUp];
	self.createdDirectories = [NSMutableArray array];
	self.documentGuards = [NSMutableArray array];
}

- (void)tearDown {
	BOOL cleanupComplete = [self finishTestCleanupWithTimeout:MADOrdinaryReportTestTeardownTimeout];
	if (!cleanupComplete) {
		XCTFail(@"test teardown cleanup did not complete within %.3f s; temporary directories retained",
				MADOrdinaryReportTestTeardownTimeout);
	}
	self.documentGuards = nil;
	self.createdDirectories = nil;
	[super tearDown];
}

- (NSString *)newTemporaryDirectory {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-ordinary-%@", NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory
							  withIntermediateDirectories:YES attributes:nil error:NULL];
	[self.createdDirectories addObject:directory];
	return directory;
}

- (BOOL)executeSQLiteAtURL:(NSURL *)url statements:(NSArray<NSString *> *)statements error:(NSError **)outError {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:url];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabase];
	NSError *error = nil;
	for (NSString *statement in statements) {
		if (![database executeSQL:statement fieldKeys:@[] onConnection:nil intoResultTable:nil
				   transactionSet:NO returnsResults:NO binaryBindings:nil withError:&error]) {
			[database closeDatabaseConnectionIfOpen];
			if (outError) *outError = error;
			return NO;
		}
	}
	[database closeDatabaseConnectionIfOpen];
	return YES;
}

- (BOOL)runSQLiteAtURL:(NSURL *)url statements:(NSArray<NSString *> *)statements error:(NSError **)outError {
	[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
	return [self executeSQLiteAtURL:url statements:statements error:outError];
}

- (BOOL)rewriteItemsSourceAtURL:(NSURL *)sourceURL rowCount:(NSUInteger)rowCount error:(NSError **)outError {
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObjects:
		@"DROP TABLE IF EXISTS items;",
		@"CREATE TABLE items (id INTEGER, name TEXT, amount REAL);", nil];
	if (rowCount > 0) {
		[statements addObject:[NSString stringWithFormat:
			@"INSERT INTO items (id, name, amount) WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < %lu) SELECT x, printf('item-%%05d', x), x * 1.5 FROM cnt;",
			(unsigned long)rowCount]];
	}
	return [self executeSQLiteAtURL:sourceURL statements:statements error:outError];
}

// Builds a small ordinary report over one SQLite table through the production
// document store and archive writer, the same layout the app and CLI write.
- (nullable NSString *)buildItemsReportInDirectory:(NSString *)directory
										 rowCount:(NSUInteger)rowCount
											error:(NSError **)outError {
	return [self buildItemsReportInDirectory:directory
									rowCount:rowCount
								labelFields:@[@"amount"]
									 error:outError];
}

- (nullable NSString *)buildItemsReportInDirectory:(NSString *)directory
										 rowCount:(NSUInteger)rowCount
									labelFields:(NSArray<NSString *> *)labelFields
											error:(NSError **)outError {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE items (id INTEGER, name TEXT, amount REAL);"];
	if (rowCount > 0) {
		[statements addObject:[NSString stringWithFormat:
			@"INSERT INTO items (id, name, amount) WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < %lu) SELECT x, printf('item-%%05d', x), x * 1.5 FROM cnt;",
			(unsigned long)rowCount]];
	}
	NSError *sqlError = nil;
	if (![self runSQLiteAtURL:sourceURL statements:statements error:&sqlError]) {
		if (outError) *outError = sqlError ?: [NSError errorWithDomain:MADOrdinaryReportTestErrorDomain code:MADOrdinaryReportTestErrorFixtureSQL userInfo:nil];
		return nil;
	}
	NSURL *madURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.mad"]];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	[fm removeItemAtURL:store.gutsURL error:NULL];
	NSError *error = nil;
	if (![store openWithError:&error]) { if (outError) *outError = error; return nil; }
	RptqStoreContext *context = store.context;
	[context loadAllWithError:NULL];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];

	RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:10];
	[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];
	[database setValue:@(MADDatabaseTypeSqlite3) forKey:@"databaseDriverTypeEnum"];
	RptqObject *credential = [context insertObjectForEntity:@"RptqDatabaseCredentals" identifier:0];
	[credential setValue:sourceURL.lastPathComponent forKey:@"dbname"];
	[credential setValue:sourceURL.path forKey:@"host"];
	[credential setValue:[MADDatabaseConnection Identifier:MADDatabaseTypeSqlite3] forKey:@"driverID"];
	[database setValue:credential forKey:@"ownedByUser"];

	NSArray<NSString *> *fieldNames = @[@"id", @"name", @"amount"];
	NSDictionary<NSString *, NSNumber *> *fieldTypes = @{
		@"id": @(MADDataTypeInteger),
		@"name": @(MADDataTypeString),
		@"amount": @(MADDataTypeDouble),
	};
	RptqObject *schemaTable = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:11];
	[schemaTable setValue:@"items" forKey:@"name"];
	NSMutableArray *schemaFields = [NSMutableArray array];
	int64_t fieldId = 20;
	for (NSString *fieldName in fieldNames) {
		RptqObject *schemaField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:fieldId++];
		[schemaField setValue:fieldName forKey:@"name"];
		[schemaField setValue:fieldTypes[fieldName] ?: @(MADDataTypeUnknown) forKey:@"dataType"];
		[schemaFields addObject:schemaField];
	}
	[database setValue:@[schemaTable] forKey:@"hasTables"];
	[schemaTable setValue:schemaFields forKey:@"hasFields"];

	RptqObject *query = [context insertObjectForEntity:@"RptqQuery" identifier:100];
	[database setValue:@[query] forKey:@"hasQueries"];
	RptqObject *queryTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:200];
	[queryTable setValue:schemaTable forKey:@"databaseSchemaTable"];
	[queryTable setValue:query forKey:@"inQuery"];
	NSMutableArray *queryFields = [NSMutableArray array];
	NSMutableDictionary<NSString *, RptqObject *> *fieldsByName = [NSMutableDictionary dictionary];
	for (RptqObject *schemaField in schemaFields) {
		RptqObject *field = [context insertObjectForEntity:@"RptqQueryField" identifier:0];
		[field setValue:schemaField forKey:@"databaseSchemaField"];
		[field setValue:queryTable forKey:@"inQueryTable"];
		[queryFields addObject:field];
		fieldsByName[[schemaField valueForKey:@"name"]] = field;
	}
	[queryTable setValue:queryFields forKey:@"hasQueryFields"];
	[document setValue:@[database] forKey:@"hasDatabaseSchemas"];

	RptqDocumentSection *detail = document.hasDetailSection;
	if (detail.hasRows.count == 0) {
		RptqDocumentSectionRows *row = (RptqDocumentSectionRows *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentSectionRows class]) identifier:0];
		row.rowNumber = 0;
		row.inSection = detail;
		[detail addHasRowsFixed:row];
	}
	CGFloat labelY = 6.0;
	for (NSString *labelField in labelFields) {
		RptqObject *queryField = fieldsByName[labelField] ?: queryFields.lastObject;
		RptqDocumentElementLabelDataField *label = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
		label.type = MADPrintPageElementTypeLabelDynamic;
		label.referencesQueryField = (RptqQueryField *)queryField;
		label.fieldID = labelField;
		label.tableID = @"items";
		label.text = labelField.capitalizedString ?: labelField;
		[label setSizeWidth:140.0f height:20.0f];
		[detail addDocumentObject:label withDropPoint:CGPointMake(12.0, labelY) managedObjectContext:context];
		labelY += 24.0;
	}

	if (![context save:&error]) { if (outError) *outError = error; [store close]; return nil; }
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:store.gutsURL archiveURL:madURL];
	writer.composed = NO;
	if (![writer archive:YES]) {
		if (outError) *outError = [NSError errorWithDomain:MADOrdinaryReportTestErrorDomain code:MADOrdinaryReportTestErrorFixtureArchive userInfo:nil];
		return nil;
	}
	return madURL.path;
}

- (BOOL)pumpUntil:(BOOL (^)(void))condition timeout:(NSTimeInterval)timeout {
	double deadline = MADOrdinaryReportTestMonotonicSeconds() + timeout;
	while (!condition()) {
		double remaining = deadline - MADOrdinaryReportTestMonotonicSeconds();
		if (remaining <= 0.0) break;
		NSTimeInterval slice = MIN(0.01, remaining);
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:slice]];
	}
	return condition();
}

- (MADOrdinaryReportTestDocumentGuard *)guardForDocument:(MADocument *)document {
	for (MADOrdinaryReportTestDocumentGuard *guard in self.documentGuards) {
		if (guard.document == document) return guard;
	}
	MADOrdinaryReportTestDocumentGuard *guard =
		[[MADOrdinaryReportTestDocumentGuard alloc] initWithDocument:document];
	[self.documentGuards addObject:guard];
	return guard;
}

- (BOOL)openDocument:(MADocument *)document error:(NSError **)outError {
	return [self openDocument:document timeout:15.0 error:outError];
}

- (BOOL)openDocument:(MADocument *)document timeout:(NSTimeInterval)timeout error:(NSError **)outError {
	MADOrdinaryReportTestDocumentGuard *guard = [self guardForDocument:document];
	MADOrdinaryReportTestOperationWaiter *waiter = [guard beginOpenWithLimit:timeout];
	[document openWithCompletionHandler:^(BOOL didOpen) {
		[waiter completeWithSuccess:didOpen];
		[guard recordOpenCompletion:didOpen];
	}];
	[waiter wait];
	MADOrdinaryReportTestCompletionOutcome outcome = waiter.outcome;
	if (outcome == MADOrdinaryReportTestCompletionSucceeded) {
		[guard setRefreshEligible:YES];
		if (outError) *outError = nil;
		return YES;
	}
	NSInteger code = outcome == MADOrdinaryReportTestCompletionRejected
		? MADOrdinaryReportTestErrorOpenRejected
		: MADOrdinaryReportTestErrorOpenTimedOut;
	if (outError) *outError = [waiter failureErrorWithDocument:document code:code];
	return NO;
}

- (NSError *)refreshPrerequisiteErrorForDocument:(MADocument *)document {
	NSString *documentState = MADOrdinaryReportTestDocumentStateName(document.documentState);
	NSString *publicationState = MADOrdinaryReportTestPublicationStateName(document.publicationLoadState);
	NSString *message = [NSString stringWithFormat:
		@"refresh not started: prerequisite open did not succeed; operation=refresh; completion=not-started; documentState=%@; publicationState=%@; cause=none observed",
		documentState, publicationState];
	return [NSError errorWithDomain:MADOrdinaryReportTestErrorDomain
							   code:MADOrdinaryReportTestErrorRefreshPrerequisite
						   userInfo:@{
		NSLocalizedDescriptionKey: message,
		MADOrdinaryReportTestOperationKey: @"refresh",
		MADOrdinaryReportTestCompletionStateKey: @"not-started",
		MADOrdinaryReportTestDocumentStateKey: documentState,
		MADOrdinaryReportTestPublicationStateKey: publicationState,
		MADOrdinaryReportTestCauseKey: @"none observed",
	}];
}

- (BOOL)canStartRefreshForDocument:(MADocument *)document {
	if (document == nil) return NO;
	for (MADOrdinaryReportTestDocumentGuard *guard in self.documentGuards) {
		if (guard.document == document) return [guard isRefreshEligible];
	}
	return NO;
}

- (nullable MADOperationQueue *)startRefreshChainForDocument:(MADocument *)document
										   refreshOperation:(MADOperationRefresh *)refresh {
	if (![self canStartRefreshForDocument:document]) return nil;
	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:document];
	MADOperationRefreshInitialize *initialize =
		[[MADOperationRefreshInitialize alloc] initWithDocument:document];
	[initialize addDependency:initializeTable];
	[refresh addDependency:initializeTable];
	[refresh addDependency:initialize];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation:initializeTable];
	[queue addOperation:initialize];
	[queue addOperation:refresh];
	return queue;
}

- (BOOL)runRefreshChainForDocument:(MADocument *)document errors:(NSArray<NSError *> **)outErrors {
	if (![self canStartRefreshForDocument:document]) {
		if (outErrors) *outErrors = @[[self refreshPrerequisiteErrorForDocument:document]];
		return NO;
	}
	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument:document];
	MADOperationQueue *queue = [self startRefreshChainForDocument:document refreshOperation:refresh];
	[self pumpUntil:^BOOL{ return refresh.isFinished; } timeout:30.0];
	(void)queue;
	if (outErrors) *outErrors = refresh.errors ?: @[];
	return refresh.isFinished && refresh.errors.count == 0 && !refresh.isCancelled;
}

- (BOOL)closeDocument:(MADocument *)document error:(NSError **)outError {
	return [self closeDocument:document timeout:15.0 error:outError];
}

- (BOOL)closeDocument:(MADocument *)document timeout:(NSTimeInterval)timeout error:(NSError **)outError {
	MADOrdinaryReportTestDocumentGuard *guard = [self guardForDocument:document];
	MADOrdinaryReportTestOperationWaiter *waiter = [guard beginCloseWithLimit:timeout];
	[document closeWithCompletionHandler:^(BOOL didClose) {
		[waiter completeWithSuccess:didClose];
		[guard recordCloseCompletion:didClose];
	}];
	[waiter wait];
	MADOrdinaryReportTestCompletionOutcome outcome = waiter.outcome;
	if (outcome == MADOrdinaryReportTestCompletionSucceeded) {
		if (outError) *outError = nil;
		return YES;
	}
	NSInteger code = outcome == MADOrdinaryReportTestCompletionRejected
		? MADOrdinaryReportTestErrorCloseRejected
		: MADOrdinaryReportTestErrorCloseTimedOut;
	if (outError) *outError = [waiter failureErrorWithDocument:document code:code];
	return NO;
}

- (BOOL)cleanupGuard:(MADOrdinaryReportTestDocumentGuard *)guard timeout:(NSTimeInterval)timeout {
	double deadline = MADOrdinaryReportTestMonotonicSeconds() + MAX(0.0, timeout);
	MADOrdinaryReportTestOperationWaiter *openWaiter = [guard openWaiter];
	MADOrdinaryReportTestOperationWaiter *closeWaiter = [guard closeWaiter];
	if (openWaiter != nil) {
		double remaining = MAX(0.0, deadline - MADOrdinaryReportTestMonotonicSeconds());
		MADOrdinaryReportTestCompletionOutcome openOutcome =
			[openWaiter waitForResolutionWithTimeout:remaining];
		if (openOutcome == MADOrdinaryReportTestCompletionMissing) return NO;
		if (openOutcome == MADOrdinaryReportTestCompletionRejected) {
			if (closeWaiter != nil) {
				remaining = MAX(0.0, deadline - MADOrdinaryReportTestMonotonicSeconds());
				MADOrdinaryReportTestCompletionOutcome closeOutcome =
					[closeWaiter waitForResolutionWithTimeout:remaining];
				if (closeOutcome == MADOrdinaryReportTestCompletionMissing) return NO;
			}
			return YES;
		}
	} else if (closeWaiter == nil) {
		return YES;
	}
	if (closeWaiter != nil) {
		double remaining = MAX(0.0, deadline - MADOrdinaryReportTestMonotonicSeconds());
		MADOrdinaryReportTestCompletionOutcome closeOutcome =
			[closeWaiter waitForResolutionWithTimeout:remaining];
		if (closeOutcome == MADOrdinaryReportTestCompletionSucceeded) return YES;
		if (closeOutcome == MADOrdinaryReportTestCompletionMissing) return NO;
	} else if ([guard isCloseConfirmed]) {
		return YES;
	} else if ([guard isCloseInFlight]) {
		return NO;
	}
	double remaining = deadline - MADOrdinaryReportTestMonotonicSeconds();
	if (remaining <= 0.0) return NO;
	[guard noteCleanupCloseAttempted];
	NSError *closeError = nil;
	return [self closeDocument:guard.document timeout:remaining error:&closeError];
}

- (BOOL)finishTestCleanupWithTimeout:(NSTimeInterval)timeout {
	double deadline = MADOrdinaryReportTestMonotonicSeconds() + MAX(0.0, timeout);
	NSArray<MADOrdinaryReportTestDocumentGuard *> *guards = [self.documentGuards copy];
	BOOL safe = YES;
	for (MADOrdinaryReportTestDocumentGuard *guard in guards) {
		double remaining = deadline - MADOrdinaryReportTestMonotonicSeconds();
		if (remaining <= 0.0 || ![self cleanupGuard:guard timeout:remaining]) {
			[guard abandonCleanup];
			safe = NO;
		}
	}
	if (safe) {
		for (NSString *directory in self.createdDirectories) {
			[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
		}
		[self.createdDirectories removeAllObjects];
	}
	return safe;
}

- (nullable NSData *)manifestDataForCacheDirectory:(NSURL *)dir {
	return [NSData dataWithContentsOfURL:[dir URLByAppendingPathComponent:@"generation.json"]];
}

- (nullable NSData *)manifestDataForDocument:(MADocument *)document {
	return [self manifestDataForCacheDirectory:document.urlDataTableCache.URLByDeletingLastPathComponent];
}

- (nullable NSString *)columnKeyContaining:(NSString *)fragment forResult:(MADDataResult *)result {
	for (NSString *key in result.columnKeys) {
		if ([key containsString:fragment]) return key;
	}
	return nil;
}

- (void)backdateGutsForURL:(NSURL *)madURL {
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	NSDate *oldDate = [NSDate dateWithTimeIntervalSince1970:946684800];
	NSDirectoryEnumerator<NSURL *> *enumerator = [[NSFileManager defaultManager] enumeratorAtURL:store.gutsURL
																	   includingPropertiesForKeys:@[NSURLIsRegularFileKey]
																						  options:0 errorHandler:nil];
	for (NSURL *item in enumerator) {
		NSNumber *regular = nil;
		[item getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
		if (regular.boolValue) {
			[[NSFileManager defaultManager] setAttributes:@{ NSFileModificationDate: oldDate }
											 ofItemAtPath:item.path error:NULL];
		}
	}
}

- (nullable id)valueAtRow:(NSUInteger)row column:(NSString *)column forResult:(MADDataResult *)result {
	NSError *rowError = nil;
	NSDictionary *rowData = [result.dataTable dataForRow:row + 1 column:column error:&rowError];
	return rowError != nil ? nil : rowData[column];
}

- (nullable NSArray<NSString *> *)renderedLineTextsForDocument:(MADocument *)document
													 pageIndex:(NSUInteger)pageIndex
													 error:(NSError **)outError {
	MADPrintPageRenderer *renderer = [[MADPrintPageRenderer alloc] initWithDataSource:document];
	CGSize paper = document.paperSize;
	CGRect pageRect = CGRectMake(0.0, 0.0,
		paper.width > 0.0 ? paper.width : 612.0,
		paper.height > 0.0 ? paper.height : 792.0);
	NSError *renderError = nil;
	id page = [renderer buildPageAtIndex:pageIndex context:NULL inPageRect:pageRect error:&renderError];
	if (page == nil) {
		if (outError) *outError = renderError;
		return nil;
	}
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (id section in [page allSections]) {
		for (id row in [section allRows]) {
			for (id line in [row allLines]) {
				NSString *text = [line text];
				[texts addObject:text ?: @""];
			}
		}
	}
	return texts;
}

#pragma mark - First refresh

// A new ordinary report refreshed inside the app must materialize, stage and
// publish its first generation.  On the pre-UX.3 UIKit path the pending
// UUID.mdcache is mistaken for a foreign modern generation and the refresh is
// refused with E_GENERATION.
- (void)testFirstOrdinaryRefreshPublishesVerifiedGeneration {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}

	NSArray<NSError *> *errors = nil;
	BOOL refreshed = [self runRefreshChainForDocument:document errors:&errors];
	XCTAssertTrue(refreshed, @"first refresh failed: %@", errors.firstObject ?: @"(no error)");
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertNotNil(document.currentResult);
	XCTAssertTrue(document.didRefresh);

	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:document.urlDataTableCache.path],
				  @"stable column map was not published");
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:manifestURL.path],
				  @"generation receipt was not published");
	NSDictionary *manifest = nil;
	MADPublicationReceiptState state = MADPublicationReadReceipt(document, &manifest, &error);
	XCTAssertEqual(state, MADPublicationReceiptStateValid, @"receipt invalid: %@", error);
	XCTAssertNil(document.pendingResult);
	XCTAssertEqualObjects(document.currentResult.identifier, manifest[@"generation"]);

	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}



#pragma mark - Offline reopen, saves, isolation

- (void)testVerifiedResultReopensOfflineWithOriginalTimestampAndNoSource {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	MADDataResult *refreshed = document.currentResult;
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotNil(refreshed);
	NSDate *published = [document publishedAtForResult:refreshed];
	XCTAssertNotNil(published, @"verified publication timestamp missing");
	NSString *generation = refreshed.identifier;
	NSUInteger expectedRows = refreshed.numberOfRows;
	XCTAssertEqual(expectedRows, (NSUInteger)2);
	NSString *amountKey = [self columnKeyContaining:@"amount" forResult:refreshed];
	XCTAssertNotNil(amountKey, @"columns: %@", refreshed.columnKeys);
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKey forResult:refreshed], @1.5);
	XCTAssertEqualObjects([self valueAtRow:1 column:amountKey forResult:refreshed], @3);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// The source is gone: reopening must read the verified generation alone.
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	NSURL *offlineURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.offline.sqlite3"]];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);

	MADocument *reopened = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopened error:&error];
		XCTAssertTrue(opened, @"offline open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopened.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertNil(reopened.publicationLoadError);
	XCTAssertNotNil(reopened.currentResult, @"verified cache did not load");
	XCTAssertTrue(reopened.resultVerified);
	XCTAssertEqualObjects(reopened.currentResult.identifier, generation);
	XCTAssertEqual(reopened.currentResult.numberOfRows, expectedRows);
	NSString *reopenedAmountKey = [self columnKeyContaining:@"amount" forResult:reopened.currentResult];
	XCTAssertNotNil(reopenedAmountKey);
	XCTAssertEqualObjects([self valueAtRow:0 column:reopenedAmountKey forResult:reopened.currentResult], @1.5);
	NSDate *reopenedPublished = [reopened publishedAtForResult:reopened.currentResult];
	XCTAssertNotNil(reopenedPublished, @"offline reopen lost the publication timestamp");
	XCTAssertEqualWithAccuracy(reopenedPublished.timeIntervalSince1970, published.timeIntervalSince1970, 1.0);
	NSError *exportError = nil;
	XCTAssertTrue([reopened verifyCurrentResultForExportWithError:&exportError], @"verified offline result refused export: %@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopened error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

// A successful empty refresh is a real result: a later cold open must show it
// (zero rows, fresh generation and publication time) rather than treating the
// report as first use or reviving the earlier non-empty generation.
- (void)testVerifiedEmptyResultReopensOfflineAfterPriorNonEmptyGeneration {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"first refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	NSString *generationA = document.currentResult.identifier;
	XCTAssertTrue([self executeSQLiteAtURL:sourceURL statements:@[@"DELETE FROM items;"] error:&error],
				  @"could not empty source: %@", error);
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"empty refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)0);
	NSString *generationZ = document.currentResult.identifier;
	XCTAssertNotEqualObjects(generationZ, generationA, @"empty refresh did not publish a new generation");
	NSDate *published = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(published, @"empty publication has no timestamp");
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
	NSString *archiveDigestBeforeOpen = MADPublicationFileSHA256(madURL);
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL
														 toURL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.offline.sqlite3"]]
														 error:NULL]);
	MADocument *reopened = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopened error:&error];
		XCTAssertTrue(opened, @"offline reopen failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopened.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertNil(reopened.publicationLoadError);
	XCTAssertTrue(reopened.resultVerified);
	XCTAssertNotNil(reopened.currentResult);
	XCTAssertEqual(reopened.currentResult.numberOfRows, (NSUInteger)0);
	XCTAssertEqualObjects(reopened.currentResult.identifier, generationZ);
	NSDate *reopenedPublished = [reopened publishedAtForResult:reopened.currentResult];
	XCTAssertNotNil(reopenedPublished, @"offline reopen lost the empty publication timestamp");
	XCTAssertEqualWithAccuracy(reopenedPublished.timeIntervalSince1970, published.timeIntervalSince1970, 1.0);
	NSError *exportError = nil;
	XCTAssertTrue([reopened verifyCurrentResultForExportWithError:&exportError],
				  @"verified empty offline result refused export: %@", exportError);
	XCTAssertEqualObjects(MADPublicationFileSHA256(madURL), archiveDigestBeforeOpen,
						  @"offline reopen modified the portable document");
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopened error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

// Returning-user journey: a verified A reopens offline from a cold document,
// explicit refresh publishes B after the source changes, and a later offline
// reopen shows B with no saved-data definition change.
- (void)testOfflineReopenShowsSavedAThenExplicitRefreshPublishesB {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	NSURL *offlineURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.offline.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh A failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	MADDataResult *resultA = document.currentResult;
	NSString *generationA = resultA.identifier;
	NSDate *publishedA = [document publishedAtForResult:resultA];
	NSString *amountKeyA = [self columnKeyContaining:@"amount" forResult:resultA];
	XCTAssertNotNil(amountKeyA);
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKeyA forResult:resultA], @1.5);
	NSString *archiveDigest = MADPublicationFileSHA256(madURL);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);
	MADocument *reopened = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopened error:&error];
		XCTAssertTrue(opened, @"offline reopen A failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopened.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertNil(reopened.publicationLoadError);
	XCTAssertTrue(reopened.resultVerified);
	XCTAssertEqualObjects(reopened.currentResult.identifier, generationA);
	XCTAssertEqualWithAccuracy([reopened publishedAtForResult:reopened.currentResult].timeIntervalSince1970,
							   publishedA.timeIntervalSince1970, 1.0);
	NSString *amountKeyReopened = [self columnKeyContaining:@"amount" forResult:reopened.currentResult];
	XCTAssertNotNil(amountKeyReopened);
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKeyReopened forResult:reopened.currentResult], @1.5);
	XCTAssertEqualObjects(MADPublicationFileSHA256(madURL), archiveDigest, @"offline open changed document bytes");

	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:offlineURL toURL:sourceURL error:NULL]);
	XCTAssertTrue([self executeSQLiteAtURL:sourceURL statements:@[@"UPDATE items SET amount = 9.5 WHERE id = 1;"] error:&error],
				  @"could not change source to B: %@", error);
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:reopened errors:&errors], @"refresh B failed: %@", errors.firstObject);
	XCTAssertTrue(reopened.resultVerified);
	XCTAssertNotEqualObjects(reopened.currentResult.identifier, generationA);
	NSString *generationB = reopened.currentResult.identifier;
	NSDate *publishedB = [reopened publishedAtForResult:reopened.currentResult];
	NSString *amountKeyB = [self columnKeyContaining:@"amount" forResult:reopened.currentResult];
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKeyB forResult:reopened.currentResult], @9.5);
	NSString *archiveDigestAfterRefresh = MADPublicationFileSHA256(madURL);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopened error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	XCTAssertEqualObjects(MADPublicationFileSHA256(madURL), archiveDigestAfterRefresh,
						  @"publication refresh changed the portable document");
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);
	MADocument *reopenedB = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopenedB error:&error];
		XCTAssertTrue(opened, @"offline reopen B failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopenedB.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertTrue(reopenedB.resultVerified);
	XCTAssertEqualObjects(reopenedB.currentResult.identifier, generationB);
	XCTAssertEqualWithAccuracy([reopenedB publishedAtForResult:reopenedB.currentResult].timeIntervalSince1970,
							   publishedB.timeIntervalSince1970, 1.0);
	NSString *amountKeyB2 = [self columnKeyContaining:@"amount" forResult:reopenedB.currentResult];
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKeyB2 forResult:reopenedB.currentResult], @9.5);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopenedB error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

// On first use the real UIKit Viewer shows the localized Refresh-required
// guidance and keeps Refresh reachable without starting a query.
- (void)testFirstUseViewerShowsRefreshGuidanceWithoutStartingQuery {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(document.publicationLoadState, MADDocumentPublicationLoadStateMissing);
	XCTAssertNil(document.currentResult);
	MADViewerController *viewer = [MADViewerController newViewerController:document];
	[viewer loadViewIfNeeded];
	[viewer viewDidAppear:NO];
	[self pumpUntil:^BOOL{ return viewer.labelStatus != nil; } timeout:1.0];
	XCTAssertNotNil(viewer.labelStatus);
	XCTAssertEqualObjects(viewer.labelStatus.attributedText.string,
						  [MADViewerController refreshRequiredMessageForLoadState:MADDocumentPublicationLoadStateMissing]);
	XCTAssertTrue(viewer.barButtonItemRefresh.enabled, @"Refresh is not reachable in the first-use Viewer state");
	XCTAssertNil(viewer.activeRefreshOperation, @"appearing on first use started a query");
	XCTAssertNil(viewer.activeReloadOperation, @"appearing on first use started a render operation");
	XCTAssertNil(document.currentResult, @"appearing on first use materialized a result");
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testSamePathSaveRestampKeepsResultVerifiedAndTimestamp {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	NSDate *published = [document publishedAtForResult:document.currentResult];
	NSString *generation = document.currentResult.identifier;
	[self backdateGutsForURL:madURL];
	NSString *digestBefore = MADPublicationFileSHA256(madURL);
	__block BOOL saved = NO;
	[document saveToURL:madURL forSaveOperation:UIDocumentSaveForOverwriting completionHandler:^(BOOL success) { saved = success; }];
	XCTAssertTrue(saved, @"same-path save failed");
	NSString *digestAfter = MADPublicationFileSHA256(madURL);
	XCTAssertNotEqualObjects(digestBefore, digestAfter, @"the save did not change the archive bytes");
	// Ordinary Save stores the portable definition only: no materialized rows or
	// private cache publication may be embedded in the .mad container.
	NSString *extractionPath = [self newTemporaryDirectory];
	NSURL *extractionURL = [NSURL fileURLWithPath:[extractionPath stringByAppendingPathComponent:@"extracted"] isDirectory:YES];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL:extractionURL archiveURL:madURL];
	NSError *extractError = nil;
	XCTAssertTrue([reader unarchiveWithError:&extractError], @"saved archive could not be inspected: %@", extractError);
	NSMutableArray<NSString *> *savedMembers = [NSMutableArray array];
	NSDirectoryEnumerator<NSURL *> *savedEnumerator = [[NSFileManager defaultManager] enumeratorAtURL:extractionURL
																		includingPropertiesForKeys:@[NSURLIsRegularFileKey]
																						   options:0 errorHandler:nil];
	for (NSURL *item in savedEnumerator) {
		NSNumber *regular = nil;
		[item getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
		if (regular.boolValue) [savedMembers addObject:item.path];
	}
	NSString *savedStorePath = nil;
	for (NSString *member in savedMembers) {
		if ([member.lastPathComponent isEqualToString:@"store.sqlite"] &&
			[member containsString:@"/StoreContent/"]) {
			savedStorePath = member;
		} else if (![member.lastPathComponent isEqualToString:@"meta.plist"]) {
			XCTFail(@"unexpected portable archive member: %@", member);
		}
	}
	XCTAssertNotNil(savedStorePath, @"portable archive has no StoreContent/store.sqlite: %@", savedMembers);
	NSData *savedStoreData = savedStorePath != nil ? [NSData dataWithContentsOfFile:savedStorePath] : nil;
	XCTAssertNotNil(savedStoreData);
	for (NSString *member in savedMembers) {
		NSData *memberData = [NSData dataWithContentsOfFile:member];
		XCTAssertNotNil(memberData);
		for (NSString *rowValue in @[@"item-00001", @"item-00002"]) {
			NSData *needle = [rowValue dataUsingEncoding:NSUTF8StringEncoding];
			XCTAssertEqual([memberData rangeOfData:needle options:0 range:NSMakeRange(0, memberData.length)].location,
						   (NSUInteger)NSNotFound, @"portable save member %@ embedded materialized row value %@",
						   member.lastPathComponent, rowValue);
		}
	}
	XCTAssertTrue(document.resultVerified, @"same-path save invalidated the verified result");
	NSDictionary *manifest = nil;
	XCTAssertEqual(MADPublicationReadReceiptWithParameters(document, nil, &manifest, &error), MADPublicationReceiptStateValid, @"%@", error);
	XCTAssertEqualObjects(manifest[@"generation"], generation);
	XCTAssertEqualObjects(manifest[@"definitionSha256"], digestAfter);
	XCTAssertEqualObjects([document publishedAtForResult:document.currentResult], published);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL
														 toURL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"offline.sqlite3"]]
														 error:NULL]);
	MADocument *reopened = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopened error:&error];
		XCTAssertTrue(opened, @"reopen failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopened.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertEqualObjects(reopened.currentResult.identifier, generation);
	XCTAssertTrue(reopened.resultVerified);
	XCTAssertNotNil([reopened publishedAtForResult:reopened.currentResult]);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopened error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testDirtyRefreshStaysSessionOnlyAndLeavesDurablePublicationUntouched {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"baseline refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	NSString *baselineGeneration = document.currentResult.identifier;
	NSURL *durableMap = document.urlDataTableCache.copy;
	NSURL *durableDirectory = durableMap.URLByDeletingLastPathComponent;
	NSData *baselineManifest = [self manifestDataForCacheDirectory:durableDirectory];

	RptqObject *query = [document.storeContext objectForEntity:@"RptqQuery" identifier:100];
	[query setValue:@"Edited Working Query" forKey:@"name"];
	XCTAssertTrue(document.storeContext.hasChanges, @"edit did not mark the store dirty");
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange, @"query edit did not mark rows stale");

	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"dirty refresh failed: %@", errors.firstObject);
	XCTAssertNotNil(document.currentResult);
	XCTAssertNotEqualObjects(document.currentResult.identifier, baselineGeneration);
	XCTAssertEqual(document.publicationLoadState, MADDocumentPublicationLoadStateMissing);
	XCTAssertFalse(document.resultVerified, @"a session-only refresh must not claim durable verification");
	XCTAssertTrue([document.urlDataTableCache.path containsString:@"mad-session-"], @"dirty refresh did not stage in a session cache: %@", document.urlDataTableCache.path);
	NSData *manifestAfter = [self manifestDataForCacheDirectory:durableDirectory];
	XCTAssertEqualObjects(manifestAfter, baselineManifest, @"dirty refresh overwrote the durable receipt");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:durableMap.path], @"durable stable map disappeared");
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"completed session result should remain usable: %@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testSaveAsRebindsIdentityAndKeepsOriginalVerified {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	NSData *originalBytes = [NSData dataWithContentsOfURL:madURL];
	NSString *originalGeneration = document.currentResult.identifier;

	NSURL *copyURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"copy.mad"]];
	__block BOOL saved = NO;
	[document saveToURL:copyURL forSaveOperation:UIDocumentSaveForCreating completionHandler:^(BOOL success) { saved = success; }];
	XCTAssertTrue(saved, @"Save As failed");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:copyURL.path]);
	XCTAssertTrue([[NSData dataWithContentsOfURL:madURL] isEqualToData:originalBytes], @"Save As changed the original document");
	XCTAssertNil(document.currentResult, @"Save As kept the old generation under the new identity");
	XCTAssertEqual(document.publicationLoadState, MADDocumentPublicationLoadStateMissing);
	XCTAssertFalse(document.resultVerified);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// The original identity keeps its verified publication for offline use.
	MADocument *original = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:original error:&error];
		XCTAssertTrue(opened, @"original reopen failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(original.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertEqualObjects(original.currentResult.identifier, originalGeneration);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:original error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// The new identity starts without a result and builds its own publication.
	MADocument *copy = [[MADocument alloc] initWithFileURL:copyURL];
	{
		BOOL opened = [self openDocument:copy error:&error];
		XCTAssertTrue(opened, @"copy reopen failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(copy.publicationLoadState, MADDocumentPublicationLoadStateMissing);
	XCTAssertNil(copy.currentResult);
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:copy errors:&errors], @"copy refresh failed: %@", errors.firstObject);
	XCTAssertTrue(copy.resultVerified);
	XCTAssertNotEqualObjects(copy.currentResult.identifier, originalGeneration);
	XCTAssertEqual(copy.currentResult.numberOfRows, (NSUInteger)2);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:copy error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testExternalReplacementRefusesRefreshAndPreservesPriorPublication {
	NSString *directory = [self newTemporaryDirectory];
	NSString *replacementDirectory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSString *replacementPath = [self buildItemsReportInDirectory:replacementDirectory rowCount:3 error:&error];
	XCTAssertNotNil(replacementPath, @"replacement fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	MADDataResult *priorResult = document.currentResult;
	NSData *priorManifest = [self manifestDataForDocument:document];
	NSData *replacementBytes = [NSData dataWithContentsOfFile:replacementPath];
	XCTAssertTrue([replacementBytes writeToURL:madURL options:NSDataWritingAtomic error:&error], @"%@", error);

	errors = nil;
	BOOL refreshed = [self runRefreshChainForDocument:document errors:&errors];
	XCTAssertFalse(refreshed, @"refresh accepted a replaced document definition");
	XCTAssertGreaterThan(errors.count, (NSUInteger)0);
	XCTAssertTrue([errors.firstObject.localizedDescription containsString:@"changed on disk"] ||
				  [errors.firstObject.localizedDescription containsString:@"Reopen"], @"unexpected error: %@", errors.firstObject);
	XCTAssertEqual(document.currentResult, priorResult, @"external replacement replaced the prior result");
	XCTAssertEqualObjects([self manifestDataForDocument:document], priorManifest);
	XCTAssertTrue([[NSData dataWithContentsOfURL:madURL] isEqualToData:replacementBytes], @"refresh modified the external file");
	NSError *exportError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&exportError],
				   @"a result for the replaced definition must not verify");
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testMissingCorruptAndLegacyCachesAreRefusedAndRefreshRecovers {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];

	// First use: no cache, no automatic network access.
	MADocument *fresh = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:fresh error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(fresh.publicationLoadState, MADDocumentPublicationLoadStateMissing);
	XCTAssertNil(fresh.currentResult);
	NSError *missingError = nil;
	XCTAssertFalse([fresh verifyCurrentResultForExportWithError:&missingError]);
	XCTAssertEqual(missingError.domain, MADocumentErrorDomain);
	XCTAssertEqual(missingError.code, MADocumentErrorResultMissing);
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:fresh errors:&errors], @"first refresh failed: %@", errors.firstObject);
	XCTAssertTrue(fresh.resultVerified);
	NSString *generation = fresh.currentResult.identifier;
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:fresh error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// A damaged modern receipt fails closed with an actionable message.
	NSURL *cacheDirectory = fresh.urlDataTableCache.URLByDeletingLastPathComponent;
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
	NSData *goodManifest = [NSData dataWithContentsOfURL:manifestURL];
	XCTAssertTrue([[NSData dataWithBytes:"{" length:1] writeToURL:manifestURL options:NSDataWritingAtomic error:NULL]);
	MADocument *corrupt = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:corrupt error:&error];
		XCTAssertTrue(opened, @"corrupt open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(corrupt.publicationLoadState, MADDocumentPublicationLoadStateInvalid);
	XCTAssertNil(corrupt.currentResult);
	XCTAssertNotNil(corrupt.publicationLoadError);
	XCTAssertFalse([corrupt.publicationLoadError.localizedDescription containsString:@"headless engine"]);
	XCTAssertFalse([corrupt.publicationLoadError.localizedDescription containsString:@"receipt"]);
	XCTAssertTrue([[NSData dataWithContentsOfURL:manifestURL] isEqualToData:
				   [NSData dataWithBytes:"{" length:1]], @"open rewrote the damaged receipt");
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:corrupt errors:&errors], @"refresh over damaged receipt failed: %@", errors.firstObject);
	XCTAssertTrue(corrupt.resultVerified);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:corrupt error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// A genuine pre-receipt stable map is obsolete, not silently revived.
	XCTAssertNotNil(goodManifest);
	NSFileManager *fm = [NSFileManager defaultManager];
	XCTAssertTrue([goodManifest writeToURL:manifestURL options:NSDataWritingAtomic error:NULL]);
	XCTAssertTrue([fm removeItemAtURL:manifestURL error:NULL]);
	XCTAssertTrue([fm removeItemAtURL:[cacheDirectory URLByAppendingPathComponent:@"publication-format.json"] error:NULL]);
	NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:cacheDirectory.path error:NULL];
	NSString *stableName = fresh.urlDataTableCache.lastPathComponent;
	for (NSString *name in names) {
		if ([name.pathExtension isEqualToString:@"mdcache"] && ![name isEqualToString:stableName]) {
			[fm removeItemAtPath:[cacheDirectory.path stringByAppendingPathComponent:name] error:NULL];
		}
	}
	MADocument *legacy = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:legacy error:&error];
		XCTAssertTrue(opened, @"legacy open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(legacy.publicationLoadState, MADDocumentPublicationLoadStateLegacy);
	XCTAssertNil(legacy.currentResult, @"an obsolete legacy cache was read as current");
	XCTAssertNotNil(legacy.publicationLoadError);
	XCTAssertFalse([legacy.publicationLoadError.localizedDescription containsString:@"headless engine"]);
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:legacy errors:&errors], @"refresh over legacy cache failed: %@", errors.firstObject);
	XCTAssertTrue(legacy.resultVerified);
	NSDictionary *manifest = nil;
	XCTAssertEqual(MADPublicationReadReceiptWithParameters(legacy, nil, &manifest, &error), MADPublicationReceiptStateValid, @"%@", error);
	XCTAssertNotEqualObjects(manifest[@"generation"], generation);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:legacy error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

#pragma mark - In-flight refresh, saves and cancellation

- (void)testSaveAsDuringInFlightRefreshIsRefusedAndPublicationPreserved {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"baseline failed: %@", errors.firstObject);
	MADDataResult *baseline = document.currentResult;
	NSData *baselineManifest = [self manifestDataForDocument:document];
	NSData *baselineBytes = [NSData dataWithContentsOfURL:madURL];
	XCTAssertTrue([self rewriteItemsSourceAtURL:sourceURL rowCount:3 error:&error], @"%@", error);

	MADTestPausedRefreshOperation *refresh = [[MADTestPausedRefreshOperation alloc] initWithDocument:document];
	MADOperationQueue *queue = [self startRefreshChainForDocument:document refreshOperation:refresh];
	[self pumpUntil:^BOOL{ return refresh.pausedAtCommit; } timeout:10.0];
	XCTAssertTrue(refresh.pausedAtCommit, @"refresh never reached the commitment boundary");
	XCTAssertNotNil(document.pendingResult, @"no staged result while paused at commit");

	NSURL *copyURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"copy.mad"]];
	NSError *saveError = nil;
	BOOL wrote = [document writeContents:nil
								   toURL:copyURL
						forSaveOperation:UIDocumentSaveForCreating
					 originalContentsURL:nil
								   error:&saveError];
	XCTAssertFalse(wrote, @"Save As was accepted while a refresh was in flight");
	XCTAssertEqualObjects(saveError.domain, MADocumentErrorDomain);
	XCTAssertEqual(saveError.code, MADocumentErrorSaveDuringRefresh);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:copyURL.path],
				   @"refused Save As created a destination");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:madURL], baselineBytes,
						  @"refused Save As changed the current document");
	XCTAssertEqual(document.currentResult, baseline);
	XCTAssertNotNil(document.pendingResult, @"refused Save As discarded the staged result");
	XCTAssertEqualObjects([self manifestDataForDocument:document], baselineManifest);

	refresh.releaseCommit = YES;
	[self pumpUntil:^BOOL{ return refresh.isFinished; } timeout:30.0];
	(void)queue;
	XCTAssertTrue(refresh.isFinished, @"refresh did not finish after the commit was released");
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"refresh failed: %@", refresh.errors.firstObject);
	XCTAssertNotEqualObjects(document.currentResult.identifier, baseline.identifier);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)3);
	XCTAssertTrue(document.resultVerified);
	NSDictionary *manifest = nil;
	XCTAssertEqual(MADPublicationReadReceiptWithParameters(document, nil, &manifest, &error),
				   MADPublicationReceiptStateValid, @"%@", error);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:copyURL.path]);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testSamePathSaveDuringInFlightRefreshBindsNewDefinitionDigest {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"baseline failed: %@", errors.firstObject);
	XCTAssertTrue([self rewriteItemsSourceAtURL:sourceURL rowCount:3 error:&error], @"%@", error);
	[self backdateGutsForURL:madURL];
	NSString *digestBefore = MADPublicationFileSHA256(madURL);

	MADTestPausedRefreshOperation *refresh = [[MADTestPausedRefreshOperation alloc] initWithDocument:document];
	MADOperationQueue *queue = [self startRefreshChainForDocument:document refreshOperation:refresh];
	[self pumpUntil:^BOOL{ return refresh.pausedAtCommit; } timeout:10.0];
	XCTAssertTrue(refresh.pausedAtCommit);
	XCTAssertNotNil(document.pendingResult);

	__block BOOL saved = NO;
	[document saveToURL:madURL forSaveOperation:UIDocumentSaveForOverwriting completionHandler:^(BOOL success) {
		saved = success;
	}];
	XCTAssertTrue(saved, @"same-path save during refresh failed");
	NSString *digestAfterSave = MADPublicationFileSHA256(madURL);
	XCTAssertNotEqualObjects(digestBefore, digestAfterSave, @"save did not change archive bytes");

	refresh.releaseCommit = YES;
	[self pumpUntil:^BOOL{ return refresh.isFinished; } timeout:30.0];
	(void)queue;
	XCTAssertTrue(refresh.isFinished);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"refresh failed after same-path save: %@", refresh.errors.firstObject);
	XCTAssertTrue(document.resultVerified, @"saved-during-refresh result is not verified");
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)3);
	NSDictionary *manifest = nil;
	XCTAssertEqual(MADPublicationReadReceiptWithParameters(document, nil, &manifest, &error),
				   MADPublicationReceiptStateValid, @"%@", error);
	NSString *publishedDigest = MADPublicationFileSHA256(madURL);
	XCTAssertEqualObjects(manifest[@"definitionSha256"], publishedDigest);
	NSString *generation = document.currentResult.identifier;
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// Offline reopen proves the refresh bound the saved definition bytes.
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL
														 toURL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"offline.sqlite3"]]
														 error:NULL]);
	MADocument *reopened = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:reopened error:&error];
		XCTAssertTrue(opened, @"reopen failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(reopened.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertEqualObjects(reopened.currentResult.identifier, generation);
	XCTAssertEqual(reopened.currentResult.numberOfRows, (NSUInteger)3);
	XCTAssertTrue(reopened.resultVerified);
	NSError *exportError = nil;
	XCTAssertTrue([reopened verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:reopened error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testCancelledRefreshKeepsPriorVerifiedPublicationAndCleansStaging {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"baseline failed: %@", errors.firstObject);
	MADDataResult *baseline = document.currentResult;
	NSString *baselineGeneration = baseline.identifier;
	NSDate *baselineDate = [document publishedAtForResult:baseline];
	NSData *baselineManifest = [self manifestDataForDocument:document];
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	XCTAssertTrue([self rewriteItemsSourceAtURL:sourceURL rowCount:3 error:&error], @"%@", error);

	MADTestPausedRefreshOperation *refresh = [[MADTestPausedRefreshOperation alloc] initWithDocument:document];
	MADOperationQueue *queue = [self startRefreshChainForDocument:document refreshOperation:refresh];
	[self pumpUntil:^BOOL{ return refresh.pausedAtCommit; } timeout:10.0];
	XCTAssertTrue(refresh.pausedAtCommit);
	XCTAssertNotNil(document.pendingResult);
	NSString *stagedGeneration = document.pendingResult.identifier;

	[refresh cancel];
	[self pumpUntil:^BOOL{ return refresh.isFinished; } timeout:30.0];
	(void)queue;
	XCTAssertTrue(refresh.isFinished);
	XCTAssertTrue(refresh.cancelledBeforeCommit, @"cancel did not take effect before the commitment boundary");
	XCTAssertFalse(refresh.lateCancellationIgnored);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)1);
	XCTAssertEqual(refresh.errors.firstObject.code, MADOperationRefreshErrorCancelled);
	XCTAssertEqual(document.currentResult, baseline);
	XCTAssertEqualObjects(document.currentResult.identifier, baselineGeneration);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertTrue(document.resultVerified);
	XCTAssertEqualObjects([document publishedAtForResult:document.currentResult], baselineDate);
	XCTAssertEqualObjects([self manifestDataForDocument:document], baselineManifest);
	XCTAssertNil(document.pendingResult);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);

	// Staging owned by the cancelled refresh was discarded; the prior published
	// generation's retained map and reader pin remain intact.
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:cacheDirectory.path error:NULL];
	NSUInteger unexpected = 0;
	for (NSString *name in names) {
		if ([name hasPrefix:@"mad-stage-"] || [name hasPrefix:@".mad-stage"]) unexpected++;
		if (stagedGeneration.length > 0 && [name containsString:stagedGeneration]) unexpected++;
	}
	XCTAssertEqual(unexpected, (NSUInteger)0, @"cancelled refresh left staging behind: %@", names);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

#pragma mark - Layout edits vs query changes, isolation, fresh process

- (void)testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	MADDataResult *result = document.currentResult;
	NSString *generation = result.identifier;
	NSData *manifestBefore = [self manifestDataForDocument:document];
	NSUInteger queryRevision = document.storeContext.queryChangeRevision;

	// Move the source away: layout edits and formatting must reuse the verified rows.
	NSURL *offlineURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"offline.sqlite3"]];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);

	RptqStoreContext *context = document.storeContext;
	RptqQueryField *existingField = nil;
	RptqQueryField *amountField = nil;
	for (RptqQueryField *field in [context objectsForEntity:@"RptqQueryField"]) {
		if ([field.databaseSchemaField.name isEqualToString:@"name"]) existingField = field;
		if ([field.databaseSchemaField.name isEqualToString:@"amount"]) amountField = field;
	}
	XCTAssertNotNil(existingField, @"fixture query has no name field");
	XCTAssertNotNil(amountField, @"fixture query has no amount field");
	RptqDocumentElementLabelDataField *existingLabel = (RptqDocumentElementLabelDataField *)[[context objectsForEntity:@"RptqDocumentElementLabelDataField"] firstObject];
	XCTAssertNotNil(existingLabel);
	existingLabel.text = @"Amount (edited style)";
	existingLabel.fontsize = 14.0;
	RptqDocumentSection *detail = document.activeDocumentModel.hasDetailSection;
	XCTAssertTrue(context.hasChanges, @"layout edits did not mark the store dirty");
	XCTAssertEqual(context.queryChangeRevision, queryRevision,
				   @"layout edits advanced the query result revision");
	XCTAssertFalse(document.isCurrentResultStaleForQueryChange);
	XCTAssertTrue(document.resultVerified, @"layout edit invalidated the verified rows");
	XCTAssertFalse([document isCurrentResultIncompleteForCurrentLayout]);
	XCTAssertFalse(document.isDesignPreviewMode);
	XCTAssertEqual(document.currentResult, result, @"layout edit replaced the row result");
	XCTAssertEqualObjects(document.currentResult.identifier, generation);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError],
				  @"layout edit refused export of verified rows: %@", exportError);

	[document formatContentChange];
	XCTAssertNil(document.reportFormatter.renderError, @"layout reformat failed: %@", document.reportFormatter.renderError);
	XCTAssertGreaterThan(document.numberOfPages, (NSUInteger)0,
						 @"layout edit produced no pages from the reused rows");
	XCTAssertEqual(document.currentResult, result, @"reformat replaced the row result");

	// A label for an already materialized field reuses the verified rows and
	// renders its value offline without a refresh.
	RptqDocumentElementLabelDataField *materializedLabel = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	materializedLabel.type = MADPrintPageElementTypeLabelDynamic;
	materializedLabel.referencesQueryField = amountField;
	materializedLabel.fieldID = @"amount";
	materializedLabel.tableID = @"items";
	materializedLabel.text = @"Amount copy";
	[materializedLabel setSizeWidth:120.0f height:20.0f];
	[detail addDocumentObject:materializedLabel withDropPoint:CGPointMake(12.0, 60.0) managedObjectContext:context];
	XCTAssertEqual(context.queryChangeRevision, queryRevision);
	XCTAssertFalse([document isCurrentResultIncompleteForCurrentLayout]);
	XCTAssertTrue(document.resultVerified);
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError],
				  @"label for a materialized field refused export: %@", exportError);

	// A label for an existing query field that was not materialized is a safe
	// design preview: explicit placeholder, export refused, prior receipt kept.
	RptqDocumentElementLabelDataField *added = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	added.type = MADPrintPageElementTypeLabelDynamic;
	added.referencesQueryField = existingField;
	added.fieldID = @"name";
	added.tableID = @"items";
	added.text = @"Name";
	[added setSizeWidth:120.0f height:20.0f];
	[detail addDocumentObject:added withDropPoint:CGPointMake(12.0, 30.0) managedObjectContext:context];
	XCTAssertTrue(context.hasChanges, @"layout edit did not mark the store dirty");
	XCTAssertEqual(context.queryChangeRevision, queryRevision,
				   @"adding a label advanced the query result revision");
	XCTAssertFalse(document.isCurrentResultStaleForQueryChange);
	XCTAssertTrue([document isCurrentResultIncompleteForCurrentLayout],
				  @"a label for an unmaterialized field was reported complete");
	XCTAssertTrue(document.isDesignPreviewMode,
				  @"an unmaterialized existing field did not enter safe design preview");
	XCTAssertTrue(document.resultVerified, @"the prior verified result was discarded");
	XCTAssertEqual(document.currentResult, result, @"preview replaced the prior row result");
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore,
						  @"adding a label rewrote the publication receipt");
	exportError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&exportError]);
	XCTAssertEqual(exportError.domain, MADocumentErrorDomain);
	XCTAssertEqual(exportError.code, MADocumentErrorResultIncomplete);
	[document formatContentChange];
	XCTAssertNil(document.reportFormatter.renderError, @"preview reformat failed: %@", document.reportFormatter.renderError);
	NSError *previewError = nil;
	NSArray<NSString *> *previewTexts = [self renderedLineTextsForDocument:document pageIndex:0 error:&previewError];
	XCTAssertNotNil(previewTexts, @"preview page build failed: %@", previewError);
	NSUInteger missingFieldLines = 0;
	NSUInteger missingFieldNameLines = 0;
	NSUInteger valueLines = 0;
	for (NSString *text in previewTexts) {
		if ([text containsString:@"Missing field"]) {
			missingFieldLines++;
			if ([text containsString:@"name"]) missingFieldNameLines++;
		} else if (text.length > 0) {
			valueLines++;
		}
	}
	XCTAssertEqual(missingFieldLines, (NSUInteger)2,
				   @"preview did not show one localized missing-field placeholder per row: %@", previewTexts);
	XCTAssertEqual(missingFieldNameLines, (NSUInteger)2,
				   @"preview placeholder did not name the missing field: %@", previewTexts);
	XCTAssertGreaterThan(valueLines, (NSUInteger)0,
						 @"materialized amount labels rendered blank offline: %@", previewTexts);

	// A projection change (adding an output field) leaves row semantics intact:
	// the prior rows may be previewed only as a clearly labelled design preview,
	// never as verified, and the publication receipt is not rewritten.
	RptqQuery *query = (RptqQuery *)[context objectForEntity:@"RptqQuery" identifier:100];
	XCTAssertNotNil(query);
	RptqQueryTable *queryTable = [MADocumentSortedObjectsForTest(context, @"RptqQueryTable") firstObject];
	XCTAssertNotNil(queryTable);
	id idSchemaField = nil;
	for (id schemaField in [context objectsForEntity:@"RptqDatabaseSchemaField"]) {
		if ([[schemaField valueForKey:@"name"] isEqualToString:@"id"]) { idSchemaField = schemaField; break; }
	}
	XCTAssertNotNil(idSchemaField);
	RptqQueryField *projected = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	[projected setValue:idSchemaField forKey:@"databaseSchemaField"];
	[projected setValue:queryTable forKey:@"inQueryTable"];
	NSMutableArray *fields = [queryTable.hasQueryFields.allObjects mutableCopy] ?: [NSMutableArray array];
	[fields addObject:projected];
	[queryTable setValue:[NSSet setWithArray:fields] forKey:@"hasQueryFields"];
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange);
	XCTAssertFalse(document.resultVerified, @"a prior snapshot was relabelled verified for a changed query");
	XCTAssertTrue([document canDesignPreviewCurrentResult],
				  @"projection-only change lost safe design preview eligibility");
	XCTAssertTrue(document.isDesignPreviewMode);
	XCTAssertEqual(document.currentResult, result, @"query edit discarded the prior preview rows");
	NSError *staleError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&staleError]);
	XCTAssertEqual(staleError.domain, MADocumentErrorDomain);
	XCTAssertEqual(staleError.code, MADocumentErrorResultStale);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore,
						  @"query edit rewrote the publication receipt");

	// A newly created query field is not in the prior materialized columns: a
	// label bound to it is incomplete and previews a placeholder, while the
	// projection-only row semantics still allow safe design preview.
	RptqDocumentElementLabelDataField *projectedLabel = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	projectedLabel.type = MADPrintPageElementTypeLabelDynamic;
	projectedLabel.referencesQueryField = projected;
	projectedLabel.fieldID = @"id";
	projectedLabel.tableID = @"items";
	projectedLabel.text = @"Projected";
	[projectedLabel setSizeWidth:120.0f height:20.0f];
	[detail addDocumentObject:projectedLabel withDropPoint:CGPointMake(12.0, 6.0) managedObjectContext:context];
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange);
	XCTAssertTrue([document isCurrentResultIncompleteForCurrentLayout],
				  @"a newly created unmaterialized query field was reported complete");
	XCTAssertTrue(document.isDesignPreviewMode);
	XCTAssertFalse(document.resultVerified);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	[document formatContentChange];
	XCTAssertNil(document.reportFormatter.renderError, @"projection preview failed: %@", document.reportFormatter.renderError);
	NSError *projectedError = nil;
	NSArray<NSString *> *projectedTexts = [self renderedLineTextsForDocument:document pageIndex:0 error:&projectedError];
	XCTAssertNotNil(projectedTexts, @"new-field preview page build failed: %@", projectedError);
	BOOL sawProjectedPlaceholder = NO;
	for (NSString *text in projectedTexts) {
		if ([text containsString:@"Missing field"]) { sawProjectedPlaceholder = YES; break; }
	}
	XCTAssertTrue(sawProjectedPlaceholder, @"newly created field did not preview a placeholder: %@", projectedTexts);

	// A source change alters row semantics: the preview is refused and the user
	// must refresh; the prior files and receipt are untouched.
	id credential = [[context objectsForEntity:@"RptqDatabaseCredentals"] firstObject];
	XCTAssertNotNil(credential);
	[credential setValue:@"elsewhere.sqlite3" forKey:@"host"];
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange);
	XCTAssertFalse(document.canDesignPreviewCurrentResult,
				   @"a changed source was accepted as a safe design preview");
	XCTAssertFalse(document.isDesignPreviewMode);
	XCTAssertFalse(document.resultVerified);
	staleError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&staleError]);
	XCTAssertEqual(staleError.code, MADocumentErrorResultStale);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testSecondDocumentInterleavedRefreshKeepsIdentityIsolated {
	NSString *directoryA = [self newTemporaryDirectory];
	NSString *directoryB = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *pathA = [self buildItemsReportInDirectory:directoryA rowCount:2 error:&error];
	NSString *pathB = [self buildItemsReportInDirectory:directoryB rowCount:4 error:&error];
	XCTAssertNotNil(pathA, @"fixture A failed: %@", error);
	XCTAssertNotNil(pathB, @"fixture B failed: %@", error);
	MADocument *documentA = [[MADocument alloc] initWithFileURL:[NSURL fileURLWithPath:pathA]];
	MADocument *documentB = [[MADocument alloc] initWithFileURL:[NSURL fileURLWithPath:pathB]];
	{
		BOOL opened = [self openDocument:documentA error:&error];
		XCTAssertTrue(opened, @"open A failed: %@", error);
		if (!opened) return;
	}
	{
		BOOL opened = [self openDocument:documentB error:&error];
		XCTAssertTrue(opened, @"open B failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:documentA errors:&errors], @"baseline A failed: %@", errors.firstObject);
	MADDataResult *baselineA = documentA.currentResult;

	MADTestPausedRefreshOperation *refreshA = [[MADTestPausedRefreshOperation alloc] initWithDocument:documentA];
	MADOperationQueue *queueA = [self startRefreshChainForDocument:documentA refreshOperation:refreshA];
	[self pumpUntil:^BOOL{ return refreshA.pausedAtCommit; } timeout:10.0];
	XCTAssertTrue(refreshA.pausedAtCommit);
	XCTAssertNotNil(documentA.pendingResult);

	// Document B refreshes to completion while A is held before commit.
	XCTAssertTrue([self runRefreshChainForDocument:documentB errors:&errors], @"B refresh failed: %@", errors.firstObject);
	XCTAssertTrue(documentB.resultVerified);
	XCTAssertEqual(documentB.currentResult.numberOfRows, (NSUInteger)4);
	NSString *generationB = documentB.currentResult.identifier;
	XCTAssertEqualObjects(documentA.currentResult.identifier, baselineA.identifier);
	XCTAssertNotEqualObjects(documentA.currentResult.identifier, generationB);

	refreshA.releaseCommit = YES;
	[self pumpUntil:^BOOL{ return refreshA.isFinished; } timeout:30.0];
	(void)queueA;
	XCTAssertTrue(refreshA.isFinished);
	XCTAssertEqual(refreshA.errors.count, (NSUInteger)0, @"A refresh failed: %@", refreshA.errors.firstObject);
	XCTAssertTrue(documentA.resultVerified);
	XCTAssertEqual(documentA.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertEqual(documentB.currentResult.numberOfRows, (NSUInteger)4);
	XCTAssertEqualObjects(documentB.currentResult.identifier, generationB);
	XCTAssertNotEqualObjects(documentA.currentResult.identifier, generationB);
	XCTAssertNotEqualObjects(documentA.urlDataTableCache.URLByDeletingLastPathComponent.path,
							 documentB.urlDataTableCache.URLByDeletingLastPathComponent.path);
	NSError *exportError = nil;
	XCTAssertTrue([documentA verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	XCTAssertTrue([documentB verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:documentA error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:documentB error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (NSURL *)freshProcessDirectoryURL {
	NSURL *documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
	NSURL *directory = [documents URLByAppendingPathComponent:@"MADUX3FreshProcess" isDirectory:YES];
	return directory;
}

- (void)testFreshProcessAAACreateVerifiedFixture {
	NSURL *directory = [self freshProcessDirectoryURL];
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm removeItemAtURL:directory error:NULL];
	XCTAssertTrue([fm createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSString *directoryPath = directory.path;
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directoryPath rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	NSString *generation = document.currentResult.identifier;
	NSDate *published = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(published);
	NSString *amountKey = [self columnKeyContaining:@"amount" forResult:document.currentResult];
	NSNumber *firstAmount = [self valueAtRow:0 column:amountKey forResult:document.currentResult];
	NSUInteger expectedRows = document.currentResult.numberOfRows;
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}

	// Remove the source so the second test process can only reopen offline.
	NSURL *sourceURL = [NSURL fileURLWithPath:[directoryPath stringByAppendingPathComponent:@"items.sqlite3"]];
	NSURL *offlineURL = [NSURL fileURLWithPath:[directoryPath stringByAppendingPathComponent:@"items.offline.sqlite3"]];
	XCTAssertTrue([fm moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);
	NSDictionary *marker = @{
		@"generation": generation ?: @"",
		@"publishedAt": @(published.timeIntervalSince1970),
		@"rows": @(expectedRows),
		@"firstAmount": firstAmount ?: @0,
	};
	XCTAssertTrue([marker writeToURL:[directory URLByAppendingPathComponent:@"marker.plist"] atomically:YES],
				  @"could not write the fresh-process marker");
	[self.createdDirectories removeObject:directoryPath];
}

- (void)testFreshProcessReopenVerifiedFixtureOffline {
	NSURL *directory = [self freshProcessDirectoryURL];
	NSURL *markerURL = [directory URLByAppendingPathComponent:@"marker.plist"];
	NSDictionary *marker = [NSDictionary dictionaryWithContentsOfURL:markerURL];
	if (marker == nil) {
		XCTSkip(@"Run testFreshProcessAAACreateVerifiedFixture in a separate test process first.");
	}
	NSURL *madURL = [directory URLByAppendingPathComponent:@"items.mad"];
	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"fresh-process offline open failed: %@", error);
		if (!opened) return;
	}
	XCTAssertEqual(document.publicationLoadState, MADDocumentPublicationLoadStateVerified);
	XCTAssertNil(document.publicationLoadError);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqualObjects(document.currentResult.identifier, marker[@"generation"]);
	XCTAssertEqual(document.currentResult.numberOfRows, [marker[@"rows"] unsignedIntegerValue]);
	NSDate *published = [document publishedAtForResult:document.currentResult];
	XCTAssertNotNil(published);
	XCTAssertEqualWithAccuracy(published.timeIntervalSince1970, [marker[@"publishedAt"] doubleValue], 1.0);
	NSString *amountKey = [self columnKeyContaining:@"amount" forResult:document.currentResult];
	XCTAssertNotNil(amountKey);
	XCTAssertEqualObjects([self valueAtRow:0 column:amountKey forResult:document.currentResult], marker[@"firstAmount"]);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

#pragma mark - Publication supersession, manifest identity and binding semantics

// A refresh that passed its first pending check, then was superseded while it
// prepared publication pins, must revalidate at the commit boundary: it refuses
// without publishing, never clears the newer pending result, preserves the prior
// verified publication and removes only its own staged resources.
- (void)testSupersededRefreshCannotPublishOrClearNewerPendingState {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	MADTestPausedPinDocument *document = [[MADTestPausedPinDocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"baseline failed: %@", errors.firstObject);
	MADDataResult *baseline = document.currentResult;
	NSString *baselineGeneration = baseline.identifier;
	NSDate *baselineDate = [document publishedAtForResult:baseline];
	NSData *baselineManifest = [self manifestDataForDocument:document];
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	XCTAssertTrue([self rewriteItemsSourceAtURL:sourceURL rowCount:3 error:&error], @"%@", error);

	document.pauseAtPinnedResult = YES;
	MADOperationRefresh *refreshA = [[MADOperationRefresh alloc] initWithDocument:document];
	MADOperationQueue *queueA = [self startRefreshChainForDocument:document refreshOperation:refreshA];
	[self pumpUntil:^BOOL{ return document.pausedAtPinnedResult; } timeout:15.0];
	XCTAssertTrue(document.pausedAtPinnedResult, @"refresh A never reached the publication pin hook");
	XCTAssertNotNil(document.pendingResult);
	NSString *generationA = document.pendingResult.identifier;
	XCTAssertTrue([generationA containsString:@"-"] || generationA.length > 0);

	// Refresh B begins while A is paused after its pending-identity check.
	MADDataResult *pendingB = [document beginRefreshResultWithError:&error];
	XCTAssertNotNil(pendingB, @"newer refresh B could not stage: %@", error);
	NSString *generationB = pendingB.identifier;
	XCTAssertNotEqualObjects(generationA, generationB);
	XCTAssertEqual(document.pendingResult, pendingB);

	document.releasePinnedResult = YES;
	[self pumpUntil:^BOOL{ return refreshA.isFinished; } timeout:30.0];
	(void)queueA;
	XCTAssertTrue(refreshA.isFinished);
	XCTAssertGreaterThan(refreshA.errors.count, (NSUInteger)0, @"superseded refresh published successfully");
	NSString *message = refreshA.errors.firstObject.localizedDescription ?: @"";
	XCTAssertTrue([message containsString:@"superseded"] || [message containsString:@"newer refresh"],
				  @"unexpected stale refusal: %@", refreshA.errors.firstObject);
	XCTAssertEqual(document.currentResult, baseline);
	XCTAssertEqualObjects(document.currentResult.identifier, baselineGeneration);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertTrue(document.resultVerified);
	XCTAssertEqualObjects([document publishedAtForResult:document.currentResult], baselineDate);
	XCTAssertEqualObjects([self manifestDataForDocument:document], baselineManifest);
	XCTAssertEqual(document.pendingResult, pendingB,
				   @"superseded work cleared the newer pending result");
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange == NO);

	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:cacheDirectory.path error:NULL];
	for (NSString *name in names) {
		XCTAssertFalse([name containsString:generationA],
					   @"superseded refresh left owned staging or a pin behind: %@", names);
	}
	XCTAssertTrue([names containsObject:[@".mad-stage-" stringByAppendingString:generationB]],
				  @"newer pending staging was removed: %@", names);
	NSPredicate *baselinePinPredicate = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@",
		[@".mad-serve-pin-" stringByAppendingString:baselineGeneration]];
	XCTAssertGreaterThan([names filteredArrayUsingPredicate:baselinePinPredicate].count, (NSUInteger)0,
						 @"baseline pin was touched: %@", names);

	NSError *discardError = [document discardPendingResult:pendingB];
	XCTAssertNil(discardError, @"discarding B failed: %@", discardError);
	XCTAssertNil(document.pendingResult);
	names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:cacheDirectory.path error:NULL];
	XCTAssertFalse([names containsObject:[@".mad-stage-" stringByAppendingString:generationB]],
				   @"discarding B left its staging marker: %@", names);
	XCTAssertEqual(document.currentResult, baseline);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);

	// A complete refresh after the refused one still publishes and verifies.
	errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"recovery refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertNotEqualObjects(document.currentResult.identifier, baselineGeneration);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)3);
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

// The publication manifest installed after commit must be the one captured while
// the shared publication lock was held for this transaction, not a later disk read.
- (void)testCommittedPublicationManifestMatchesInstalledResultDespiteReceiptReplacement {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADTestManifestSwapDocument *document = [[MADTestManifestSwapDocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	document.swapManifestInCommitObserver = YES;
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	MADDataResult *result = document.currentResult;
	XCTAssertNotNil(result);
	NSDictionary *installedManifest = document.execution.currentPublicationManifest;
	XCTAssertNotNil(installedManifest);
	XCTAssertEqualObjects(installedManifest[@"generation"], result.identifier,
						  @"installed manifest does not describe the installed result");
	NSData *diskData = [NSData dataWithContentsOfURL:
		[document.urlDataTableCache.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"generation.json"]];
	id diskManifest = diskData != nil ? [NSJSONSerialization JSONObjectWithData:diskData options:0 error:NULL] : nil;
	XCTAssertTrue([diskManifest isKindOfClass:[NSDictionary class]]);
	XCTAssertEqualObjects(((NSDictionary *)diskManifest)[@"generation"], @"EXTERNAL-REPLACED-GENERATION",
						  @"commit observer did not replace the receipt");
	XCTAssertNotNil([document publishedAtForResult:result]);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testParameterAndTypedBindingChangesInvalidateVerification {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSUInteger queryRevision = document.storeContext.queryChangeRevision;
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	MADDataResult *baseline = document.currentResult;
	NSString *generationA = baseline.identifier;
	NSData *manifestBefore = [self manifestDataForDocument:document];

	// A parameter-only binding change with no store edit invalidates verification.
	document.publicationParameterValues = @{ @"p": @(1) };
	XCTAssertEqual(document.storeContext.queryChangeRevision, queryRevision);
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange, @"parameter change was not detected");
	XCTAssertFalse(document.resultVerified, @"result acquired under binding A verified for binding B");
	XCTAssertFalse([document canDesignPreviewCurrentResult]);
	XCTAssertFalse(document.isDesignPreviewMode);
	NSError *exportError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&exportError]);
	XCTAssertEqual(exportError.domain, MADocumentErrorDomain);
	XCTAssertEqual(exportError.code, MADocumentErrorResultStale);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	XCTAssertEqual(document.currentResult, baseline);

	// Same visible "1" with a different type remains a different binding.
	document.publicationParameterValues = @{ @"p": @"1" };
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange);
	XCTAssertFalse(document.resultVerified);

	// Clearing the binding restores the prior verified result untouched.
	document.publicationParameterValues = nil;
	XCTAssertFalse(document.isCurrentResultStaleForQueryChange);
	XCTAssertTrue(document.resultVerified);
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	XCTAssertEqualObjects(document.currentResult.identifier, generationA);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);

	// A refresh under an undeclared binding fails closed; the prior verified
	// publication survives and becomes usable again once the binding is cleared.
	document.publicationParameterValues = @{ @"p": @(1) };
	errors = nil;
	XCTAssertFalse([self runRefreshChainForDocument:document errors:&errors]);
	XCTAssertGreaterThan(errors.count, (NSUInteger)0);
	XCTAssertEqual(document.currentResult, baseline);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	document.publicationParameterValues = nil;
	XCTAssertTrue(document.resultVerified);
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testRowSemanticsFingerprintDistinguishesTypedAndDelimitedBindings {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:1 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	MADocument *document = [[MADocument alloc] initWithFileURL:[NSURL fileURLWithPath:path]];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSDictionary *first = @{ @"a": @"x\ny=z", @"b": @(1) };
	NSDictionary *reordered = @{ @"b": @(1), @"a": @"x\ny=z" };
	NSString *base = MADPublicationRowSemanticsFingerprint(document, first);
	XCTAssertNotNil(base);
	XCTAssertEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, reordered));
	XCTAssertNotEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\ny=z", @"b": @"1" }));
	XCTAssertNotEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\ny=z", @"b": @YES }));
	XCTAssertNotEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\ny=z", @"b": @(1.0) }));
	XCTAssertNotEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\ny=z", @"b": [NSNull null] }));
	XCTAssertNotEqualObjects(base, MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\ny=z", @"b": @"" }));

	// The old textual snapshot's delimiters could collide between these two maps.
	NSString *embedded = MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x\nparam:b=y" });
	NSString *separate = MADPublicationRowSemanticsFingerprint(document, @{ @"a": @"x", @"b": @"y" });
	XCTAssertNotNil(embedded);
	XCTAssertNotNil(separate);
	XCTAssertNotEqualObjects(embedded, separate, @"delimiter injection produced the same row-semantics identity");

	// Changing a predicate's stored literal changes row semantics.
	RptqStoreContext *context = document.storeContext;
	RptqQuery *query = (RptqQuery *)[context objectForEntity:@"RptqQuery" identifier:100];
	XCTAssertNotNil(query);
	RptqQueryPredicate *predicate = (RptqQueryPredicate *)[context insertObjectForEntity:@"RptqQueryPredicate" identifier:0];
	predicate.comparson = 0;
	predicate.leftFieldID = @"alpha";
	predicate.inQuery = query;
	NSMutableSet *predicates = [query.hasQueryPredicate mutableCopy] ?: [NSMutableSet set];
	[predicates addObject:predicate];
	[query setValue:[predicates copy] forKey:@"hasQueryPredicate"];
	NSString *withPredicate = MADPublicationRowSemanticsFingerprint(document, first);
	XCTAssertNotEqualObjects(base, withPredicate);
	predicate.leftFieldID = @"beta";
	NSString *changedPredicate = MADPublicationRowSemanticsFingerprint(document, first);
	XCTAssertNotEqualObjects(withPredicate, changedPredicate,
							  @"a predicate literal change kept the same row-semantics identity");
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	NSData *manifestBefore = [self manifestDataForDocument:document];
	RptqStoreContext *context = document.storeContext;
	NSUInteger queryRevision = context.queryChangeRevision;

	RptqDocumentElementLabelDataField *unbound = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	unbound.type = MADPrintPageElementTypeLabelDynamic;
	unbound.text = @"Unbound";
	[unbound setSizeWidth:100.0f height:20.0f];
	RptqDocumentSection *detail = document.activeDocumentModel.hasDetailSection;
	[detail addDocumentObject:unbound withDropPoint:CGPointMake(12.0, 90.0) managedObjectContext:context];
	XCTAssertEqual(context.queryChangeRevision, queryRevision);
	XCTAssertTrue([document isCurrentResultIncompleteForCurrentLayout]);
	XCTAssertTrue(document.isDesignPreviewMode);
	NSError *exportError = nil;
	XCTAssertFalse([document verifyCurrentResultForExportWithError:&exportError]);
	XCTAssertEqual(exportError.code, MADocumentErrorResultIncomplete);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	[document formatContentChange];
	NSError *renderError = nil;
	NSArray<NSString *> *unboundTexts = [self renderedLineTextsForDocument:document pageIndex:0 error:&renderError];
	XCTAssertNotNil(unboundTexts, @"unbound-label preview failed: %@", renderError);
	NSString *unboundPlaceholder = NSLocalizedString(@"[Missing field]", @"Design preview placeholder for an unbound data field.");
	NSPredicate *placeholderPredicate = [NSPredicate predicateWithFormat:@"SELF == %@", unboundPlaceholder];
	NSArray<NSString *> *unboundPlaceholders = [unboundTexts filteredArrayUsingPredicate:placeholderPredicate];
	XCTAssertEqual(unboundPlaceholders.count, (NSUInteger)2,
		@"unbound label did not render the localized placeholder per row: %@", unboundTexts);

	// An invalid binding (query field without a schema field) is also incomplete.
	RptqQueryTable *queryTable = [MADocumentSortedObjectsForTest(context, @"RptqQueryTable") firstObject];
	RptqQueryField *invalidField = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	[invalidField setValue:queryTable forKey:@"inQueryTable"];
	NSMutableArray *fields = [queryTable.hasQueryFields.allObjects mutableCopy] ?: [NSMutableArray array];
	[fields addObject:invalidField];
	[queryTable setValue:[NSSet setWithArray:fields] forKey:@"hasQueryFields"];
	RptqDocumentElementLabelDataField *invalidLabel = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	invalidLabel.type = MADPrintPageElementTypeLabelDynamic;
	invalidLabel.referencesQueryField = invalidField;
	invalidLabel.text = @"Invalid";
	[invalidLabel setSizeWidth:100.0f height:20.0f];
	[detail addDocumentObject:invalidLabel withDropPoint:CGPointMake(12.0, 114.0) managedObjectContext:context];
	XCTAssertTrue(document.isCurrentResultStaleForQueryChange);
	XCTAssertTrue([document isCurrentResultIncompleteForCurrentLayout]);
	XCTAssertTrue(document.isDesignPreviewMode);
	XCTAssertFalse(document.resultVerified);
	XCTAssertEqualObjects([self manifestDataForDocument:document], manifestBefore);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

- (void)testLegitimateNullEmptyAndZeroValuesAreNotMissingFields {
	NSString *directory = [self newTemporaryDirectory];
	NSError *error = nil;
	NSString *path = [self buildItemsReportInDirectory:directory
											  rowCount:2
										   labelFields:@[@"id", @"name", @"amount"]
												 error:&error];
	XCTAssertNotNil(path, @"fixture failed: %@", error);
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	NSArray<NSString *> *updates = @[
		@"UPDATE items SET name = '', amount = 0 WHERE id = 1;",
		@"UPDATE items SET name = NULL, amount = NULL WHERE id = 2;",
	];
	BOOL updated = [self executeSQLiteAtURL:sourceURL statements:updates error:&error];
	XCTAssertTrue(updated, @"%@", error);
	NSURL *madURL = [NSURL fileURLWithPath:path];
	MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
	{
		BOOL opened = [self openDocument:document error:&error];
		XCTAssertTrue(opened, @"open failed: %@", error);
		if (!opened) return;
	}
	NSArray<NSError *> *errors = nil;
	XCTAssertTrue([self runRefreshChainForDocument:document errors:&errors], @"refresh failed: %@", errors.firstObject);
	XCTAssertTrue(document.resultVerified);
	XCTAssertFalse([document isCurrentResultIncompleteForCurrentLayout],
				   @"NULL, empty and zero values were reported as missing fields");
	XCTAssertFalse(document.isDesignPreviewMode);
	NSError *exportError = nil;
	XCTAssertTrue([document verifyCurrentResultForExportWithError:&exportError], @"%@", exportError);

	NSURL *offlineURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"offline.sqlite3"]];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtURL:sourceURL toURL:offlineURL error:NULL]);
	RptqStoreContext *context = document.storeContext;
	NSMutableDictionary<NSString *, RptqDocumentElementLabelDataField *> *labels = [NSMutableDictionary dictionary];
	for (RptqDocumentElementLabelDataField *label in [context objectsForEntity:@"RptqDocumentElementLabelDataField"]) {
		NSString *fieldName = label.referencesQueryField.databaseSchemaField.name;
		if (fieldName.length > 0 && labels[fieldName] == nil) labels[fieldName] = label;
	}
	XCTAssertNotNil(labels[@"id"]);
	XCTAssertNotNil(labels[@"name"]);
	XCTAssertNotNil(labels[@"amount"]);
	[document formatContentChange];
	XCTAssertNil(document.reportFormatter.renderError);
	NSError *renderError = nil;
	NSArray<NSString *> *texts = [self renderedLineTextsForDocument:document pageIndex:0 error:&renderError];
	XCTAssertNotNil(texts, @"legitimate-values page build failed: %@", renderError);
	XCTAssertGreaterThan(texts.count, (NSUInteger)0);
	for (NSString *text in texts) {
		XCTAssertFalse([text containsString:@"Missing field"],
					   @"NULL/empty/zero value rendered as a missing field: %@", texts);
	}
	NSUInteger emptyLines = 0;
	NSUInteger zeroLines = 0;
	for (NSString *text in texts) {
		if (text.length == 0) emptyLines++;
		if ([text isEqualToString:@"0"] || [text hasPrefix:@"0."]) zeroLines++;
	}
	XCTAssertGreaterThanOrEqual(emptyLines, (NSUInteger)3,
								@"empty string and SQL NULL values were not blank: %@", texts);
	XCTAssertGreaterThanOrEqual(zeroLines, (NSUInteger)1,
								@"numeric zero rendered blank: %@", texts);
	XCTAssertTrue([texts containsObject:@"1"], @"id value 1 missing: %@", texts);
	XCTAssertTrue([texts containsObject:@"2"], @"id value 2 missing: %@", texts);
	{
		NSError *closeError = nil;
		BOOL closed = [self closeDocument:document error:&closeError];
		XCTAssertTrue(closed, @"close failed: %@", closeError);
		if (!closed) return;
	}
}

#pragma mark - R1.0D3D verified export eligibility

- (void)testUnsupportedOrInvalidPublicationRefusesExportBeforePdfSharePrintHandoff {
	NSArray<NSDictionary<NSString *, id> *> *variants = @[
		@{
			@"name": @"v3",
			@"data": [NSJSONSerialization dataWithJSONObject:@{
				@"version": @3,
				@"publication": @{ @"state": @"committed" },
				@"generation": @"UNSUPPORTED-V3-GENERATION",
			} options:0 error:NULL],
		},
		@{
			@"name": @"corrupt",
			@"data": [@"{not-json" dataUsingEncoding:NSUTF8StringEncoding],
		},
	];
	for (NSDictionary<NSString *, id> *variant in variants) {
		NSString *directory = [self newTemporaryDirectory];
		NSError *error = nil;
		NSString *path = [self buildItemsReportInDirectory:directory rowCount:2 error:&error];
		XCTAssertNotNil(path, @"%@: build failed: %@", variant[@"name"], error);
		if (path == nil) continue;
		NSURL *madURL = [NSURL fileURLWithPath:path];
		MADocument *seed = [[MADocument alloc] initWithFileURL:madURL];
		{
			BOOL opened = [self openDocument:seed error:&error];
			XCTAssertTrue(opened, @"%@: open failed: %@", variant[@"name"], error);
			if (!opened) continue;
		}
		XCTAssertTrue([self runRefreshChainForDocument:seed errors:NULL], @"%@: refresh failed", variant[@"name"]);
		NSString *generation = seed.currentResult.identifier;
		{
			NSError *closeError = nil;
			BOOL closed = [self closeDocument:seed error:&closeError];
			XCTAssertTrue(closed, @"close failed: %@", closeError);
			if (!closed) continue;
		}

		// Reopen the published report: the previous cached page is verified and
		// exportable in the ordinary workflow before an unsupported publication
		// replaces the receipt underneath it.
		MADocument *document = [[MADocument alloc] initWithFileURL:madURL];
		{
			BOOL opened = [self openDocument:document error:&error];
			XCTAssertTrue(opened, @"%@: reopen failed: %@", variant[@"name"], error);
			if (!opened) continue;
		}
		MADDataResult *priorResult = document.currentResult;
		XCTAssertNotNil(priorResult, @"%@: previous cached page missing", variant[@"name"]);
		XCTAssertEqualObjects(priorResult.identifier, generation);
		XCTAssertTrue([document verifyCurrentResultForExportWithError:&error],
					  @"%@: verified cached page must be exportable in the ordinary workflow: %@", variant[@"name"], error);
		MADTestExportSpyViewerController *viewer = [[MADTestExportSpyViewerController alloc] init];
		viewer.document = document;
		XCTAssertTrue([viewer verifyResultForExportWithTitle:@"Export"],
					  @"%@: ordinary viewer eligibility must accept the verified cached page", variant[@"name"]);
		XCTAssertEqual(viewer.refusalCount, (NSInteger)0);

		NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
		NSURL *receiptURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
		XCTAssertTrue([MADPrivateStorage writePrivateData:(NSData *)variant[@"data"] toURL:receiptURL error:&error],
					  @"%@: receipt replacement failed: %@", variant[@"name"], error);

		XCTAssertEqual(document.currentResult, priorResult,
					   @"%@: the previous cached page remains displayed in memory", variant[@"name"]);
		NSError *verifyError = nil;
		XCTAssertFalse([document verifyCurrentResultForExportWithError:&verifyError],
					   @"%@: unsupported/corrupt publication must refuse export", variant[@"name"]);
		XCTAssertNotNil(verifyError, @"%@: refusal must explain why", variant[@"name"]);
		XCTAssertEqual(verifyError.code, (NSInteger)MADocumentErrorResultNotVerified,
					   @"%@: refusal is a verification failure: %@", variant[@"name"], verifyError);

		NSURL *previewURL = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"preview.pdf"];
		NSData *sentinel = [@"preview sentinel" dataUsingEncoding:NSUTF8StringEncoding];
		[sentinel writeToURL:previewURL options:NSDataWritingAtomic error:NULL];

		viewer.refusalCount = 0;
		viewer.lastRefusalError = nil;
		viewer.presentedCount = 0;
		viewer.pdfProviderRequestCount = 0;
		[viewer activity:nil];
		XCTAssertEqual(viewer.refusalCount, (NSInteger)1,
					   @"%@: PDF sharing must refuse at the verification handoff", variant[@"name"]);
		XCTAssertNotNil(viewer.lastRefusalError);
		XCTAssertEqual(viewer.presentedCount, (NSInteger)0,
					   @"%@: no share sheet may be presented for an unsupported result", variant[@"name"]);
		XCTAssertEqual(viewer.pdfProviderRequestCount, (NSInteger)0,
					   @"%@: no PDF share item may be requested for an unsupported result", variant[@"name"]);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL:previewURL], sentinel,
							  @"%@: PDF sharing did not touch preview.pdf", variant[@"name"]);

		MADTestSpyActivityItemProviderPdf *provider =
			[[MADTestSpyActivityItemProviderPdf alloc] initWithPlaceholderItem:[NSURL fileURLWithPath:@"placeholder"]];
		provider.document = document;
		provider.spiedActivityType = UIActivityTypeCopyToPasteboard;
		XCTAssertNil(provider.item, @"%@: the PDF item provider must refuse before writing output", variant[@"name"]);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL:previewURL], sentinel,
							  @"%@: refused PDF item preserved preview.pdf", variant[@"name"]);

		viewer.refusalCount = 0;
		viewer.alertCount = 0;
		viewer.presentedCount = 0;
		[viewer showPrintDialog];
		[self pumpUntil:^BOOL{ return viewer.refusalCount > 0; } timeout:2.0];
		XCTAssertEqual(viewer.refusalCount, (NSInteger)1,
					   @"%@: print must refuse at the verification handoff", variant[@"name"]);
		XCTAssertEqual(viewer.alertCount, (NSInteger)0);
		XCTAssertEqual(viewer.presentedCount, (NSInteger)0,
					   @"%@: no print presentation may occur for an unsupported result", variant[@"name"]);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL:previewURL], sentinel,
							  @"%@: print refusal did not touch preview.pdf", variant[@"name"]);
		[[NSFileManager defaultManager] removeItemAtURL:previewURL error:NULL];
		{
			NSError *closeError = nil;
			BOOL closed = [self closeDocument:document error:&closeError];
			XCTAssertTrue(closed, @"close failed: %@", closeError);
			if (!closed) continue;
		}
	}
}

#pragma mark - Test helper completion handling and diagnostics

- (void)testHelperOpenAndCloseCompletionYESReportSuccess {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeSuccess;
	document.closeMode = MADOrdinaryReportTestControlledModeSuccess;
	document.simulatedDocumentState = UIDocumentStateNormal;
	NSError *error = [NSError errorWithDomain:@"MADOrdinaryReportTestPrecondition" code:99 userInfo:nil];
	BOOL opened = [self openDocument:document timeout:5.0 error:&error];
	XCTAssertTrue(opened, @"open failed for completion YES: %@", error);
	XCTAssertNil(error, @"successful open did not clear the out error: %@", error);
	XCTAssertEqual(document.openRequestCount, (NSUInteger)1);
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)1);
	XCTAssertTrue([self canStartRefreshForDocument:document],
				  @"successful open did not register the open prerequisite");

	NSError *closeError = [NSError errorWithDomain:@"MADOrdinaryReportTestPrecondition" code:100 userInfo:nil];
	BOOL closed = [self closeDocument:document timeout:5.0 error:&closeError];
	XCTAssertTrue(closed, @"close failed for completion YES: %@", closeError);
	XCTAssertNil(closeError, @"successful close did not clear the out error: %@", closeError);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertFalse([self canStartRefreshForDocument:document],
				   @"successful close left the document eligible for refresh");
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testHelperOpenCompletionNOReportsRejectionAndSanitizedCause {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeFailure;
	document.simulatedDocumentState = UIDocumentStateClosed | UIDocumentStateSavingError;
	document.simulatedPublicationLoadState = MADDocumentPublicationLoadStateInvalid;
	NSString *privatePath = [directory stringByAppendingPathComponent:@"private.sqlite3"];
	document.simulatedPublicationLoadError = [NSError errorWithDomain:@"MADOrdinaryTestCause" code:42
		userInfo:@{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat:@"failed to read %@ password=hunter2", privatePath] }];
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:5.0 error:&error];
	XCTAssertFalse(opened, @"open accepted completion NO");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(error.code, (NSInteger)MADOrdinaryReportTestErrorOpenRejected);
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestOperationKey], @"open");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCompletionStateKey], @"completed-NO");
	XCTAssertEqualWithAccuracy([error.userInfo[MADOrdinaryReportTestLimitKey] doubleValue], 5.0, 1e-9);
	double elapsed = [error.userInfo[MADOrdinaryReportTestElapsedKey] doubleValue];
	XCTAssertGreaterThanOrEqual(elapsed, 0.0);
	XCTAssertLessThan(elapsed, 5.0);
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestDocumentStateKey], @"closed|savingError");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestPublicationStateKey], @"invalid");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCauseKey], @"domain=MADOrdinaryTestCause code=42");
	NSString *description = error.localizedDescription;
	XCTAssertTrue([description containsString:@"operation=open"]);
	XCTAssertTrue([description containsString:@"completion=completed-NO"]);
	XCTAssertTrue([description containsString:@"limit=5.000000s"]);
	XCTAssertTrue([description containsString:@"documentState=closed|savingError"]);
	XCTAssertTrue([description containsString:@"publicationState=invalid"]);
	XCTAssertTrue([description containsString:@"cause=domain=MADOrdinaryTestCause code=42"]);
	XCTAssertFalse([description containsString:directory], @"diagnostic exposed a private path: %@", description);
	XCTAssertFalse([description containsString:@"hunter2"], @"diagnostic exposed a credential: %@", description);
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)1);
	XCTAssertFalse([self canStartRefreshForDocument:document],
				   @"a rejected open left the document eligible for refresh");
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)0);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testHelperOpenMissingCompletionTimesOutAndLateCallbackCannotSatisfyNextOperation {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeDeferred;
	document.closeMode = MADOrdinaryReportTestControlledModeDeferred;
	document.simulatedDocumentState = UIDocumentStateClosed;
	document.simulatedPublicationLoadState = MADDocumentPublicationLoadStateMissing;
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:0.05 error:&error];
	XCTAssertFalse(opened, @"open accepted a missing completion");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(error.code, (NSInteger)MADOrdinaryReportTestErrorOpenTimedOut);
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestOperationKey], @"open");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestLimitKey], @0.05);
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestDocumentStateKey], @"closed");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestPublicationStateKey], @"missing");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCauseKey], @"none observed");
	double elapsed = [error.userInfo[MADOrdinaryReportTestElapsedKey] doubleValue];
	XCTAssertGreaterThanOrEqual(elapsed, 0.05 - 1e-6);
	XCTAssertLessThan(elapsed, 5.0);
	XCTAssertEqual(document.openRequestCount, (NSUInteger)1);
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)0);
	XCTAssertFalse([self canStartRefreshForDocument:document],
				   @"a timed-out open left the document eligible for refresh");

	// The first operation's completion arrives while the next operation is waiting.
	__weak MADOrdinaryReportTestControlledDocument *weakDocument = document;
	document.closeRequestHook = ^{
		MADOrdinaryReportTestControlledDocument *strongDocument = weakDocument;
		[strongDocument deliverPendingOpenCompletionWithSuccess:YES];
	};
	NSError *closeError = nil;
	BOOL closed = [self closeDocument:document timeout:0.05 error:&closeError];
	document.closeRequestHook = nil;
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)1);
	XCTAssertFalse([self canStartRefreshForDocument:document],
				   @"a late successful open authorized refresh");
	XCTAssertFalse(closed, @"a late open completion satisfied the following close");
	XCTAssertNotNil(closeError);
	XCTAssertEqualObjects(closeError.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseTimedOut);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestOperationKey], @"close");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestLimitKey], @0.05);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestDocumentStateKey], @"closed");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestPublicationStateKey], @"missing");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCauseKey], @"none observed");
	double closeElapsed = [closeError.userInfo[MADOrdinaryReportTestElapsedKey] doubleValue];
	XCTAssertGreaterThanOrEqual(closeElapsed, 0.05 - 1e-6);
	XCTAssertLessThan(closeElapsed, 5.0);
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)0);

	// The earlier timeout report stays unchanged after the late callback.
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCauseKey], @"none observed");

	// A close completion after its deadline is ignored safely and changes nothing.
	[document deliverPendingCloseCompletionWithSuccess:YES];
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseTimedOut);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqualObjects(error.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1, @"cleanup issued a duplicate close");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testHelperCloseCompletionNOReportsRejection {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeSuccess;
	document.closeMode = MADOrdinaryReportTestControlledModeFailure;
	document.simulatedDocumentState = UIDocumentStateClosed | UIDocumentStateInConflict;
	document.simulatedPublicationLoadState = MADDocumentPublicationLoadStateLegacy;
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:5.0 error:&error];
	XCTAssertTrue(opened, @"open failed: %@", error);
	XCTAssertNil(error);
	NSError *closeError = nil;
	BOOL closed = [self closeDocument:document timeout:5.0 error:&closeError];
	XCTAssertFalse(closed, @"close accepted completion NO");
	XCTAssertNotNil(closeError);
	XCTAssertEqualObjects(closeError.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseRejected);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestOperationKey], @"close");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"completed-NO");
	XCTAssertEqualWithAccuracy([closeError.userInfo[MADOrdinaryReportTestLimitKey] doubleValue], 5.0, 1e-9);
	double elapsed = [closeError.userInfo[MADOrdinaryReportTestElapsedKey] doubleValue];
	XCTAssertGreaterThanOrEqual(elapsed, 0.0);
	XCTAssertLessThan(elapsed, 5.0);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestDocumentStateKey], @"closed|inConflict");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestPublicationStateKey], @"legacy");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCauseKey], @"none observed");
	NSString *description = closeError.localizedDescription;
	XCTAssertTrue([description containsString:@"operation=close"]);
	XCTAssertTrue([description containsString:@"completion=completed-NO"]);
	XCTAssertTrue([description containsString:@"documentState=closed|inConflict"]);
	XCTAssertTrue([description containsString:@"publicationState=legacy"]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertFalse([self canStartRefreshForDocument:document],
				   @"a rejected close left the document eligible for refresh");

	// The rejected close keeps cleanup responsibility; cleanup issues one fresh close.
	__block BOOL directoryExistedAtCleanupClose = NO;
	document.closeCompletionHook = ^{
		directoryExistedAtCleanupClose = [[NSFileManager defaultManager] fileExistsAtPath:directory];
	};
	document.closeMode = MADOrdinaryReportTestControlledModeSuccess;
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0], @"cleanup did not close after a rejected close");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)2, @"cleanup did not issue exactly one fresh close");
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)2);
	XCTAssertTrue(directoryExistedAtCleanupClose, @"directory was removed before cleanup close completed");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testHelperCloseMissingCompletionTimesOutAndLateCallbackIsIgnored {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeSuccess;
	document.closeMode = MADOrdinaryReportTestControlledModeDeferred;
	document.simulatedDocumentState = UIDocumentStateNormal;
	document.simulatedPublicationLoadState = MADDocumentPublicationLoadStateVerified;
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:5.0 error:&error];
	XCTAssertTrue(opened, @"open failed: %@", error);
	NSError *closeError = nil;
	BOOL closed = [self closeDocument:document timeout:0.05 error:&closeError];
	XCTAssertFalse(closed, @"close accepted a missing completion");
	XCTAssertNotNil(closeError);
	XCTAssertEqualObjects(closeError.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseTimedOut);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestOperationKey], @"close");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestLimitKey], @0.05);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestDocumentStateKey], @"normal");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestPublicationStateKey], @"verified");
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCauseKey], @"none observed");
	double elapsed = [closeError.userInfo[MADOrdinaryReportTestElapsedKey] doubleValue];
	XCTAssertGreaterThanOrEqual(elapsed, 0.05 - 1e-6);
	XCTAssertLessThan(elapsed, 5.0);
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)0);

	[document deliverPendingCloseCompletionWithSuccess:YES];
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseTimedOut);
	XCTAssertEqualObjects(closeError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");

	// A late close completion cannot satisfy the next open operation.
	document.openMode = MADOrdinaryReportTestControlledModeDeferred;
	NSError *nextOpenError = nil;
	BOOL nextOpened = [self openDocument:document timeout:0.05 error:&nextOpenError];
	XCTAssertFalse(nextOpened, @"a late close completion satisfied the next open");
	XCTAssertNotNil(nextOpenError);
	XCTAssertEqual(nextOpenError.code, (NSInteger)MADOrdinaryReportTestErrorOpenTimedOut);
	XCTAssertEqualObjects(nextOpenError.userInfo[MADOrdinaryReportTestOperationKey], @"open");
	XCTAssertEqualObjects(nextOpenError.userInfo[MADOrdinaryReportTestCompletionStateKey], @"missing-by-deadline");
	XCTAssertEqual(document.openRequestCount, (NSUInteger)2);
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)1);

	[document deliverPendingOpenCompletionWithSuccess:NO];
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)2);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1, @"cleanup issued a duplicate close");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testFailedOpenRefusesRefreshChainForRejectionAndTimeout {
	NSString *directory = [self newTemporaryDirectory];

	MADOrdinaryReportTestControlledDocument *rejected =
		[[MADOrdinaryReportTestControlledDocument alloc]
			initWithFileURL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"rejected.mad"]]];
	rejected.openMode = MADOrdinaryReportTestControlledModeFailure;
	rejected.simulatedDocumentState = UIDocumentStateClosed;
	NSError *openError = nil;
	BOOL rejectedOpened = [self openDocument:rejected timeout:5.0 error:&openError];
	XCTAssertFalse(rejectedOpened);
	XCTAssertEqual(openError.code, (NSInteger)MADOrdinaryReportTestErrorOpenRejected);
	MADOrdinaryReportTestCountingRefresh *rejectedRefresh =
		[[MADOrdinaryReportTestCountingRefresh alloc] initWithDocument:rejected];
	MADOperationQueue *rejectedQueue =
		[self startRefreshChainForDocument:rejected refreshOperation:rejectedRefresh];
	XCTAssertNil(rejectedQueue, @"a rejected open started the refresh chain");
	XCTAssertFalse(rejectedRefresh.startedExecution, @"a rejected open executed refresh work");
	NSArray<NSError *> *errors = nil;
	XCTAssertFalse([self runRefreshChainForDocument:rejected errors:&errors],
				   @"a rejected open ran a refresh chain");
	XCTAssertEqual(errors.count, (NSUInteger)1);
	XCTAssertEqualObjects(errors.firstObject.domain, MADOrdinaryReportTestErrorDomain);
	XCTAssertEqual(errors.firstObject.code, (NSInteger)MADOrdinaryReportTestErrorRefreshPrerequisite);
	NSString *rejectedMessage = errors.firstObject.localizedDescription;
	XCTAssertTrue([rejectedMessage containsString:@"refresh not started"]);
	XCTAssertTrue([rejectedMessage containsString:@"operation=refresh"]);
	XCTAssertTrue([rejectedMessage containsString:@"documentState=closed"]);
	XCTAssertTrue([rejectedMessage containsString:@"cause=none observed"]);
	XCTAssertFalse(rejectedRefresh.startedExecution, @"refresh executed after the guard refused it");

	MADOrdinaryReportTestControlledDocument *timedOut =
		[[MADOrdinaryReportTestControlledDocument alloc]
			initWithFileURL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"timedout.mad"]]];
	timedOut.openMode = MADOrdinaryReportTestControlledModeDeferred;
	timedOut.simulatedDocumentState = UIDocumentStateClosed;
	openError = nil;
	BOOL timedOutOpened = [self openDocument:timedOut timeout:0.05 error:&openError];
	XCTAssertFalse(timedOutOpened);
	XCTAssertEqual(openError.code, (NSInteger)MADOrdinaryReportTestErrorOpenTimedOut);
	MADOrdinaryReportTestCountingRefresh *timedOutRefresh =
		[[MADOrdinaryReportTestCountingRefresh alloc] initWithDocument:timedOut];
	XCTAssertNil([self startRefreshChainForDocument:timedOut refreshOperation:timedOutRefresh],
				 @"a timed-out open started the refresh chain");
	XCTAssertFalse(timedOutRefresh.startedExecution);
	[timedOut deliverPendingOpenCompletionWithSuccess:YES];
	XCTAssertNil([self startRefreshChainForDocument:timedOut refreshOperation:timedOutRefresh],
				 @"a late open completion made the refresh chain start");
	XCTAssertFalse(timedOutRefresh.startedExecution);
	errors = nil;
	XCTAssertFalse([self runRefreshChainForDocument:timedOut errors:&errors],
				   @"a timed-out open ran a refresh chain");
	XCTAssertEqual(errors.count, (NSUInteger)1);
	XCTAssertEqual(errors.firstObject.code, (NSInteger)MADOrdinaryReportTestErrorRefreshPrerequisite);
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0]);
	XCTAssertEqual(timedOut.closeRequestCount, (NSUInteger)1, @"late open cleanup close was not requested once");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:directory]);
}

- (void)testLateSuccessfulOpenAfterTimeoutIsClosedOnceDuringCleanup {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	document.openMode = MADOrdinaryReportTestControlledModeDeferred;
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:0.05 error:&error];
	XCTAssertFalse(opened);
	XCTAssertEqual(error.code, (NSInteger)MADOrdinaryReportTestErrorOpenTimedOut);
	XCTAssertFalse([self canStartRefreshForDocument:document]);
	NSFileManager *fm = [NSFileManager defaultManager];

	// Bounded cleanup before the late open completes must not delete the directory.
	NSTimeInterval start = MADOrdinaryReportTestMonotonicSeconds();
	BOOL cleanedEarly = [self finishTestCleanupWithTimeout:0.05];
	NSTimeInterval elapsed = MADOrdinaryReportTestMonotonicSeconds() - start;
	XCTAssertFalse(cleanedEarly, @"cleanup claimed safety while open was still pending");
	XCTAssertGreaterThanOrEqual(elapsed, 0.05 - 1e-6);
	XCTAssertLessThan(elapsed, 2.0);
	XCTAssertTrue([fm fileExistsAtPath:directory], @"directory was deleted before open settled");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)0);

	__block BOOL directoryExistedAtClose = NO;
	document.closeCompletionHook = ^{
		directoryExistedAtClose = [fm fileExistsAtPath:directory];
	};
	[document deliverPendingOpenCompletionWithSuccess:YES];
	XCTAssertEqual(document.openCompletionDeliveries, (NSUInteger)1);
	XCTAssertFalse([self canStartRefreshForDocument:document], @"late successful open authorized refresh");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1,
				   @"late successful open did not arrange one cleanup close");
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertTrue(directoryExistedAtClose, @"directory was removed before the cleanup close completed");

	XCTAssertTrue([self finishTestCleanupWithTimeout:0.5], @"cleanup did not complete after late open closed");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1, @"cleanup issued a duplicate close after late open");
	XCTAssertFalse([fm fileExistsAtPath:directory]);
}

- (void)testCleanupWaitsForDelayedCloseWithoutDuplicateRequest {
	NSString *directory = [self newTemporaryDirectory];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"controlled.mad"]];
	MADOrdinaryReportTestControlledDocument *document =
		[[MADOrdinaryReportTestControlledDocument alloc] initWithFileURL:url];
	NSError *error = nil;
	BOOL opened = [self openDocument:document timeout:5.0 error:&error];
	XCTAssertTrue(opened, @"open failed: %@", error);
	document.closeMode = MADOrdinaryReportTestControlledModeDeferred;
	NSError *closeError = nil;
	BOOL closed = [self closeDocument:document timeout:0.05 error:&closeError];
	XCTAssertFalse(closed);
	XCTAssertEqual(closeError.code, (NSInteger)MADOrdinaryReportTestErrorCloseTimedOut);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)0);
	XCTAssertFalse([self canStartRefreshForDocument:document]);
	NSFileManager *fm = [NSFileManager defaultManager];
	XCTAssertTrue([fm fileExistsAtPath:directory]);

	__block BOOL directoryExistedAtClose = NO;
	document.closeCompletionHook = ^{
		directoryExistedAtClose = [fm fileExistsAtPath:directory];
	};
	__weak MADOrdinaryReportTestControlledDocument *weakDocument = document;
	dispatch_async(dispatch_get_main_queue(), ^{
		[weakDocument deliverPendingCloseCompletionWithSuccess:YES];
	});
	XCTAssertTrue([self finishTestCleanupWithTimeout:1.0],
				  @"cleanup did not wait for the in-flight close");
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1,
				   @"cleanup issued a duplicate close while one was in flight");
	XCTAssertEqual(document.closeCompletionDeliveries, (NSUInteger)1);
	XCTAssertTrue(directoryExistedAtClose, @"directory was removed before the delayed close completed");
	XCTAssertFalse([fm fileExistsAtPath:directory]);
	XCTAssertTrue([self finishTestCleanupWithTimeout:0.5]);
	XCTAssertEqual(document.closeRequestCount, (NSUInteger)1);
}

@end
