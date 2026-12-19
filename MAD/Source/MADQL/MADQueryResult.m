//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQueryResult.m
//  MAD
//

#import "MADQueryResult.h"
#import <MADFoundation/MADDataType.h>
#include <stdlib.h>
#include <string.h>

NSString *MADQueryValueTypeName(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger:	return @"Integer";
		case MADQueryValueKindNumber:	return @"Number";
		case MADQueryValueKindText:		return @"String";
		case MADQueryValueKindBoolean:	return @"Boolean";
		case MADQueryValueKindDate:		return @"Date";
		case MADQueryValueKindTime:		return @"Time";
		case MADQueryValueKindTimestamp:return @"Timestamp";
		case MADQueryValueKindBinary:	return @"Binary";
		case MADQueryValueKindNull:		return @"Null";
		case MADQueryValueKindUnknown:	break;
	}
	return @"Unknown";
}

NSString *MADQueryValueEncodingName(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger:	return @"number";
		case MADQueryValueKindNumber:	return @"decimal-string";
		case MADQueryValueKindBoolean:	return @"boolean";
		case MADQueryValueKindBinary:	return @"base64";
		case MADQueryValueKindNull:		return @"string";
		case MADQueryValueKindText:
		case MADQueryValueKindDate:
		case MADQueryValueKindTime:
		case MADQueryValueKindTimestamp:
		case MADQueryValueKindUnknown:	break;
	}
	return @"string";
}

/// The largest integer in the contiguous safe IEEE-754 JSON-number range.
/// ±2^53 are individually exact doubles but outside this contiguous range
/// (2^53 + 1 is not representable), so they are emitted as canonical strings.
static const long long MADQuerySafeIntegerLimit = 9007199254740991LL;


/// Enforces a declared decimal scale on a numeric string.  Values with fewer
/// fraction digits gain trailing zeros; values with more fraction digits than
/// the declared scale are rounded half away from zero to that scale (for
/// example a binary real artifact such as 1158.3799999999999 becomes 1158.38).
/// The conversion is exact decimal-string arithmetic, so values with more
/// digits than NSDecimalNumber's 38-digit significand, and scientific-notation
/// inputs, keep every digit they need.  Text that is not a decimal number is
/// returned unchanged.
NSString *MADQueryStringAtScale(NSString *text, int16_t scale) {
	if (scale <= 0 || text.length == 0) return text;
	return MADDecimalStringAtScale(text, (NSInteger)scale);
}

static NSString *MADQueryISOString(NSDate *date, MADQueryValueKind kind) {
	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier: NSCalendarIdentifierGregorian];
	calendar.timeZone = [NSTimeZone timeZoneWithName: @"UTC"] ?: [NSTimeZone timeZoneForSecondsFromGMT: 0];
	NSDateComponents *c = [calendar components:
		NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
		NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond | NSCalendarUnitNanosecond
										   fromDate: date];
	if (kind == MADQueryValueKindDate) {
		return [NSString stringWithFormat: @"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
	}
	if (kind == MADQueryValueKindTime) {
		return [NSString stringWithFormat: @"%02ld:%02ld:%02ld", (long)c.hour, (long)c.minute, (long)c.second];
	}
	NSString *fraction = @"";
	if (c.nanosecond > 0) {
		NSMutableString *digits = [NSMutableString stringWithFormat: @"%09ld", (long)c.nanosecond];
		while (digits.length > 1 && [digits hasSuffix: @"0"]) {
			[digits deleteCharactersInRange: NSMakeRange(digits.length - 1, 1)];
		}
		fraction = [NSString stringWithFormat: @".%@", digits];
	}
	return [NSString stringWithFormat: @"%04ld-%02ld-%02ldT%02ld:%02ld:%02ld%@Z",
			(long)c.year, (long)c.month, (long)c.day,
			(long)c.hour, (long)c.minute, (long)c.second, fraction];
}

@implementation MADQueryColumn

- (instancetype)initWithKey:(NSString *)key name:(NSString *)name kind:(MADQueryValueKind)kind {
	return [self initWithKey: key name: name kind: kind scale: 0];
}

