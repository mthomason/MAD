//
//  NSString+Comparison.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

//  The defined order every text comparison in the export path routes through
//  (docs/developers/cli.md's `mad export` section): case-fold, then code-point order on
//  the UTF-8 bytes.  It is first-party and platform-independent -- the cache's
//  LSASC collation, the in-memory sort descriptors and the report formatter's
//  group-boundary walk all compare through it, so key equality and row order
//  agree everywhere, on Apple and on GNUstep.

#ifndef Reports_NSString_Comparison_h
#define Reports_NSString_Comparison_h

#import <Foundation/NSString.h>
#import <Foundation/NSData.h>
#import <Foundation/NSObjCRuntime.h>

NS_ASSUME_NONNULL_BEGIN

NSComparisonResult MADStringOrderedCompareUTF8(const char * _Nullable bytes1, NSUInteger length1,
											   const char * _Nullable bytes2, NSUInteger length2);

/// The folded UTF-8 bytes of @c string under the same simple case fold as
/// MADStringOrderedCompareUTF8.  Two strings compare NSOrderedSame exactly when
/// these data are equal; used for typed cache-key equality without ambiguous
/// string concatenation.  Returns nil when @c string cannot be encoded as UTF-8.
NSData * _Nullable MADStringOrderedFoldedUTF8Data(NSString * _Nullable string);

@interface NSString (Comparison)

- (NSComparisonResult)mad_orderedCompare:(NSString *)other;

@end

NS_ASSUME_NONNULL_END

#endif
