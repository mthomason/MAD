//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLITableWriter.m
//  MAD Designer
//
//  The terminal table.  Widths are terminal cells, measured on grapheme
//  clusters; truncation never splits a cluster.  NULL, the empty string, zero
//  and false render differently: NULL and "" are markers, 0 and false are the
//  values.  Control characters are escaped, so a value can never move the
//  cursor or emit an SGR sequence.  Color, when enabled, touches only the rule
//  and the NULL marker.
//

#import "MADCLITableWriter.h"

static const NSUInteger MADCLIDefaultTableWidth = 120;
static const NSInteger MADCLIDefaultDisplayLimit = 25;
static const NSUInteger MADCLIColumnSeparatorWidth = 2;

NSUInteger MADCLITablePageRowLimit(NSInteger displayLimit, BOOL explicitLimit,
								   NSUInteger available, NSUInteger offset) {
	if (offset > available) offset = available;
	if (displayLimit < 0) return available - offset;
	if (displayLimit == 0 && !explicitLimit) return (NSUInteger)MADCLIDefaultDisplayLimit;
	return (NSUInteger)displayLimit;
}

static NSString * const MADCLIColumnSeparator = @"  ";
static NSString * const MADCLIEllipsis = @"…";
static NSString * const MADCLINullMarker = @"NULL";
static NSString * const MADCLIEmptyMarker = @"\"\"";
static NSString * const MADCLIAnsiDim = @"\x1b[2m";
static NSString * const MADCLIAnsiNull = @"\x1b[33m";
static NSString * const MADCLIAnsiReset = @"\x1b[0m";

#pragma mark - Display width

static BOOL MADCLIIsHighSurrogate(unichar value) {
	return value >= 0xD800 && value <= 0xDBFF;
}

static BOOL MADCLIIsLowSurrogate(unichar value) {
	return value >= 0xDC00 && value <= 0xDFFF;
}

/// Marks, joiners, variation selectors and emoji modifiers take no column.
static BOOL MADCLIScalarIsZeroWidth(uint32_t scalar) {
	if (scalar == 0x200B || scalar == 0x200C || scalar == 0x200D) return YES;
	if (scalar >= 0xFE00 && scalar <= 0xFE0F) return YES;
	if (scalar >= 0xE0100 && scalar <= 0xE01EF) return YES;
	if (scalar >= 0xE0020 && scalar <= 0xE007F) return YES;
	if (scalar == 0xFEFF) return YES;

	if (scalar >= 0x0300 && scalar <= 0x036F) return YES;
	if (scalar >= 0x0483 && scalar <= 0x0489) return YES;
	if (scalar >= 0x0591 && scalar <= 0x05BD) return YES;
	if (scalar == 0x05BF || scalar == 0x05C1 || scalar == 0x05C2 ||
		scalar == 0x05C4 || scalar == 0x05C5 || scalar == 0x05C7) return YES;
	if (scalar >= 0x0610 && scalar <= 0x061A) return YES;
	if (scalar >= 0x064B && scalar <= 0x065F) return YES;
	if (scalar == 0x0670) return YES;
	if (scalar >= 0x06D6 && scalar <= 0x06DC) return YES;
	if (scalar >= 0x06DF && scalar <= 0x06E4) return YES;
	if (scalar >= 0x06E7 && scalar <= 0x06E8) return YES;
	if (scalar >= 0x06EA && scalar <= 0x06ED) return YES;
	if (scalar == 0x0711) return YES;
	if (scalar >= 0x0730 && scalar <= 0x074A) return YES;
	if (scalar >= 0x07A6 && scalar <= 0x07B0) return YES;
	if (scalar >= 0x07EB && scalar <= 0x07F3) return YES;
	if (scalar >= 0x08D3 && scalar <= 0x08FF) return YES;
	if (scalar >= 0x180B && scalar <= 0x180D) return YES;
	if (scalar == 0x180F) return YES;
	if (scalar >= 0x1AB0 && scalar <= 0x1AFF) return YES;
	if (scalar >= 0x1DC0 && scalar <= 0x1DFF) return YES;
	if (scalar >= 0x20D0 && scalar <= 0x20FF) return YES;
	if (scalar >= 0xFE20 && scalar <= 0xFE2F) return YES;

	// Emoji skin-tone modifiers modify the preceding symbol, they do not take
	// two cells of their own.
	if (scalar >= 0x1F3FB && scalar <= 0x1F3FF) return YES;
	return NO;
}

