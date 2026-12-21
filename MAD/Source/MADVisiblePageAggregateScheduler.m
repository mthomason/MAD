//
//  MADVisiblePageAggregateScheduler.m
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with the -fobjc-arc flag.
#endif

#import "MADVisiblePageAggregateScheduler.h"
#import <dispatch/dispatch.h>

static const NSUInteger MADVisiblePageAggregateCacheLimit = 64;

@implementation MADVisiblePageAggregatePending

+ (instancetype)pendingAggregate {
	static MADVisiblePageAggregatePending *instance = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		instance = [[self alloc] init];
	});
	return instance;
}

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithCoder:(NSCoder * __unused)decoder {
	if (self = [super init]) { }
	return self;
}

- (void)encodeWithCoder:(NSCoder * __unused)coder { }

- (id)copyWithZone:(NSZone * __unused)zone { return self; }

@end

@interface MADVisiblePageAggregateCacheEntry : NSObject
@property (nonatomic, strong, nullable) id value;
@property (nonatomic, strong, nullable) NSError *error;
@end
@implementation MADVisiblePageAggregateCacheEntry
@end

static dispatch_queue_t MADVisiblePageAggregateWorkerQueue(void) {
	static dispatch_queue_t queue = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		queue = dispatch_queue_create("com.everydayapps.mad.visible-page-aggregate", DISPATCH_QUEUE_SERIAL);
	});
	return queue;
}

@implementation MADVisiblePageAggregateScheduler {
	NSUInteger _visiblePageIndex;
	NSUInteger _deferralDepth;
	uint64_t _epoch;
	uint64_t _activeSequence;
	NSString *_currentContext;
	NSMutableArray<id<NSCopying>> *_pendingKeys;
	NSMutableDictionary<id<NSCopying>, MADVisiblePageAggregateComputeBlock> *_pendingComputes;
	NSMutableArray<id<NSCopying>> *_cacheOrder;
	NSMutableDictionary<id<NSCopying>, MADVisiblePageAggregateCacheEntry *> *_cacheEntries;
	NSMutableSet<id<NSCopying>> *_visiblePageKeys;
	NSUInteger _peakPendingKeyCount;
	NSUInteger _totalEvaluationCount;
	NSUInteger _completedEvaluationCount;
	NSUInteger _acceptedDeliveryCount;
	NSUInteger _discardedDeliveryCount;
	BOOL _lastEvaluationRanOnMainThread;
	NSString *_lastWorkerQueueLabel;

	BOOL _hasActive;
	id<NSCopying> _activeKey;
	MADVisiblePageAggregateComputeBlock _activeCompute;
	NSUInteger _activePageIndex;
	uint64_t _activeEpoch;
	NSString *_activeContext;
}

- (instancetype)init {
	if (self = [super init]) {
		_pendingKeys = [[NSMutableArray alloc] init];
		_pendingComputes = [[NSMutableDictionary alloc] init];
		_cacheOrder = [[NSMutableArray alloc] init];
		_cacheEntries = [[NSMutableDictionary alloc] init];
		_visiblePageKeys = [[NSMutableSet alloc] init];
		_currentContext = @"";
		_lastWorkerQueueLabel = @"none";
	}
	return self;
}

- (void)dealloc {
	// The worker holds only a weak scheduler; an in-flight completion is ignored.
	[_pendingKeys removeAllObjects];
	[_pendingComputes removeAllObjects];
	[_visiblePageKeys removeAllObjects];
}

#pragma mark - Main-thread state helpers

- (NSString *)currentContextIdentifierFromProvider {
	NSString *context = nil;
	if (self.contextProvider != NULL) {
		context = self.contextProvider();
	}
	return context ?: @"";
}

- (void)clearPendingRequests {
	[_pendingKeys removeAllObjects];
	[_pendingComputes removeAllObjects];
}

- (void)clearCachedValues {
	[_cacheEntries removeAllObjects];
	[_cacheOrder removeAllObjects];
	[_visiblePageKeys removeAllObjects];
}

