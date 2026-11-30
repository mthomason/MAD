//
//  MTQueue.h
//  libMTDataStrutures
//
//  Created by Michael Thomason on 12/11/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_DataStructures_MTQueue_h
#define MAD_DataStructures_MTQueue_h

#import <Foundation/NSObject.h>
#import <Foundation/NSEnumerator.h>
#import <MADDataStructures/MTProtocolLog.h>

#ifndef NS_DESIGNATED_INITIALIZER
  #if __has_attribute(objc_designated_initializer)
    #define NS_DESIGNATED_INITIALIZER __attribute((objc_designated_initializer))
  #else
    #define NS_DESIGNATED_INITIALIZER
  #endif
#endif

NS_ASSUME_NONNULL_BEGIN

@interface MTQueue : NSObject <NSFastEnumeration,  MTProtocolLog>

- (instancetype)init NS_DESIGNATED_INITIALIZER;
/// A nil object is enqueued as a nil value and dequeued as nil.
- (void)enqueue:(nullable id)object;
/// nil when the queue is empty (or the next value is nil).
- (nullable id)dequeue;
- (NSUInteger)count;

@end

NS_ASSUME_NONNULL_END

#endif
