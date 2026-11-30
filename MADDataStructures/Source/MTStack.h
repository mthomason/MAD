//
//  MTStack.h
//  libMTDataStrutures
//
//  Created by Michael Thomason on 12/11/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_DataStructures_MTStack_h
#define MAD_DataStructures_MTStack_h

#import <MADDataStructures/MTObject.h>
#import <Foundation/NSEnumerator.h>
#import <MADDataStructures/MTProtocolLog.h>

NS_ASSUME_NONNULL_BEGIN

@interface MTStack : NSObject <NSFastEnumeration, MTProtocolLog>

- (instancetype)init NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithObject:(nullable id)object NS_DESIGNATED_INITIALIZER;
- (void)push:(nullable id)object;
/// nil when the stack is empty (or the top value is nil).
- (nullable id)pop;
- (BOOL)isEmpty;

@end

NS_ASSUME_NONNULL_END

#endif