/// East Asian Wide and Fullwidth, the ranges a terminal renders as two cells.
static BOOL MADCLIScalarIsWide(uint32_t scalar) {
	if (scalar >= 0x1100 && scalar <= 0x115F) return YES;	// Hangul Jamo
	if (scalar >= 0x2E80 && scalar <= 0x303E) return YES;	// CJK radicals, symbols
	if (scalar >= 0x3041 && scalar <= 0x33FF) return YES;	// Kana, Bopomofo, compatibility
	if (scalar >= 0x3400 && scalar <= 0x4DBF) return YES;	// CJK Extension A
	if (scalar >= 0x4E00 && scalar <= 0x9FFF) return YES;	// CJK Unified
	if (scalar >= 0xA000 && scalar <= 0xA4CF) return YES;	// Yi
	if (scalar >= 0xA960 && scalar <= 0xA97F) return YES;	// Hangul Jamo Extended-A
	if (scalar >= 0xAC00 && scalar <= 0xD7A3) return YES;	// Hangul syllables
	if (scalar >= 0xF900 && scalar <= 0xFAFF) return YES;	// CJK compatibility ideographs
	if (scalar >= 0xFE10 && scalar <= 0xFE19) return YES;	// Vertical forms
	if (scalar >= 0xFE30 && scalar <= 0xFE6F) return YES;	// CJK compatibility forms
	if (scalar >= 0xFF01 && scalar <= 0xFF60) return YES;	// Fullwidth forms
	if (scalar >= 0xFFE0 && scalar <= 0xFFE6) return YES;	// Fullwidth signs
	if (scalar == 0x2329 || scalar == 0x232A) return YES;

	// Supplementary CJK and Kana.
	if (scalar >= 0x1B000 && scalar <= 0x1B2FF) return YES;
	if (scalar >= 0x20000 && scalar <= 0x3FFFD) return YES;

	// Emoji and pictographs that terminals give two cells.
	if (scalar >= 0x1F1E6 && scalar <= 0x1F1FF) return YES;	// Regional indicators (flags)
	if (scalar >= 0x1F300 && scalar <= 0x1F64F) return YES;
	if (scalar >= 0x1F680 && scalar <= 0x1F6FF) return YES;
	if (scalar >= 0x1F900 && scalar <= 0x1F9FF) return YES;
	if (scalar >= 0x1FA70 && scalar <= 0x1FAFF) return YES;
	if (scalar >= 0x1F200 && scalar <= 0x1F2FF) return YES;
	if (scalar == 0x1F004 || scalar == 0x1F0CF || scalar == 0x1F18E) return YES;
	if (scalar >= 0x1F191 && scalar <= 0x1F19A) return YES;
	return NO;
}

/// A symbol whose cluster presents as emoji, so a cluster of it is two cells
/// even when a variation selector is not spelled out.
static BOOL MADCLIScalarIsEmoji(uint32_t scalar) {
	if (scalar >= 0x1F300 && scalar <= 0x1FAFF) return YES;
	if (scalar >= 0x1F1E6 && scalar <= 0x1F1FF) return YES;
	if (scalar >= 0x1F200 && scalar <= 0x1F2FF) return YES;
	if (scalar == 0x1F004 || scalar == 0x1F0CF || scalar == 0x1F18E) return YES;
	if (scalar >= 0x1F191 && scalar <= 0x1F19A) return YES;
	if (scalar >= 0x1F680 && scalar <= 0x1F6FF) return YES;

	if (scalar == 0x231A || scalar == 0x231B) return YES;
	if (scalar >= 0x23E9 && scalar <= 0x23EC) return YES;
	if (scalar == 0x23F0 || scalar == 0x23F3) return YES;
	if (scalar >= 0x25FD && scalar <= 0x25FE) return YES;
	if (scalar >= 0x2614 && scalar <= 0x2615) return YES;
	if (scalar >= 0x2648 && scalar <= 0x2653) return YES;
	if (scalar == 0x267F || scalar == 0x2693 || scalar == 0x26A1) return YES;
	if (scalar >= 0x26AA && scalar <= 0x26AB) return YES;
	if (scalar >= 0x26BD && scalar <= 0x26BE) return YES;
	if (scalar >= 0x26C4 && scalar <= 0x26C5) return YES;
	if (scalar == 0x26CE || scalar == 0x26D4 || scalar == 0x26EA) return YES;
	if (scalar >= 0x26F2 && scalar <= 0x26F3) return YES;
	if (scalar == 0x26F5 || scalar == 0x26FA || scalar == 0x26FD) return YES;
	if (scalar == 0x2705) return YES;
	if (scalar >= 0x270A && scalar <= 0x270B) return YES;
	if (scalar == 0x2728 || scalar == 0x274C || scalar == 0x274E) return YES;
	if (scalar >= 0x2753 && scalar <= 0x2755) return YES;
	if (scalar == 0x2757) return YES;
	if (scalar >= 0x2795 && scalar <= 0x2797) return YES;
	if (scalar == 0x27B0 || scalar == 0x27BF) return YES;
	if (scalar >= 0x2B1B && scalar <= 0x2B1C) return YES;
	if (scalar == 0x2B50 || scalar == 0x2B55) return YES;
	return NO;
}

