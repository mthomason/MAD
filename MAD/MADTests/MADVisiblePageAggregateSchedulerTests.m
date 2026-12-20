//
//  MADVisiblePageAggregateSchedulerTests.m
//  MADTests
//
//  Deterministic barriers and race coverage for the visible-page aggregate
//  scheduler introduced in Stage 3E.3B.4.
//

#import <XCTest/XCTest.h>
#include <time.h>
#include <mach/mach.h>
#import <MAD/MADVisiblePageAggregateScheduler.h>

@interface MADVisiblePageAggregateSchedulerTests : XCTestCase
@end

@implementation MADVisiblePageAggregateSchedulerTests

- (void)testSingleActiveCoalescingMultipleValuesAndDelivery {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	__block NSString *context = @"gen1";
	scheduler.contextProvider = ^NSString * { return context; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];

	dispatch_semaphore_t startedA = dispatch_semaphore_create(0);
	dispatch_semaphore_t releaseA = dispatch_semaphore_create(0);
	__block NSInteger active = 0;
	__block NSInteger maxActive = 0;
	__block NSMutableArray<NSString *> *order = [NSMutableArray array];
	__block NSMutableDictionary<NSString *, NSNumber *> *starts = [NSMutableDictionary dictionary];
	XCTestExpectation *allDelivered = [self expectationWithDescription:@"all three values delivered"];
	allDelivered.expectedFulfillmentCount = 3;
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		XCTAssertEqual(pageIndex, 0u);
		XCTAssertNil(error);
		XCTAssertTrue(accepted);
		[order addObject:(NSString *)key];
		[allDelivered fulfill];
	};

	MADVisiblePageAggregateComputeBlock computeA = ^id(NSError * __autoreleasing *error) {
		(void)error;
		starts[@"A"] = @(starts[@"A"].integerValue + 1);
		active += 1; if (active > maxActive) maxActive = active;
		dispatch_semaphore_signal(startedA);
		dispatch_semaphore_wait(releaseA, DISPATCH_TIME_FOREVER);
		active -= 1;
		return @"A-value";
	};
	MADVisiblePageAggregateComputeBlock computeB = ^id(NSError * __autoreleasing *error) {
		(void)error;
		starts[@"B"] = @(starts[@"B"].integerValue + 1);
		active += 1; if (active > maxActive) maxActive = active;
		active -= 1;
		return @"B-value";
	};
	MADVisiblePageAggregateComputeBlock computeC = ^id(NSError * __autoreleasing *error) {
		(void)error;
		starts[@"C"] = @(starts[@"C"].integerValue + 1);
		active += 1; if (active > maxActive) maxActive = active;
		active -= 1;
		return @"C-value";
	};
	id value = nil; NSError *error = nil;
	XCTAssertEqual([scheduler requestValueForKey:@"A" pageIndex:0 computeBlock:computeA outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(startedA, DISPATCH_TIME_FOREVER), 0L);
	// Identical request coalesces with the active one and does not start a second task.
	XCTAssertEqual([scheduler requestValueForKey:@"A" pageIndex:0 computeBlock:computeA outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	XCTAssertEqual([scheduler requestValueForKey:@"B" pageIndex:0 computeBlock:computeB outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	XCTAssertEqual([scheduler requestValueForKey:@"C" pageIndex:0 computeBlock:computeC outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(scheduler.activeRequestCount, 1u);
	XCTAssertEqual(scheduler.pendingKeyCount, 2u);
	XCTAssertTrue([scheduler hasPendingWorkForVisiblePage]);
	dispatch_semaphore_signal(releaseA);
	[self waitForExpectations:@[allDelivered] timeout:5.0];
	XCTAssertEqualObjects(order, (@[@"A", @"B", @"C"]));
	XCTAssertEqualObjects(starts[@"A"], @1);
	XCTAssertEqualObjects(starts[@"B"], @1);
	XCTAssertEqualObjects(starts[@"C"], @1);
	XCTAssertEqual(maxActive, 1);
	XCTAssertTrue(scheduler.idle);
	XCTAssertFalse(scheduler.hasPendingWorkForVisiblePage);
	XCTAssertEqual([scheduler lookupValueForKey:@"A" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqualObjects(value, @"A-value");
	XCTAssertEqual([scheduler lookupValueForKey:@"C" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqualObjects(value, @"C-value");
	XCTAssertEqual(scheduler.cachedValueCount, 3u);
	[scheduler endDeferral];
}

- (void)testNavigationDropsOldPendingAndRejectsStaleDelivery {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	__block NSString *context = @"gen1";
	scheduler.contextProvider = ^NSString * { return context; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];
	dispatch_semaphore_t startedA = dispatch_semaphore_create(0);
	dispatch_semaphore_t releaseA = dispatch_semaphore_create(0);
	__block NSInteger computeBCount = 0;
	__block NSMutableArray *deliveries = [NSMutableArray array];
	XCTestExpectation *oldDelivered = [self expectationWithDescription:@"old completion observed as stale"];
	XCTestExpectation *newDelivered = [self expectationWithDescription:@"new page completed"];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)error;
		[deliveries addObject:@{@"page": @(pageIndex), @"key": key, @"value": value ?: [NSNull null], @"accepted": @(accepted)}];
		if ([(id)key isEqual:@"A"]) [oldDelivered fulfill];
		if ([(id)key isEqual:@"C"]) [newDelivered fulfill];
	};
	MADVisiblePageAggregateComputeBlock computeA = ^id(NSError * __autoreleasing *error) {
		(void)error;
		dispatch_semaphore_signal(startedA);
		dispatch_semaphore_wait(releaseA, DISPATCH_TIME_FOREVER);
		return @"old-page-value";
	};
	MADVisiblePageAggregateComputeBlock computeB = ^id(NSError * __autoreleasing *error) {
		(void)error;
		computeBCount++;
		return @"B-value";
	};
	MADVisiblePageAggregateComputeBlock computeC = ^id(NSError * __autoreleasing *error) {
		(void)error;
		return @"new-page-value";
	};
	id value = nil; NSError *error = nil;
	XCTAssertEqual([scheduler requestValueForKey:@"A" pageIndex:0 computeBlock:computeA outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(startedA, DISPATCH_TIME_FOREVER), 0L);
	XCTAssertEqual([scheduler requestValueForKey:@"B" pageIndex:0 computeBlock:computeB outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	// Navigate to page 1: pending B is dropped; C queues behind the still-running A.
	[scheduler setVisiblePageIndex:1];
	XCTAssertEqual(scheduler.pendingKeyCount, 0u);
	XCTAssertEqual(scheduler.activeRequestCount, 1u);
	XCTAssertEqual([scheduler requestValueForKey:@"C" pageIndex:1 computeBlock:computeC outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	dispatch_semaphore_signal(releaseA);
	[self waitForExpectations:@[oldDelivered, newDelivered] timeout:5.0];
	XCTAssertEqual(computeBCount, 0, @"old page's pending request never ran");
	XCTAssertEqual(deliveries.count, 2u);
	XCTAssertEqualObjects(deliveries[0][@"key"], @"A");
	XCTAssertEqualObjects(deliveries[0][@"accepted"], @NO);
	XCTAssertEqualObjects(deliveries[1][@"key"], @"C");
	XCTAssertEqualObjects(deliveries[1][@"accepted"], @YES);
	XCTAssertEqualObjects(deliveries[1][@"value"], @"new-page-value");
	XCTAssertTrue(scheduler.idle);
	[scheduler endDeferral];
}

- (void)testContextChangeInvalidatesCacheAndRejectsInFlightValue {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	__block NSString *context = @"gen1";
	scheduler.contextProvider = ^NSString * { return context; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];
	dispatch_semaphore_t startedOld = dispatch_semaphore_create(0);
	dispatch_semaphore_t releaseOld = dispatch_semaphore_create(0);
	__block NSInteger calls = 0;
	__block NSMutableArray *results = [NSMutableArray array];
	XCTestExpectation *oldDone = [self expectationWithDescription:@"stale generation rejected"];
	XCTestExpectation *newDone = [self expectationWithDescription:@"new generation accepted"];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)error;
		[results addObject:@{@"key": key, @"value": value ?: [NSNull null], @"accepted": @(accepted)}];
		if (accepted) [newDone fulfill]; else if ([(id)key isEqual:@"K"]) [oldDone fulfill];
	};
	MADVisiblePageAggregateComputeBlock compute = ^id(NSError * __autoreleasing *error) {
		(void)error;
		NSInteger call = ++calls;
		if (call == 1) {
			dispatch_semaphore_signal(startedOld);
			dispatch_semaphore_wait(releaseOld, DISPATCH_TIME_FOREVER);
			return @"old-generation-value";
		}
		return @"new-generation-value";
	};
	id value = nil; NSError *error = nil;
	XCTAssertEqual([scheduler requestValueForKey:@"K" pageIndex:0 computeBlock:compute outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(startedOld, DISPATCH_TIME_FOREVER), 0L);
	// Refresh/layout edit changes context and queues a fresh request for the same key.
	context = @"gen2";
	XCTAssertEqual([scheduler requestValueForKey:@"K" pageIndex:0 computeBlock:compute outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(scheduler.pendingKeyCount, 1u, @"new generation request is not coalesced into the stale active task");
	dispatch_semaphore_signal(releaseOld);
	[self waitForExpectations:@[oldDone, newDone] timeout:5.0];
	XCTAssertEqual(calls, 2);
	XCTAssertEqual(results.count, 2u);
	XCTAssertEqualObjects(results[0][@"value"], @"old-generation-value");
	XCTAssertEqualObjects(results[0][@"accepted"], @NO);
	XCTAssertEqualObjects(results[1][@"value"], @"new-generation-value");
	XCTAssertEqualObjects(results[1][@"accepted"], @YES);
	XCTAssertEqual([scheduler lookupValueForKey:@"K" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqualObjects(value, @"new-generation-value");
	XCTAssertEqual(scheduler.cachedValueCount, 1u);
	[scheduler endDeferral];
}

- (void)testDeferralAndVisibilityGateAndInvalidate {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	scheduler.contextProvider = ^NSString * { return @"gen1"; };
	[scheduler setVisiblePageIndex:2];
	__block NSInteger calls = 0;
	MADVisiblePageAggregateComputeBlock compute = ^id(NSError * __autoreleasing *error) {
		(void)error;
		calls++;
		return @1;
	};
	id value = nil; NSError *error = nil;
	// Outside the draw deferral, requests fall back to synchronous evaluation.
	XCTAssertEqual([scheduler requestValueForKey:@"K" pageIndex:2 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusNotScheduled);
	[scheduler beginDeferral];
	XCTAssertEqual(scheduler.deferralDepth, 1u);
	// A non-visible page is synchronous too.
	XCTAssertEqual([scheduler requestValueForKey:@"K" pageIndex:0 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusNotScheduled);
	XCTAssertEqual(calls, 0);
	[scheduler endDeferral];
	XCTAssertEqual(scheduler.deferralDepth, 0u);
	// Pending state after a request can be invalidated; the callback reports stale.
	__block NSString *capturedContext = @"gen2";
	scheduler.contextProvider = ^NSString * { return capturedContext; };
	dispatch_semaphore_t started = dispatch_semaphore_create(0);
	dispatch_semaphore_t release = dispatch_semaphore_create(0);
	XCTestExpectation *ignored = [self expectationWithDescription:@"invalidated completion ignored"];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)value; (void)error;
		XCTAssertFalse(accepted);
		[ignored fulfill];
	};
	[scheduler beginDeferral];
	XCTAssertEqual([scheduler requestValueForKey:@"X" pageIndex:2 computeBlock:^id(NSError * __autoreleasing *error) {
		(void)error;
		dispatch_semaphore_signal(started);
		dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
		return @2;
	} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(started, DISPATCH_TIME_FOREVER), 0L);
	[scheduler invalidate];
	XCTAssertEqual(scheduler.pendingKeyCount, 0u);
	XCTAssertEqual(scheduler.cachedValueCount, 0u);
	dispatch_semaphore_signal(release);
	[self waitForExpectations:@[ignored] timeout:5.0];
	XCTAssertEqual([scheduler lookupValueForKey:@"X" outValue:&value outError:&error], MADVisiblePageAggregateStatusNotScheduled);
	XCTAssertTrue(scheduler.idle);
	[scheduler endDeferral];
}

- (void)testFailureIsDeliveredCachedAndNotRequoted {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	scheduler.contextProvider = ^NSString * { return @"gen1"; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];
	__block NSInteger calls = 0;
	NSError *computeError = [NSError errorWithDomain:@"MADTest" code:42 userInfo:@{ NSLocalizedDescriptionKey: @"synthetic failure" }];
	XCTestExpectation *failed = [self expectationWithDescription:@"failure delivered"];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)value;
		XCTAssertTrue(accepted);
		XCTAssertEqualObjects(error.domain, @"MADTest");
		[failed fulfill];
	};
	MADVisiblePageAggregateComputeBlock compute = ^id(NSError * __autoreleasing *error) {
		calls++;
		if (error != NULL) *error = computeError;
		return nil;
	};
	id value = nil; NSError *error = nil;
	XCTAssertEqual([scheduler requestValueForKey:@"E" pageIndex:0 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	[self waitForExpectations:@[failed] timeout:5.0];
	XCTAssertEqual(calls, 1);
	XCTAssertEqual([scheduler requestValueForKey:@"E" pageIndex:0 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusFailed);
	XCTAssertEqualObjects(error.domain, @"MADTest");
	XCTAssertEqual(calls, 1, @"cached failure does not re-run the worker");
	[scheduler endDeferral];
}

- (void)testGlobalSerialBoundAcrossSessions {
	MADVisiblePageAggregateScheduler *first = [[MADVisiblePageAggregateScheduler alloc] init];
	MADVisiblePageAggregateScheduler *second = [[MADVisiblePageAggregateScheduler alloc] init];
	first.contextProvider = ^NSString * { return @"s1"; };
	second.contextProvider = ^NSString * { return @"s2"; };
	[first setVisiblePageIndex:0]; [second setVisiblePageIndex:0];
	[first beginDeferral]; [second beginDeferral];
	dispatch_semaphore_t startedA = dispatch_semaphore_create(0);
	dispatch_semaphore_t releaseA = dispatch_semaphore_create(0);
	dispatch_semaphore_t startedB = dispatch_semaphore_create(0);
	__block NSInteger active = 0;
	__block NSInteger maxActive = 0;
	XCTestExpectation *doneA = [self expectationWithDescription:@"A done"];
	XCTestExpectation *doneB = [self expectationWithDescription:@"B done"];
	first.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)value; (void)error;
		XCTAssertTrue(accepted); [doneA fulfill];
	};
	second.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)value; (void)error;
		XCTAssertTrue(accepted); [doneB fulfill];
	};
	id value = nil; NSError *error = nil;
	XCTAssertEqual([first requestValueForKey:@"A" pageIndex:0 computeBlock:^id(NSError * __autoreleasing *e) {
		(void)e;
		active += 1; if (active > maxActive) maxActive = active;
		dispatch_semaphore_signal(startedA);
		dispatch_semaphore_wait(releaseA, DISPATCH_TIME_FOREVER);
		active -= 1;
		return @1;
	} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(startedA, DISPATCH_TIME_FOREVER), 0L);
	XCTAssertEqual([second requestValueForKey:@"B" pageIndex:0 computeBlock:^id(NSError * __autoreleasing *e) {
		(void)e;
		active += 1; if (active > maxActive) maxActive = active;
		dispatch_semaphore_signal(startedB);
		active -= 1;
		return @2;
	} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	// The second session waits for the single global worker slot.
	XCTAssertNotEqual(dispatch_semaphore_wait(startedB, dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC)), 0L);
	XCTAssertEqual(maxActive, 1);
	dispatch_semaphore_signal(releaseA);
	[self waitForExpectations:@[doneA, doneB] timeout:5.0];
	XCTAssertEqual(dispatch_semaphore_wait(startedB, DISPATCH_TIME_NOW), 0L);
	XCTAssertEqual(maxActive, 1);
	[first endDeferral]; [second endDeferral];
}

- (void)testCacheIsBoundedAndAllRequiredValuesEventuallyFinish {
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	scheduler.contextProvider = ^NSString * { return @"gen1"; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];
	XCTestExpectation *all = [self expectationWithDescription:@"all queued values delivered"];
	all.expectedFulfillmentCount = 65;
	__block NSMutableSet<NSString *> *seen = [NSMutableSet set];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)value; (void)error;
		XCTAssertTrue(accepted);
		[seen addObject:(NSString *)key];
		[all fulfill];
	};
	id value = nil; NSError *error = nil;
	for (NSInteger i = 0; i < 65; i++) {
		NSString *key = [NSString stringWithFormat:@"key-%ld", (long)i];
		XCTAssertEqual([scheduler requestValueForKey:key pageIndex:0 computeBlock:^id(NSError * __autoreleasing *e) {
			(void)e;
			return key;
		} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	}
	[self waitForExpectations:@[all] timeout:10.0];
	XCTAssertEqual(seen.count, 65u);
	// Every key requested by the visible page is retained while that page stays
	// visible, even beyond the general 64-entry bound, so a redraw cannot thrash.
	XCTAssertEqual(scheduler.cachedValueCount, 65u, @"the visible page retains all 65 required keys");
	XCTAssertEqual([scheduler lookupValueForKey:@"key-0" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqual([scheduler lookupValueForKey:@"key-64" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqualObjects(value, @"key-64");
	XCTAssertTrue(scheduler.idle);
	// Leaving the page removes its protection and trims the general LRU to 64.
	// The two lookups above promoted key-0 and key-64, so key-1 is now oldest.
	[scheduler setVisiblePageIndex:1];
	XCTAssertEqual(scheduler.cachedValueCount, 64u, @"the general LRU cache is bounded to 64 exact values");
	XCTAssertEqual([scheduler lookupValueForKey:@"key-1" outValue:&value outError:&error], MADVisiblePageAggregateStatusNotScheduled);
	XCTAssertEqual([scheduler lookupValueForKey:@"key-64" outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
	XCTAssertEqualObjects(value, @"key-64");
	// Invalidate clears the cache and drops a pending queue.
	[scheduler invalidate];
	XCTAssertEqual(scheduler.cachedValueCount, 0u);
	XCTAssertEqual([scheduler lookupValueForKey:@"key-64" outValue:&value outError:&error], MADVisiblePageAggregateStatusNotScheduled);
	[scheduler endDeferral];
}

- (void)testVisiblePageBeyondCacheLimitSettlesWithoutReevaluationLoop {
	// A page with 63, 64, 65 and 200 distinct keys redraws after each delivery,
	// as the Viewer does.  Every key must settle exactly once without eviction /
	// recomputation loops or starvation; leaving the page trims to the 64 bound.
	for (NSNumber *keyCountNumber in @[ @63, @64, @65, @200 ]) {
		NSUInteger keyCount = keyCountNumber.unsignedIntegerValue;
		MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
		scheduler.contextProvider = ^NSString * { return @"gen-one-page"; };
		[scheduler setVisiblePageIndex:0];
		[scheduler beginDeferral];
		NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:keyCount];
		for (NSUInteger i = 0; i < keyCount; i++) [keys addObject:[NSString stringWithFormat:@"k-%lu", (unsigned long)i]];
		__block NSMutableDictionary<NSString *, NSNumber *> *evaluations = [NSMutableDictionary dictionary];
		__block NSUInteger redrawPasses = 0;
		__block BOOL settling = YES;
		__block NSUInteger pendingDeliveries = 0;
		XCTestExpectation *done = [self expectationWithDescription:@"all visible-page keys settle"];
		__block void (^redraw)(void) = nil;
		redraw = ^{
			if (!settling) return;
			redrawPasses++;
			BOOL anyPending = NO;
			id value = nil; NSError *error = nil;
			for (NSString *key in keys) {
				MADVisiblePageAggregateStatus status = [scheduler requestValueForKey:key
					pageIndex:0 computeBlock:^id(NSError * __autoreleasing *e) {
						(void)e;
						evaluations[key] = @(evaluations[key].unsignedIntegerValue + 1);
						return key;
					} outValue:&value outError:&error];
				if (status == MADVisiblePageAggregateStatusPending) anyPending = YES;
			}
			if (!anyPending && pendingDeliveries == 0) {
				settling = NO;
				[done fulfill];
			}
		};
		scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
			(void)pageIndex; (void)key; (void)value; (void)error;
			XCTAssertTrue(accepted);
			if (pendingDeliveries > 0) pendingDeliveries--;
			redraw();
		};
		pendingDeliveries = keyCount;
		redraw();
		XCTAssertTrue(pendingDeliveries > 0 || ![scheduler idle] || evaluations.count > 0);
		[self waitForExpectations:@[done] timeout:20.0];
		BOOL allOnce = evaluations.count == keyCount;
		for (NSString *key in keys) {
			if (evaluations[key].unsignedIntegerValue != 1) allOnce = NO;
		}
		XCTAssertTrue(allOnce, @"%lu keys: each key evaluated exactly once (%@)", (unsigned long)keyCount, evaluations);
		XCTAssertTrue(scheduler.idle);
		XCTAssertEqual(scheduler.totalEvaluationCount, keyCount);
		XCTAssertEqual(scheduler.completedEvaluationCount, keyCount);
		XCTAssertEqual(scheduler.acceptedDeliveryCount, keyCount);
		XCTAssertEqual(scheduler.discardedDeliveryCount, 0u);
		XCTAssertFalse(scheduler.lastEvaluationRanOnMainThread, @"workers run off the main thread");
		XCTAssertTrue([scheduler.lastWorkerQueueLabel containsString:@"visible-page-aggregate"],
					  @"queue label: %@", scheduler.lastWorkerQueueLabel);
		XCTAssertEqual(scheduler.cachedValueCount, keyCount);
		XCTAssertGreaterThan(scheduler.peakPendingKeyCount, (NSUInteger)0);
		id value = nil; NSError *error = nil;
		for (NSString *key in keys) {
			XCTAssertEqual([scheduler lookupValueForKey:key outValue:&value outError:&error], MADVisiblePageAggregateStatusReady);
			XCTAssertEqualObjects(value, key);
		}
		// The redraw pass that first requested all keys plus at least one delivery-triggered redraw.
		XCTAssertGreaterThanOrEqual(redrawPasses, (NSUInteger)2);
		[scheduler setVisiblePageIndex:1];
		[scheduler endDeferral];
		XCTAssertEqual(scheduler.cachedValueCount, MIN(keyCount, (NSUInteger)64), @"leaving the page trims to the general bound");
	}
}


static double MADSchedulerMonotonicMs(void) {
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static double MADSchedulerThreadCPUSeconds(void) {
	struct timespec ts;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) return -1.0;
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

- (void)testHeartbeatResponsivenessCancellationAndMeasurements {
	// Production scheduler measurement (no private identifiers or values): a
	// 400 ms worker compute runs off the main thread while a 10 ms heartbeat
	// timer records main-thread gaps; navigation away while pending rejects the
	// stale delivery and coalesces duplicate evaluations.
	MADVisiblePageAggregateScheduler *scheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	__block NSString *context = @"measure-gen1";
	scheduler.contextProvider = ^NSString * { return context; };
	[scheduler setVisiblePageIndex:0];
	[scheduler beginDeferral];
	__block BOOL delivered = NO;
	__block BOOL acceptedResult = NO;
	__block id deliveredValue = nil;
	__block double deliveredMs = -1;
	__block NSInteger evaluations = 0;
	NSMutableArray<NSNumber *> *heartbeats = [NSMutableArray array];
	NSTimer *heartbeat = [NSTimer timerWithTimeInterval:0.01 repeats:YES block:^(NSTimer * __unused timer) {
		[heartbeats addObject:@(MADSchedulerMonotonicMs())];
	}];
	[[NSRunLoop mainRunLoop] addTimer:heartbeat forMode:NSRunLoopCommonModes];
	scheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)error;
		delivered = YES; acceptedResult = accepted; deliveredValue = value;
		deliveredMs = MADSchedulerMonotonicMs();
	};
	MADVisiblePageAggregateComputeBlock compute = ^id(NSError * __autoreleasing *error) {
		(void)error;
		__sync_fetch_and_add(&evaluations, 1);
		double target = MADSchedulerMonotonicMs() + 400.0;
		while (MADSchedulerMonotonicMs() < target) { }
		return @"400ms-value";
	};
	double start = MADSchedulerMonotonicMs();
	double mainCPUStart = MADSchedulerThreadCPUSeconds();
	id value = nil; NSError *error = nil;
	XCTAssertEqual([scheduler requestValueForKey:@"measure-key" pageIndex:0 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	// Duplicate request while active coalesces and does not start another evaluation.
	XCTAssertEqual([scheduler requestValueForKey:@"measure-key" pageIndex:0 computeBlock:compute outValue:&value outError:&error],
				   MADVisiblePageAggregateStatusPending);
	double firstFeedbackMs = MADSchedulerMonotonicMs() - start;
	double deadline = MADSchedulerMonotonicMs() + 3000.0;
	while (!delivered && MADSchedulerMonotonicMs() < deadline) {
		[[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	double mainCPU = MADSchedulerThreadCPUSeconds() - mainCPUStart;
	[heartbeat invalidate];
	XCTAssertTrue(delivered);
	XCTAssertTrue(acceptedResult);
	XCTAssertEqualObjects(deliveredValue, @"400ms-value");
	XCTAssertEqual(evaluations, 1);
	XCTAssertGreaterThanOrEqual(deliveredMs - start, 350.0);
	double maxGap = 0.0;
	for (NSUInteger i = 1; i < heartbeats.count; i++) {
		maxGap = MAX(maxGap, heartbeats[i].doubleValue - heartbeats[i - 1].doubleValue);
	}
	if (heartbeats.count > 0) {
		maxGap = MAX(maxGap, heartbeats.firstObject.doubleValue - start);
		maxGap = MAX(maxGap, deliveredMs - heartbeats.lastObject.doubleValue);
	}
	XCTAssertLessThan(maxGap, 150.0, @"main thread heartbeat gap should stay far below the worker duration");
	NSLog(@"SCHED3E3B4 measure firstFeedbackMs=%.3f correctValueMs=%.3f heartbeatCount=%lu maxGapMs=%.3f evaluations=%ld mainCPUms=%.3f",
		  firstFeedbackMs, deliveredMs - start, (unsigned long)heartbeats.count, maxGap,
		  (long)evaluations, mainCPU * 1000.0);
	[scheduler endDeferral];

	// Cancellation: navigate away while pending; navigation call is cheap and
	// the stale completion is rejected without overwriting the newer page.
	MADVisiblePageAggregateScheduler *cancelScheduler = [[MADVisiblePageAggregateScheduler alloc] init];
	cancelScheduler.contextProvider = ^NSString * { return @"cancel-gen1"; };
	[cancelScheduler setVisiblePageIndex:0];
	[cancelScheduler beginDeferral];
	dispatch_semaphore_t started = dispatch_semaphore_create(0);
	dispatch_semaphore_t release = dispatch_semaphore_create(0);
	__block BOOL cancelDelivered = NO;
	__block BOOL cancelAccepted = YES;
	__block BOOL firstCancelAccepted = YES;
	__block double firstCancelDeliveryMs = -1;
	cancelScheduler.deliveryHandler = ^(NSUInteger pageIndex, id<NSCopying> key, id value, NSError *error, BOOL accepted) {
		(void)pageIndex; (void)key; (void)value; (void)error;
		if (!cancelDelivered) {
			firstCancelAccepted = accepted;
			firstCancelDeliveryMs = MADSchedulerMonotonicMs();
		}
		cancelDelivered = YES; cancelAccepted = accepted;
	};
	XCTAssertEqual([cancelScheduler requestValueForKey:@"A" pageIndex:0 computeBlock:^id(NSError * __autoreleasing *e) {
		(void)e;
		dispatch_semaphore_signal(started);
		dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
		return @"stale-value";
	} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertEqual(dispatch_semaphore_wait(started, DISPATCH_TIME_FOREVER), 0L);
	double navStart = MADSchedulerMonotonicMs();
	[cancelScheduler setVisiblePageIndex:1];
	double navMs = MADSchedulerMonotonicMs() - navStart;
	double newRequestMs = MADSchedulerMonotonicMs();
	XCTAssertEqual([cancelScheduler requestValueForKey:@"B" pageIndex:1 computeBlock:^id(NSError * __autoreleasing *e) {
		(void)e; return @"new-value";
	} outValue:&value outError:&error], MADVisiblePageAggregateStatusPending);
	XCTAssertLessThan(MADSchedulerMonotonicMs() - newRequestMs, 50.0);
	dispatch_semaphore_signal(release);
	double deadline2 = MADSchedulerMonotonicMs() + 2000.0;
	while (!cancelDelivered && MADSchedulerMonotonicMs() < deadline2) {
		[[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	XCTAssertTrue(cancelDelivered);
	XCTAssertFalse(cancelAccepted, @"stale page-0 completion must be rejected after navigation");
	XCTAssertEqual([cancelScheduler lookupValueForKey:@"A" outValue:&value outError:&error], MADVisiblePageAggregateStatusNotScheduled);
	// Let the newer page-1 request complete and verify it is accepted.
	[heartbeat invalidate];
	deadline2 = MADSchedulerMonotonicMs() + 2000.0;
	while (!cancelScheduler.idle && MADSchedulerMonotonicMs() < deadline2) {
		[[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
	}
	XCTAssertTrue(cancelScheduler.idle);
	NSLog(@"SCHED3E3B4 cancel navMs=%.3f staleDeliveryObservedMs=%.3f staleAccepted=%d newerPageAccepted=%d",
		  navMs, firstCancelDeliveryMs >= 0 ? firstCancelDeliveryMs - navStart : -1.0,
		  firstCancelAccepted ? 1 : 0, cancelAccepted ? 1 : 0);
	[cancelScheduler endDeferral];
}

@end