/// Visible-page redraws may request more distinct keys than the general LRU
/// bound (for example a page with many aggregate placements).  Keys requested
/// by the current visible page are protected until the visible page, context or
/// session changes; otherwise an evicted key would be recomputed on the next
/// redraw while its replacement evicts another required key, creating an
/// unbounded evaluation loop.  Protection is bounded by the distinct keys the
/// page requests and is cleared on page/context change; the general cache is
/// trimmed back to the 64-entry bound when the page changes.
- (void)trimCacheToLimit {
	while (_cacheOrder.count > MADVisiblePageAggregateCacheLimit) {
		NSUInteger victimIndex = NSNotFound;
		for (NSUInteger index = 0; index < _cacheOrder.count; index++) {
			if (![_visiblePageKeys containsObject:_cacheOrder[index]]) {
				victimIndex = index;
				break;
			}
		}
		if (victimIndex == NSNotFound) break;
		id victim = _cacheOrder[victimIndex];
		[_cacheOrder removeObjectAtIndex:victimIndex];
		[_cacheEntries removeObjectForKey:victim];
	}
}

- (void)syncContextIfNeeded {
	NSString *context = [self currentContextIdentifierFromProvider];
	if (![_currentContext isEqualToString:context]) {
		_currentContext = [context copy];
		[self clearCachedValues];
		[self clearPendingRequests];
		_epoch += 1;
	}
}

- (void)setVisiblePageIndex:(NSUInteger)pageIndex {
	if (![NSThread isMainThread]) return;
	[self syncContextIfNeeded];
	if (_visiblePageIndex != pageIndex) {
		_visiblePageIndex = pageIndex;
		[self clearPendingRequests];
		[_visiblePageKeys removeAllObjects];
		[self trimCacheToLimit];
		_epoch += 1;
	}
}

- (void)beginDeferral {
	if (![NSThread isMainThread]) return;
	_deferralDepth += 1;
}

- (void)endDeferral {
	if (![NSThread isMainThread]) return;
	if (_deferralDepth > 0) _deferralDepth -= 1;
}

- (void)invalidate {
	if (![NSThread isMainThread]) return;
	_epoch += 1;
	[self clearPendingRequests];
	[self clearCachedValues];
	// An active worker still occupies the single slot until completion; its
	// captured epoch no longer matches, so the completion is rejected.
}

- (void)storeCachedValue:(id)value error:(NSError *)error forKey:(id<NSCopying>)key {
	if (key == nil) return;
	id copiedKey = [(id)key copy];
	MADVisiblePageAggregateCacheEntry *existing = _cacheEntries[copiedKey];
	if (existing != nil) {
		[_cacheOrder removeObject:copiedKey];
	}
	MADVisiblePageAggregateCacheEntry *entry = [[MADVisiblePageAggregateCacheEntry alloc] init];
	entry.value = value;
	entry.error = error;
	_cacheEntries[copiedKey] = entry;
	[_cacheOrder addObject:copiedKey];
	[self trimCacheToLimit];
}

- (nullable MADVisiblePageAggregateCacheEntry *)cachedEntryForKey:(id<NSCopying>)key {
	MADVisiblePageAggregateCacheEntry *entry = _cacheEntries[key];
	if (entry == nil) return nil;
	[_cacheOrder removeObject:key];
	[_cacheOrder addObject:key];
	return entry;
}

