//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLITableWriter.h
//  MAD Designer
//
//  The terminal table renderer.  It measures display cells, not UTF-16 units,
//  so CJK, combining marks and emoji keep their columns aligned.  Cells are
//  truncated at a grapheme boundary with an ellipsis; terminal control
//  characters are escaped, never emitted.  Width is an option, never the tty.
//

#ifndef MAD_MADCLITableWriter_h
#define MAD_MADCLITableWriter_h

#import <Foundation/Foundation.h>
#include <stdio.h>

#import "MADCLIRowOutput.h"

NS_ASSUME_NONNULL_BEGIN

/// The number of terminal cells `string` occupies.  East Asian Wide and
/// Fullwidth characters, emoji and wide symbols are 2; combining marks, ZWJ
/// and variation selectors are 0; everything else is 1.  A grapheme cluster is
/// measured as a whole, so a family emoji is 2 cells, not one per scalar.
FOUNDATION_EXPORT NSUInteger MADCLIDisplayWidth(NSString *string);

@interface MADCLITableWriter : NSObject

/// Write a table (or, with `options.vertical`, one block per record) plus the
/// row-count line.  `options` may be nil for the defaults.  Applies the column
/// selection and the display page; returns nil on success.
///
/// Display convention: NULL is the marker `NULL`, an empty string is `""`, and
/// zero and false are the values `0` and `false`.  A text value that literally
/// reads `NULL` or `""` is not quoted further, so the display cannot tell it
/// from the marker; the data formats keep the exact distinction.
+ (nullable NSError *)writeResult:(MADQueryResult *)result
						  options:(nullable MADCLIRowOptions *)options
						   toFile:(FILE *)file;

@end

NS_ASSUME_NONNULL_END

#endif
