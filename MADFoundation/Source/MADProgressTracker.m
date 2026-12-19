//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#import "MADProgressTracker.h"

@interface MADProgressTracker ()
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, copy) MADProgressScheduler scheduler;
@property (nonatomic, copy) MADProgressClock clock;
@property (nonatomic, assign) NSTimeInterval minimumInterval;
@property (nonatomic, assign) NSUInteger latestValue;
@property (nonatomic, assign) BOOL hasUndelivered;
@property (nonatomic, assign) BOOL scheduled;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) BOOL hasDelivered;
@property (nonatomic, assign) NSTimeInterval lastDeliveryTime;
@property (nonatomic, assign) uint64_t generation;
@property (nonatomic, assign, readwrite) NSUInteger updatesReceivedCount;
@property (nonatomic, assign, readwrite) NSUInteger scheduledDeliveryCount;
@property (nonatomic, assign, readwrite) NSUInteger deliveredCount;
@property (nonatomic, assign, readwrite) NSUInteger terminalDeliveryCount;
@property (nonatomic, assign, readwrite) NSUInteger lastDeliveredValue;
@end

@implementation MADProgressTracker

- (instancetype)initWithMinimumInterval:(NSTimeInterval)minimumInterval
							  scheduler:(MADProgressScheduler)scheduler
								  clock:(MADProgressClock)clock {
	if (self = [super init]) {
		_lock = [[NSLock alloc] init];
		_minimumInterval = MAX(0.0, minimumInterval);
		_scheduler = [scheduler copy];
		_clock = [clock copy];
		_latestValue = NSNotFound;
		_lastDeliveredValue = NSNotFound;
	}
	return self;
}

- (BOOL)isFinished {
	[_lock lock];
	BOOL finished = _finished;
	[_lock unlock];
	return finished;
}

- (void)updateValue:(NSUInteger)value {
	BOOL schedule = NO;
	NSTimeInterval delay = 0;
	uint64_t token = 0;
	[_lock lock];
	if (_finished) {
		[_lock unlock];
		return;
	}
	_latestValue = value;
	_hasUndelivered = YES;
	_updatesReceivedCount += 1;
	if (!_scheduled) {
		_scheduled = YES;
		_generation += 1;
		token = _generation;
		_scheduledDeliveryCount += 1;
		NSTimeInterval now = self.clock();
		if (_hasDelivered) {
			delay = MAX(0.0, _minimumInterval - (now - _lastDeliveryTime));
		}
		schedule = YES;
	}
	[_lock unlock];
	if (!schedule) return;
	__weak MADProgressTracker *weakSelf = self;
	MADProgressScheduler scheduler = self.scheduler;
	scheduler(delay, ^{ [weakSelf deliverToken:token]; });
}

- (void)deliverToken:(uint64_t)token {
	NSUInteger value = 0;
	NSUInteger delivered = 0;
	void (^handler)(NSUInteger) = nil;
	BOOL scheduleNext = NO;
	NSTimeInterval nextDelay = 0;
	uint64_t nextToken = 0;
	[_lock lock];
	if (token != _generation || _finished) {
		[_lock unlock];
		return;
	}
	_scheduled = NO;
	if (!_hasUndelivered) {
		[_lock unlock];
		return;
	}
	value = _latestValue;
	_hasUndelivered = NO;
	_hasDelivered = YES;
	_lastDeliveryTime = self.clock();
	_lastDeliveredValue = value;
	delivered = _deliveredCount + 1;
	_deliveredCount = delivered;
	handler = self.deliveryHandler;
	[_lock unlock];
	if (handler != nil) handler(value);
	[_lock lock];
	if (!_finished && _hasUndelivered && !_scheduled) {
		_scheduled = YES;
		_generation += 1;
		nextToken = _generation;
		_scheduledDeliveryCount += 1;
		NSTimeInterval now = self.clock();
		nextDelay = MAX(0.0, _minimumInterval - (now - _lastDeliveryTime));
		scheduleNext = YES;
	}
	[_lock unlock];
	if (!scheduleNext) return;
	__weak MADProgressTracker *weakSelf = self;
	MADProgressScheduler scheduler = self.scheduler;
	scheduler(nextDelay, ^{ [weakSelf deliverToken:nextToken]; });
}

- (void)finishWithValue:(NSUInteger)value {
	void (^handler)(NSUInteger) = nil;
	MADProgressScheduler scheduler = nil;
	[_lock lock];
	if (_finished) {
		[_lock unlock];
		return;
	}
	_finished = YES;
	_generation += 1;
	_scheduled = NO;
	_hasUndelivered = NO;
	_latestValue = value;
	_lastDeliveredValue = value;
	_lastDeliveryTime = self.clock();
	_terminalDeliveryCount += 1;
	handler = self.deliveryHandler;
	scheduler = self.scheduler;
	self.deliveryHandler = nil;
	self.scheduler = nil;
	[_lock unlock];
	if (handler == nil || scheduler == nil) return;
	scheduler(0, ^{ handler(value); });
}

- (void)cancel {
	[_lock lock];
	_finished = YES;
	_generation += 1;
	_scheduled = NO;
	_hasUndelivered = NO;
	self.deliveryHandler = nil;
	self.scheduler = nil;
	[_lock unlock];
}

@end