static NSUInteger MADCLIScalarWidth(uint32_t scalar) {
	if (MADCLIScalarIsZeroWidth(scalar)) return 0;
	if (MADCLIScalarIsWide(scalar) || MADCLIScalarIsEmoji(scalar)) return 2;
	return 1;
}

/// One grapheme cluster.  The width is the widest scalar (a base with a
/// combining mark is one cell; a family emoji joined with ZWJ is two, not one
/// per person), with an emoji presentation forcing at least two.
static NSUInteger MADCLIClusterWidth(NSString *cluster) {
	NSUInteger maxWidth = 0;
	BOOL emojiPresentation = NO;
	NSUInteger index = 0;
	while (index < cluster.length) {
		unichar first = [cluster characterAtIndex: index];
		uint32_t scalar = first;
		NSUInteger length = 1;
		if (MADCLIIsHighSurrogate(first) && index + 1 < cluster.length) {
			unichar second = [cluster characterAtIndex: index + 1];
			if (MADCLIIsLowSurrogate(second)) {
				scalar = 0x10000 + (((uint32_t)first - 0xD800) << 10) + ((uint32_t)second - 0xDC00);
				length = 2;
			}
		}
		if (scalar == 0xFE0F) emojiPresentation = YES;
		if (MADCLIScalarIsEmoji(scalar)) emojiPresentation = YES;
		NSUInteger width = MADCLIScalarWidth(scalar);
		if (width > maxWidth) maxWidth = width;
		index += length;
	}
	if (emojiPresentation && maxWidth < 2) maxWidth = 2;
	return maxWidth;
}

NSUInteger MADCLIDisplayWidth(NSString *string) {
	NSUInteger width = 0;
	NSUInteger index = 0;
	while (index < string.length) {
		NSRange range = [string rangeOfComposedCharacterSequenceAtIndex: index];
		if (range.length == 0) break;
		width += MADCLIClusterWidth([string substringWithRange: range]);
		index = NSMaxRange(range);
	}
	return width;
}

static NSString *MADCLISpaces(NSUInteger count) {
	static NSString * const spaces =
		@"                                                                ";
	NSMutableString *out = [NSMutableString stringWithCapacity: count];
	while (count >= spaces.length) {
		[out appendString: spaces];
		count -= spaces.length;
	}
	if (count > 0) [out appendString: [spaces substringToIndex: count]];
	return out;
}

/// One line of a cell or heading.  C0, DEL and C1 are written as \xNN, so a
/// tab, newline, carriage return or ESC in the data cannot break the table or
/// emit a terminal sequence.  U+2028 and U+2029 are escaped for the same
/// reason.  Everything else, including astral characters, passes through.
static NSString *MADCLIEscapedCell(NSString *string) {
	NSMutableString *out = [NSMutableString stringWithCapacity: string.length];
	NSUInteger index = 0;
	while (index < string.length) {
		unichar character = [string characterAtIndex: index];
		if (MADCLIIsHighSurrogate(character) && index + 1 < string.length &&
			MADCLIIsLowSurrogate([string characterAtIndex: index + 1])) {
			[out appendString: [string substringWithRange: NSMakeRange(index, 2)]];
			index += 2;
			continue;
		}
		if (character < 0x20 || (character >= 0x7F && character <= 0x9F)) {
			[out appendFormat: @"\\x%02X", (unsigned int)character];
		} else if (character == 0x2028 || character == 0x2029) {
			[out appendFormat: @"\\x%04X", (unsigned int)character];
		} else {
			[out appendFormat: @"%C", character];
		}
		index++;
	}
	return out;
}