- (void)startNextRequestIfIdle {
	if (_hasActive) return;
	if (_pendingKeys.count == 0) return;
	id<NSCopying> key = _pendingKeys.firstObject;
	[_pendingKeys removeObjectAtIndex:0];
	MADVisiblePageAggregateComputeBlock compute = _pendingComputes[key];
	[_pendingComputes removeObjectForKey:key];
	if (compute == nil) return;
	NSString *context = [self currentContextIdentifierFromProvider];
	if (![_currentContext isEqualToString:context]) {
		_currentContext = [context copy];
		[self clearCachedValues];
		[self clearPendingRequests];
		_epoch += 1;
		return;
	}
	_hasActive = YES;
	_activeKey = [(id)key copy];
	_activeCompute = [compute copy];
	_activePageIndex = _visiblePageIndex;
	_activeEpoch = _epoch;
	_activeContext = [context copy];
	uint64_t sequence = ++_activeSequence;
	_totalEvaluationCount += 1;
	__weak MADVisiblePageAggregateScheduler *weakSelf = self;
	dispatch_async(MADVisiblePageAggregateWorkerQueue(), ^{
		@autoreleasepool {
			BOOL workerOnMainThread = [NSThread isMainThread];
			const char *queueLabel = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
			NSString *workerQueueLabel = queueLabel != NULL ? [NSString stringWithUTF8String:queueLabel] : @"";
			NSError *error = nil;
			id value = nil;
			@try {
				value = compute(&error);
			} @catch (NSException *exception) {
				error = [NSError errorWithDomain:@"com.everydayapps.mad.render"
											code:2
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated."),
													NSLocalizedFailureReasonErrorKey: exception.reason ?: NSLocalizedString(@"The report could not be rendered.", @"Failure reason when background aggregate evaluation raised an exception.") }];
				value = nil;
			}
			id copiedValue = nil;
			if (value != nil && [value conformsToProtocol:@protocol(NSCopying)]) {
				copiedValue = [(id)value copy];
			} else {
				copiedValue = value;
			}
			NSError *copiedError = [error copy];
			dispatch_async(dispatch_get_main_queue(), ^{
				[weakSelf completeSequence:sequence key:key value:copiedValue error:copiedError
						 workerOnMainThread:workerOnMainThread queueLabel:workerQueueLabel ?: @""];
			});
		}
	});
}

- (void)completeSequence:(uint64_t)sequence
					 key:(id<NSCopying>)key
				   value:(nullable id)value
				   error:(nullable NSError *)error
	   workerOnMainThread:(BOOL)workerOnMainThread
			  queueLabel:(NSString *)queueLabel {
	if (![NSThread isMainThread]) return;
	if (!_hasActive || sequence != _activeSequence || ![(id)_activeKey isEqual:(id)key]) return;
	_completedEvaluationCount += 1;
	_lastEvaluationRanOnMainThread = workerOnMainThread;
	_lastWorkerQueueLabel = [queueLabel copy] ?: @"";

	NSUInteger page = _activePageIndex;
	uint64_t capturedEpoch = _activeEpoch;
	NSString *capturedContext = _activeContext;
	_hasActive = NO;
	_activeKey = nil;
	_activeCompute = nil;
	_activeContext = nil;

	[self syncContextIfNeeded];
	NSString *currentContext = [self currentContextIdentifierFromProvider];
	BOOL contextMatches = [currentContext isEqualToString:capturedContext] &&
		[_currentContext isEqualToString:currentContext];
	BOOL accepted = contextMatches && capturedEpoch == _epoch && page == _visiblePageIndex;
	if (accepted) {
		_acceptedDeliveryCount += 1;
		// Only a completion still owned by the current visible page/context may
		// publish into the exact-value cache; navigation, refresh, invalidation
		// and dismissal discard the stale result completely.
		[self storeCachedValue:value error:error forKey:key];
	} else {
		_discardedDeliveryCount += 1;
	}
	MADVisiblePageAggregateDeliveryBlock handler = self.deliveryHandler;
	if (handler != nil) {
		handler(page, key, value, error, accepted);
	}
	[self startNextRequestIfIdle];
}

#pragma mark - Request API

- (MADVisiblePageAggregateStatus)requestValueForKey:(id<NSCopying>)key
									   computeBlock:(MADVisiblePageAggregateComputeBlock)computeBlock
										   outValue:(id _Nullable __autoreleasing *)outValue
										   outError:(NSError * _Nullable __autoreleasing *)outError {
	if (![NSThread isMainThread]) return MADVisiblePageAggregateStatusNotScheduled;
	return [self requestValueForKey:key
						  pageIndex:_visiblePageIndex
					   computeBlock:computeBlock
						   outValue:outValue
						   outError:outError];
}

