//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADProgressTracker.h
//  MADFoundation
//
//  Operation-scoped progress coalescing for a single numeric stream (rows
//  received, pages formatted).  Callers hand in every incoming value from any
//  thread; the tracker keeps the latest value, allows at most one pending UI
//  delivery, rate-limits deliveries to the given minimum interval, and always
//  delivers the terminal value exactly once.  The scheduler and clock are
//  injected so deterministic tests can stall, burst and advance time without
//  sleeping.  No timer or block retains the tracker after it finishes or is
//  cancelled.
//

#ifndef MAD_MADProgressTracker_h
#define MAD_MADProgressTracker_h

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^MADProgressScheduler)(NSTimeInterval delay, dispatch_block_t work);
typedef NSTimeInterval (^MADProgressClock)(void);

@interface MADProgressTracker : NSObject

- (instancetype)initWithMinimumInterval:(NSTimeInterval)minimumInterval
							  scheduler:(MADProgressScheduler)scheduler
								  clock:(MADProgressClock)clock NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Called with each coalesced value.  Set before the first update.
@property (nonatomic, copy, nullable) void (^deliveryHandler)(NSUInteger value);

/// Records a new value.  At most one delivery is pending; the newest value wins
/// and deliveries are spaced by at least `minimumInterval`.
- (void)updateValue:(NSUInteger)value;

/// Stops accepting updates, drops any pending delivery and delivers `value`
/// once as the terminal state (immediately when the scheduler runs it).
- (void)finishWithValue:(NSUInteger)value;

/// Stops accepting updates and drops any pending delivery without delivering.
- (void)cancel;

@property (readonly, nonatomic) BOOL isFinished;
@property (readonly, nonatomic) NSUInteger updatesReceivedCount;
@property (readonly, nonatomic) NSUInteger scheduledDeliveryCount;
@property (readonly, nonatomic) NSUInteger deliveredCount;
@property (readonly, nonatomic) NSUInteger terminalDeliveryCount;
@property (readonly, nonatomic) NSUInteger lastDeliveredValue;

@end

NS_ASSUME_NONNULL_END

#endif