/// Truncate to `width` cells at a cluster boundary, reserving one cell for the
/// ellipsis.  A wide cluster that would overshoot is dropped whole, never cut.
static NSString *MADCLITruncateToWidth(NSString *string, NSUInteger width) {
	if (MADCLIDisplayWidth(string) <= width) return string;
	if (width == 0) return @"";

	NSUInteger budget = width - MADCLIDisplayWidth(MADCLIEllipsis);
	NSMutableString *out = [NSMutableString string];
	NSUInteger used = 0;
	NSUInteger index = 0;
	while (index < string.length) {
		NSRange range = [string rangeOfComposedCharacterSequenceAtIndex: index];
		if (range.length == 0) break;
		NSString *cluster = [string substringWithRange: range];
		NSUInteger clusterWidth = MADCLIClusterWidth(cluster);
		if (used + clusterWidth > budget) break;
		[out appendString: cluster];
		used += clusterWidth;
		index = NSMaxRange(range);
	}
	[out appendString: MADCLIEllipsis];
	return out;
}

#pragma mark - Values

/// The index of every column's value within a row.
static NSArray<NSNumber *> *MADCLITableIndexesForColumns(MADQueryResult *result,
														 NSArray<MADQueryColumn *> *columns) {
	NSMutableArray<NSNumber *> *indexes = [NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		NSUInteger index = [result indexOfColumnWithKey: column.key];
		if (index == NSNotFound) index = 0;
		[indexes addObject: @(index)];
	}
	return indexes;
}

static BOOL MADCLIColumnIsNumeric(MADQueryColumn *column) {
	switch (column.kind) {
		case MADQueryValueKindInteger:
		case MADQueryValueKindNumber:
		case MADQueryValueKindBoolean:
			return YES;
		default:
			return NO;
	}
}

static NSString *MADCLIBase64String(NSData *data) {
	return [data base64EncodedStringWithOptions: 0] ?: @"";
}

static NSString *MADCLIISO8601String(NSDate *date) {
	static NSDateFormatter *formatter = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'";
	});
	return [formatter stringFromDate: date] ?: @"";
}

/// The cell text, or nil for NULL.  Exact decimal strings are untouched; an
/// empty string stays empty (the caller turns it into the `""` marker).
static NSString * _Nullable MADCLIDisplayStringForValue(id value, MADQueryValueKind kind) {
	if (value == nil || [value isKindOfClass: [NSNull class]]) return nil;
	if ([value isKindOfClass: [NSString class]]) return value;
	if ([value isKindOfClass: [NSData class]]) return MADCLIBase64String(value);
	if ([value isKindOfClass: [NSNumber class]]) {
		if (kind == MADQueryValueKindBoolean) {
			return [(NSNumber *)value boolValue] ? @"true" : @"false";
		}
		return [(NSNumber *)value stringValue];
	}
	if ([value isKindOfClass: [NSDate class]]) return MADCLIISO8601String(value);
	return [value description];
}

#pragma mark - Page

static void MADCLIPageForResult(MADQueryResult *result,
								MADCLIRowOptions *options,
								NSUInteger *startOut,
								NSUInteger *shownOut,
								NSUInteger *totalOut,
								BOOL *hasMoreOut) {
	NSUInteger available = result.returned;
	NSUInteger total = MAX(result.rowCount, available);
	NSUInteger offset = MIN(options.offset, available);

	NSUInteger limit = MADCLITablePageRowLimit(options.displayLimit, options.displayLimitIsExplicit, available, offset);

	NSUInteger remaining = available - offset;
	NSUInteger shown = MIN(limit, remaining);
	BOOL hasMore = result.truncated ||
		(offset + shown < available) ||
		(total > offset + shown);

	*startOut = offset;
	*shownOut = shown;
	*totalOut = total;
	*hasMoreOut = hasMore;
}