- (instancetype)initWithKey:(NSString *)key name:(NSString *)name kind:(MADQueryValueKind)kind scale:(int16_t)scale {
	if (self = [super init]) {
		_key = [key copy];
		_name = [(name.length > 0 ? name : key) copy];
		_kind = kind;
		_scale = scale;
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSString *)typeName { return MADQueryValueTypeName(self.kind); }
- (NSString *)encoding { return MADQueryValueEncodingName(self.kind); }

- (id)machineValueForValue:(id)value {
	if (value == nil || [value isKindOfClass:[NSNull class]]) return [NSNull null];

	switch (self.kind) {
		case MADQueryValueKindInteger: {
			if (![value isKindOfClass:[NSNumber class]]) return [value description];
			long long integer = [(NSNumber *)value longLongValue];
			if (integer > MADQuerySafeIntegerLimit || integer < -MADQuerySafeIntegerLimit) {
				return [NSString stringWithFormat:@"%lld", integer];
			}
			return @(integer);
		}
		case MADQueryValueKindNumber: {
			NSString *text = nil;
			BOOL alreadyText = [value isKindOfClass: [NSString class]];
			if (alreadyText) text = (NSString *)value;
			else if ([value isKindOfClass: [NSDecimalNumber class]]) text = [(NSDecimalNumber *)value stringValue];
			else if ([value isKindOfClass: [NSNumber class]]) text = [(NSNumber *)value stringValue];
			else text = [value description];
			if (text == nil) return @"";
			if (!alreadyText) {
				// GNUstep NSDecimalNumber/NSNumber stringValue may spell large
				// exact numbers scientifically (5.9922426E7); expand those into
				// plain digits.  Plain decimal strings keep every written digit
				// and scale when the column has no declared scale.
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil) text = canonical;
			}
			if (self.scale > 0) return MADQueryStringAtScale(text, self.scale);
			return text;
		}
		case MADQueryValueKindBoolean:
			return @([(NSNumber *)value boolValue]);
		case MADQueryValueKindBinary:
			if ([value isKindOfClass:[NSData class]]) return value;
			if ([value isKindOfClass:[NSString class]]) {
				return [(NSString *)value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
			}
			return [NSData data];
		case MADQueryValueKindNull:
			return value;
		case MADQueryValueKindDate:
		case MADQueryValueKindTime:
		case MADQueryValueKindTimestamp:
			if ([value isKindOfClass:[NSString class]]) return value;
			if ([value isKindOfClass:[NSDate class]]) return MADQueryISOString(value, self.kind);
			return [value description];
		case MADQueryValueKindText:
		case MADQueryValueKindUnknown:
			if ([value isKindOfClass:[NSString class]]) return value;
			return [value description];
	}
	return value;
}

@end

@implementation MADQueryResult {
	NSArray<NSArray *> *_materializedRows;
	id<MADQueryResultRowSource> _rowSource;
	NSError *_rowReadError;
}

- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
						   rows:(NSArray<NSArray *> *)rows
					   rowCount:(NSUInteger)rowCount
					  truncated:(BOOL)truncated {
	if (self = [super init]) {
		_columns = [columns copy];
		_materializedRows = [rows copy];
		_rowSource = nil;
		_rowCount = rowCount;
		_truncated = truncated;
	}
	return self;
}

- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
					   rowCount:(NSUInteger)rowCount
					  rowSource:(id<MADQueryResultRowSource>)rowSource
					  truncated:(BOOL)truncated {
	if (self = [super init]) {
		_columns = [columns copy];
		_materializedRows = nil;
		_rowSource = rowSource;
		_rowCount = rowCount;
		_truncated = truncated;
	}
	return self;
}

- (NSArray<NSArray *> *)rows {
	if (_materializedRows == nil) {
		NSUInteger count = _rowSource != nil ? _rowSource.rowCount : 0;
		NSMutableArray *rows = [NSMutableArray arrayWithCapacity: count];
		for (NSUInteger index = 0; index < count; index++) {
			NSArray *row = [_rowSource rowAtIndex: index];
			if (row == nil) {
				NSError *readError = nil;
				if ([_rowSource respondsToSelector: @selector(rowReadError)]) {
					readError = [_rowSource rowReadError];
				}
				_rowReadError = readError;
				NSString *reason = readError.localizedDescription.length > 0
					? [NSString stringWithFormat: @"A result row could not be read: %@", readError.localizedDescription]
					: @"A row source returned nil for a row inside its declared count.";
				@throw [NSException exceptionWithName: NSInternalInconsistencyException
											   reason: reason
											 userInfo: readError != nil ? @{ NSUnderlyingErrorKey: readError } : nil];
			}
			[rows addObject: row];
		}
		_materializedRows = [rows copy];
		_rowSource = nil;
	}
	return _materializedRows;
}

- (NSUInteger)returned {
	if (_materializedRows != nil) return _materializedRows.count;
	return _rowSource != nil ? _rowSource.rowCount : 0;
}

- (nullable NSArray *)rowAtIndex:(NSUInteger)index {
	if (index >= self.returned) return nil;
	if (_materializedRows != nil) return _materializedRows[index];
	NSArray *row = [_rowSource rowAtIndex: index];
	if (row == nil && _rowSource != nil) {
		NSError *readError = nil;
		if ([_rowSource respondsToSelector: @selector(rowReadError)]) {
			readError = [_rowSource rowReadError];
		}
		if (readError == nil) {
			readError = [NSError errorWithDomain: @"com.everydayapps.mad.madql"
											code: 1
										userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The result row could not be read.", @"Error when a MADQL result row source fails to return a readable row.") }];
		}
		_rowReadError = readError;
	}
	return row;
}

- (nullable NSError *)rowReadError {
	if (_rowReadError != nil) return _rowReadError;
	if (_rowSource != nil && [_rowSource respondsToSelector: @selector(rowReadError)]) {
		return [_rowSource rowReadError];
	}
	return nil;
}

- (NSUInteger)indexOfColumnWithKey:(NSString *)key {
	NSUInteger index = 0;
	for (MADQueryColumn *column in self.columns) {
		if ([column.key isEqualToString:key]) return index;
		index++;
	}
	return NSNotFound;
}

@end
