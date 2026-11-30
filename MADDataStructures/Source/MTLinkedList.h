//
//  MNLinkedList.h
//  libMTDataStrutures
//
//  Created by Michael Thomason on 12/10/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_DataStructures_MTLinkedList_h
#define MAD_DataStructures_MTLinkedList_h

#import <Foundation/NSObject.h>
#import <Foundation/NSEnumerator.h>

#ifndef NS_DESIGNATED_INITIALIZER
  #if __has_attribute(objc_designated_initializer)
    #define NS_DESIGNATED_INITIALIZER __attribute((objc_designated_initializer))
  #else
    #define NS_DESIGNATED_INITIALIZER
  #endif
#endif

NS_ASSUME_NONNULL_BEGIN

@interface MTLinkedList : NSObject <NSFastEnumeration>

	- (instancetype)init NS_DESIGNATED_INITIALIZER;
	- (NSUInteger)count;
	/// nil is ignored.
	- (void)insert:(nullable id)object;
	/// nil is ignored.
	- (void)add:(nullable id)object;
	/// nil when the list is empty.
	- (nullable id)head;
	/// nil at the end of the list.
	- (nullable id)getNext;
	/// nil at the start of the list.
	- (nullable id)getPrevious;
	/// nil when the list is empty.
	- (nullable id)getTop;
	/// nil when the list is empty.
	- (nullable id)getBottom;
	- (BOOL)isNext;
	- (BOOL)isPrevious;
	/// nil when the index is out of range.
	- (nullable id)objectAtIndex:(NSUInteger)index;
	- (void)reverse;
	- (NSArray *)toArray;

@end

NS_ASSUME_NONNULL_END

#endif