- (MADVisiblePageAggregateStatus)requestValueForKey:(id<NSCopying>)key
										  pageIndex:(NSUInteger)pageIndex
									   computeBlock:(MADVisiblePageAggregateComputeBlock)computeBlock
										   outValue:(id _Nullable __autoreleasing *)outValue
										   outError:(NSError * _Nullable __autoreleasing *)outError {
	if (outValue != NULL) *outValue = nil;
	if (outError != NULL) *outError = nil;
	if (![NSThread isMainThread]) return MADVisiblePageAggregateStatusNotScheduled;
	if (_deferralDepth == 0 || key == nil || computeBlock == nil) {
		return MADVisiblePageAggregateStatusNotScheduled;
	}
	[self syncContextIfNeeded];
	if (pageIndex != _visiblePageIndex) {
		return MADVisiblePageAggregateStatusNotScheduled;
	}
	id<NSCopying> copiedKey = [(id)key copy];
	if ([_visiblePageKeys containsObject:copiedKey] == NO) {
		[_visiblePageKeys addObject:copiedKey];
	}
	id<NSCopying> lookupKey = copiedKey;
	MADVisiblePageAggregateCacheEntry *entry = [self cachedEntryForKey:lookupKey];
	if (entry != nil) {
		if (entry.error != nil) {
			if (outError != NULL) *outError = entry.error;
			return MADVisiblePageAggregateStatusFailed;
		}
		if (outValue != NULL) *outValue = entry.value;
		return MADVisiblePageAggregateStatusReady;
	}
	NSString *currentContext = [self currentContextIdentifierFromProvider];
	if (_hasActive &&
		[_activeContext isEqualToString:currentContext] &&
		_activeEpoch == _epoch &&
		[(id)_activeKey isEqual:(id)key]) {
		return MADVisiblePageAggregateStatusPending;
	}
	if ([_pendingKeys containsObject:copiedKey]) {
		return MADVisiblePageAggregateStatusPending;
	}
	[_pendingKeys addObject:copiedKey];
	_pendingComputes[copiedKey] = [computeBlock copy];
	if (_pendingKeys.count > _peakPendingKeyCount) _peakPendingKeyCount = _pendingKeys.count;
	[self startNextRequestIfIdle];
	return MADVisiblePageAggregateStatusPending;
}

- (MADVisiblePageAggregateStatus)lookupValueForKey:(id<NSCopying>)key
										 outValue:(id _Nullable __autoreleasing *)outValue
										 outError:(NSError * _Nullable __autoreleasing *)outError {
	if (outValue != NULL) *outValue = nil;
	if (outError != NULL) *outError = nil;
	if (![NSThread isMainThread] || key == nil) return MADVisiblePageAggregateStatusNotScheduled;
	[self syncContextIfNeeded];
	MADVisiblePageAggregateCacheEntry *entry = [self cachedEntryForKey:key];
	if (entry == nil) return MADVisiblePageAggregateStatusNotScheduled;
	if (entry.error != nil) {
		if (outError != NULL) *outError = entry.error;
		return MADVisiblePageAggregateStatusFailed;
	}
	if (outValue != NULL) *outValue = entry.value;
	return MADVisiblePageAggregateStatusReady;
}

- (BOOL)hasPendingWorkForVisiblePage {
	if (![NSThread isMainThread]) return NO;
	[self syncContextIfNeeded];
	if (_hasActive && _activePageIndex == _visiblePageIndex && _activeEpoch == _epoch) return YES;
	return _pendingKeys.count > 0;
}

- (BOOL)idle {
	return !_hasActive && _pendingKeys.count == 0;
}

- (NSUInteger)activeRequestCount {
	return _hasActive ? 1 : 0;
}

- (NSUInteger)pendingKeyCount {
	return _pendingKeys.count;
}

- (NSUInteger)cachedValueCount {
	return _cacheEntries.count;
}

- (NSUInteger)peakPendingKeyCount { return _peakPendingKeyCount; }
- (NSUInteger)totalEvaluationCount { return _totalEvaluationCount; }
- (NSUInteger)completedEvaluationCount { return _completedEvaluationCount; }
- (NSUInteger)acceptedDeliveryCount { return _acceptedDeliveryCount; }
- (NSUInteger)discardedDeliveryCount { return _discardedDeliveryCount; }
- (BOOL)lastEvaluationRanOnMainThread { return _lastEvaluationRanOnMainThread; }
- (NSString *)lastWorkerQueueLabel { return _lastWorkerQueueLabel; }

@end