static NSString *MADCLIPageSummary(NSUInteger total, NSUInteger shown,
								   NSUInteger offset, BOOL hasMore) {
	NSString *count = [NSString stringWithFormat: @"%lu %@",
					   (unsigned long)total, total == 1 ? @"row" : @"rows"];
	if (!hasMore) return count;
	if (offset == 0 && shown > 0) {
		return [count stringByAppendingFormat: @" · showing first %lu", (unsigned long)shown];
	}
	return [count stringByAppendingString: @" · more rows available"];
}

static NSString *MADCLIOmittedColumnsHint(NSUInteger omitted) {
	if (omitted == 1) {
		return @"… 1 more column omitted; use --columns or --vertical to see it.\n";
	}
	return [NSString stringWithFormat:
			@"… %lu more columns omitted; use --columns or --vertical to see them.\n",
			(unsigned long)omitted];
}

#pragma mark - Lines

static NSString *MADCLITableLine(NSArray<NSString *> *cells,
								 NSArray<NSNumber *> *widths,
								 NSArray<MADQueryColumn *> *columns,
								 NSArray<NSNumber *> * _Nullable nullFlags,
								 BOOL color) {
	NSMutableString *line = [NSMutableString string];
	for (NSUInteger column = 0; column < cells.count; column++) {
		if (column > 0) [line appendString: MADCLIColumnSeparator];

		NSUInteger width = widths[column].unsignedIntegerValue;
		NSString *visible = MADCLITruncateToWidth(cells[column], width);
		NSUInteger padding = width - MADCLIDisplayWidth(visible);
		BOOL isNull = nullFlags != nil && nullFlags[column].boolValue;
		BOOL rightAligned = MADCLIColumnIsNumeric(columns[column]);
		BOOL isLast = (column + 1 == cells.count);

		NSString *core = visible;
		if (isNull && color) {
			core = [NSString stringWithFormat: @"%@%@%@", MADCLIAnsiNull, visible, MADCLIAnsiReset];
		}

		if (rightAligned) {
			[line appendString: MADCLISpaces(padding)];
			[line appendString: core];
		} else if (isLast) {
			[line appendString: core];
		} else {
			[line appendString: core];
			[line appendString: MADCLISpaces(padding)];
		}
	}
	[line appendString: @"\n"];
	return line;
}

static NSString *MADCLITableRule(NSArray<NSNumber *> *widths, BOOL color) {
	static NSString * const dashes =
		@"----------------------------------------------------------------";
	NSMutableString *rule = [NSMutableString string];
	for (NSUInteger column = 0; column < widths.count; column++) {
		if (column > 0) [rule appendString: MADCLIColumnSeparator];
		NSUInteger remaining = widths[column].unsignedIntegerValue;
		while (remaining >= dashes.length) {
			[rule appendString: dashes];
			remaining -= dashes.length;
		}
		if (remaining > 0) [rule appendString: [dashes substringToIndex: remaining]];
	}
	if (color) {
		return [NSString stringWithFormat: @"%@%@%@\n", MADCLIAnsiDim, rule, MADCLIAnsiReset];
	}
	return [rule stringByAppendingString: @"\n"];
}

static NSString *MADCLIVerticalString(NSArray<NSArray *> *rows,
									  NSArray<MADQueryColumn *> *columns,
									  NSUInteger shown,
									  NSUInteger total,
									  NSUInteger offset,
									  BOOL hasMore,
									  BOOL color) {
	NSMutableArray<NSString *> *blocks = [NSMutableArray arrayWithCapacity: rows.count];
	for (NSArray *row in rows) {
		NSMutableString *block = [NSMutableString string];
		for (NSUInteger column = 0; column < columns.count; column++) {
			if (column > 0) [block appendString: @"\n"];
			id value = column < row.count ? row[column] : [NSNull null];
			NSString *text = MADCLIDisplayStringForValue(value, columns[column].kind);
			BOOL isNull = (text == nil);
			if (isNull) {
				text = MADCLINullMarker;
			} else if (text.length == 0) {
				text = MADCLIEmptyMarker;
			}
			text = MADCLIEscapedCell(text);
			if (isNull && color) {
				text = [NSString stringWithFormat: @"%@%@%@", MADCLIAnsiNull, text, MADCLIAnsiReset];
			}
			[block appendFormat: @"%@: %@", MADCLIEscapedCell(columns[column].key), text];
		}
		[blocks addObject: block];
	}

	NSMutableString *out = [NSMutableString string];
	if (blocks.count > 0) {
		[out appendString: [blocks componentsJoinedByString: @"\n\n"]];
		[out appendString: @"\n\n"];
	}
	[out appendString: MADCLIPageSummary(total, shown, offset, hasMore)];
	[out appendString: @"\n"];
	return out;
}

static NSArray<NSArray *> *MADCLIProjectedRows(MADQueryResult *result,
											  NSArray<MADQueryColumn *> *columns,
											  NSArray<NSNumber *> *indexes,
											  NSUInteger start,
											  NSUInteger shown,
											  NSError **error) {
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: shown];
	for (NSUInteger rowIndex = start; rowIndex < start + shown; rowIndex++) {
		NSArray *row = [result rowAtIndex: rowIndex];
		if (row == nil) {
			NSError *readError = [result rowReadError];
			if (readError == nil) {
				readError = [NSError errorWithDomain: MADCLIOutputErrorDomain
												code: MADCLIOutputErrorSerialization
											userInfo: @{ NSLocalizedDescriptionKey: @"A result row could not be read." }];
			}
			if (error != NULL) *error = readError;
			return nil;
		}
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger column = 0; column < columns.count; column++) {
			NSUInteger index = indexes[column].unsignedIntegerValue;
			[values addObject: index < row.count ? row[index] : [NSNull null]];
		}
		[rows addObject: values];
	}
	return rows;
}

#pragma mark - Writer

@implementation MADCLITableWriter

+ (NSError *)writeResult:(MADQueryResult *)result
				 options:(MADCLIRowOptions *)options
				  toFile:(FILE *)file {

	MADCLIRowOptions *effective = options ?: [[MADCLIRowOptions alloc] init];

	NSError *columnError = nil;
	NSArray<MADQueryColumn *> *columns =
		MADCLIColumnsForResult(result, effective.selectedColumnKeys, &columnError);
	if (columns == nil) return columnError;

	NSUInteger start = 0, shown = 0, total = 0;
	BOOL hasMore = NO;
	MADCLIPageForResult(result, effective, &start, &shown, &total, &hasMore);

	if (columns.count == 0) {
		return [self writeColumns: columns rows: @[] total: total shown: shown hasMore: hasMore
						  options: effective toFile: file];
	}

	NSArray<NSNumber *> *indexes = MADCLITableIndexesForColumns(result, columns);
	NSError *rowError = nil;
	NSArray<NSArray *> *pageRows = MADCLIProjectedRows(result, columns, indexes, start, shown, &rowError);
	if (pageRows == nil) return rowError;
	return [self writeColumns: columns rows: pageRows total: total shown: shown hasMore: hasMore
					  options: effective toFile: file];
}

+ (NSError *)writeColumns:(NSArray<MADQueryColumn *> *)columns
					 rows:(NSArray<NSArray *> *)rows
					total:(NSUInteger)total
					shown:(NSUInteger)shown
				  hasMore:(BOOL)hasMore
				  options:(MADCLIRowOptions *)options
				   toFile:(FILE *)file {

	MADCLIRowOptions *effective = options ?: [[MADCLIRowOptions alloc] init];
	BOOL allowColor = effective.color && effective.format != MADCLIRowFormatText;

	if (columns.count == 0) {
		NSString *out = [MADCLIPageSummary(total, shown, effective.offset, hasMore)
						 stringByAppendingString: @"\n"];
		return MADCLIWriteStringToFile(out, file);
	}

	if (effective.isVertical) {
		NSString *out = MADCLIVerticalString(rows, columns, shown, total, effective.offset, hasMore, allowColor);
		return MADCLIWriteStringToFile(out, file);
	}

	NSMutableArray<NSString *> *headerCells =
		[NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[headerCells addObject: MADCLIEscapedCell(column.name)];
	}

	NSMutableArray<NSArray<NSString *> *> *pageRows =
		[NSMutableArray arrayWithCapacity: rows.count];
	NSMutableArray<NSArray<NSNumber *> *> *pageNulls =
		[NSMutableArray arrayWithCapacity: rows.count];

	for (NSArray *row in rows) {
		NSMutableArray<NSString *> *cells = [NSMutableArray arrayWithCapacity: columns.count];
		NSMutableArray<NSNumber *> *nulls = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger column = 0; column < columns.count; column++) {
			id value = column < row.count ? row[column] : [NSNull null];
			NSString *text = MADCLIDisplayStringForValue(value, columns[column].kind);
			BOOL isNull = (text == nil);
			if (isNull) {
				text = MADCLINullMarker;
			} else if (text.length == 0) {
				text = MADCLIEmptyMarker;
			}
			[cells addObject: MADCLIEscapedCell(text)];
			[nulls addObject: @(isNull)];
		}
		[pageRows addObject: cells];
		[pageNulls addObject: nulls];
	}

	NSMutableArray<NSNumber *> *naturalWidths =
		[NSMutableArray arrayWithCapacity: columns.count];
	NSUInteger column = 0;
	for (NSString *header in headerCells) {
		NSUInteger natural = MADCLIDisplayWidth(header);
		for (NSArray<NSString *> *cells in pageRows) {
			NSUInteger width = MADCLIDisplayWidth(cells[column]);
			if (width > natural) natural = width;
		}
		[naturalWidths addObject: @(natural)];
		column++;
	}

	NSUInteger maxWidth = effective.width > 0 ? effective.width : MADCLIDefaultTableWidth;
	NSMutableArray<NSNumber *> *included = [NSMutableArray array];
	NSMutableArray<NSNumber *> *fittedWidths = [NSMutableArray array];
	NSUInteger used = 0;
	for (NSUInteger candidate = 0; candidate < columns.count; candidate++) {
		NSUInteger extra = included.count > 0 ? MADCLIColumnSeparatorWidth : 0;
		if (used + extra >= maxWidth) break;
		NSUInteger available = maxWidth - used - extra;
		NSUInteger wanted = naturalWidths[candidate].unsignedIntegerValue;
		if (wanted <= available) {
			[included addObject: @(candidate)];
			[fittedWidths addObject: @(wanted)];
			used += extra + wanted;
		} else if (included.count == 0) {
			// A single column too wide for the terminal is cut to the width
			// rather than omitted; there is nothing else to show.
			[included addObject: @(candidate)];
			[fittedWidths addObject: @(available)];
			break;
		} else {
			break;
		}
	}

	NSUInteger omitted = columns.count - included.count;

	NSMutableArray<NSNumber *> *lineWidths = [NSMutableArray arrayWithCapacity: included.count];
	NSMutableArray<MADQueryColumn *> *lineColumns = [NSMutableArray arrayWithCapacity: included.count];
	NSMutableArray<NSString *> *lineHeader = [NSMutableArray arrayWithCapacity: included.count];
	for (NSUInteger line = 0; line < included.count; line++) {
		NSUInteger index = included[line].unsignedIntegerValue;
		[lineWidths addObject: fittedWidths[line]];
		[lineColumns addObject: columns[index]];
		[lineHeader addObject: headerCells[index]];
	}

	NSMutableString *out = [NSMutableString string];
	[out appendString: MADCLITableLine(lineHeader, lineWidths, lineColumns, nil, NO)];
	[out appendString: MADCLITableRule(lineWidths, allowColor)];

	for (NSUInteger rowIndex = 0; rowIndex < pageRows.count; rowIndex++) {
		NSArray<NSString *> *cells = pageRows[rowIndex];
		NSArray<NSNumber *> *nulls = pageNulls[rowIndex];
		NSMutableArray<NSString *> *lineCells = [NSMutableArray arrayWithCapacity: included.count];
		NSMutableArray<NSNumber *> *lineNulls = [NSMutableArray arrayWithCapacity: included.count];
		for (NSUInteger line = 0; line < included.count; line++) {
			NSUInteger index = included[line].unsignedIntegerValue;
			[lineCells addObject: cells[index]];
			[lineNulls addObject: nulls[index]];
		}
		[out appendString: MADCLITableLine(lineCells, lineWidths, lineColumns, lineNulls, allowColor)];
	}

	if (omitted > 0) [out appendString: MADCLIOmittedColumnsHint(omitted)];
	[out appendString: MADCLIPageSummary(total, shown, effective.offset, hasMore)];
	[out appendString: @"\n"];
	return MADCLIWriteStringToFile(out, file);
}

@end
