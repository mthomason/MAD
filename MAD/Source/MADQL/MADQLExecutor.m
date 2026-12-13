//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLExecutor.m
//  MAD
//

#import "MADQLExecutor.h"
#import "MADQLError.h"

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseSQLProtocol.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <sqlite3.h>

#pragma mark - Small helpers

static NSString *MADQLSQLiteIdentifier(NSString *identifier) {
	NSString *escaped = [identifier stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
}

static NSString *MADQLSQLiteLiteral(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString: @"'" withString: @"''"];
	return [NSString stringWithFormat: @"'%@'", escaped];
}

static NSString *MADQLStringForJoinSQL(MADQLJoinKind kind) {
	switch (kind) {
		case MADQLJoinKindInner:	return @"INNER JOIN";
		case MADQLJoinKindLeft:		return @"LEFT JOIN";
		case MADQLJoinKindRight:	return @"RIGHT JOIN";
		case MADQLJoinKindFull:		return @"FULL JOIN";
	}
	return @"INNER JOIN";
}

static NSString *MADQLStringForOperatorSQL(MADQLPredicateOperator op) {
	return MADQLStringForPredicateOperator(op);
}

static NSString *MADQLISODateString(NSDate *date, BOOL dateOnly, BOOL timeOnly) {
	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier: NSCalendarIdentifierGregorian];
	calendar.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
	NSDateComponents *components = [calendar components:
		NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
		NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond | NSCalendarUnitNanosecond
											   fromDate: date];
	if (dateOnly) {
		return [NSString stringWithFormat: @"%04ld-%02ld-%02ld",
				(long)components.year, (long)components.month, (long)components.day];
	}
	if (timeOnly) {
		return [NSString stringWithFormat: @"%02ld:%02ld:%02ld",
				(long)components.hour, (long)components.minute, (long)components.second];
	}
	NSString *fraction = @"";
	if (components.nanosecond > 0) {
		NSMutableString *digits = [NSMutableString stringWithFormat: @"%09ld", (long)components.nanosecond];
		while (digits.length > 1 && [digits hasSuffix: @"0"]) [digits deleteCharactersInRange: NSMakeRange(digits.length - 1, 1)];
		fraction = [NSString stringWithFormat: @".%@", digits];
	}
	return [NSString stringWithFormat: @"%04ld-%02ld-%02ldT%02ld:%02ld:%02ld%@Z",
			(long)components.year, (long)components.month, (long)components.day,
			(long)components.hour, (long)components.minute, (long)components.second, fraction];
}

static NSString *MADQLStringFromDateComponents(NSDateComponents *components, BOOL dateOnly, BOOL timeOnly) {
	if (dateOnly) {
		return [NSString stringWithFormat: @"%04ld-%02ld-%02ld",
				(long)components.year, (long)components.month, (long)components.day];
	}
	if (timeOnly) {
		return [NSString stringWithFormat: @"%02ld:%02ld:%02ld",
				(long)components.hour, (long)components.minute, (long)components.second];
	}
	return [NSString stringWithFormat: @"%04ld-%02ld-%02ldT%02ld:%02ld:%02ldZ",
			(long)components.year, (long)components.month, (long)components.day,
			(long)components.hour, (long)components.minute, (long)components.second];
}

static MADQueryValueKind MADQLKindForColumnType(MADDataType type) {
	switch (type) {
		case MADDataTypeBit:		return MADQueryValueKindBoolean;
		case MADDataTypeBlob:
		case MADDataTypeImage:
		case MADDataTypeGeometry:	return MADQueryValueKindBinary;
		case MADDataTypeDate:		return MADQueryValueKindDate;
		case MADDataTypeTime:		return MADQueryValueKindTime;
		case MADDataTypeDateTime:
		case MADDataTypeTimeStamp:	return MADQueryValueKindTimestamp;
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeShort:
		case MADDataTypeYear:		return MADQueryValueKindInteger;
		// ENUM and SET are label sets in MySQL; the label is the value.  Treating
		// them as integers coerced every row to 0.
		case MADDataTypeEnum:
		case MADDataTypeSet:		return MADQueryValueKindText;
		case MADDataTypeDecimal:
		case MADDataTypeNumber:
		case MADDataTypeFloat:
		case MADDataTypeDouble:		return MADQueryValueKindNumber;
		case MADDataTypeString:
		case MADDataTypeVarChar:	return MADQueryValueKindText;
		default:					return MADQueryValueKindUnknown;
	}
}

/// An integer output must carry an actual integer.  A double that is not
/// integral, or a label such as a MySQL ENUM value, must fail rather than be
/// truncated to a plausible-looking number.
static BOOL MADQLStrictInteger(id value, long long *result) {
	if ([value isKindOfClass: [NSNumber class]]) {
		NSNumber *number = value;
		const char *type = number.objCType;
		if (type != NULL && (type[0] == 'd' || type[0] == 'f')) {
			double numberValue = number.doubleValue;
			if (!isfinite(numberValue) || numberValue != trunc(numberValue) ||
				numberValue < (double)LLONG_MIN || numberValue > (double)LLONG_MAX) {
				return NO;
			}
		}
		if (result) *result = number.longLongValue;
		return YES;
	}
	if ([value isKindOfClass: [NSString class]]) {
		const char *text = ((NSString *)value).UTF8String;
		if (text == NULL || text[0] == '\0') return NO;
		const char *first = text;
		if (*first == '+' || *first == '-') first++;
		if (*first < '0' || *first > '9') return NO;
		char *end = NULL;
		errno = 0;
		long long parsed = strtoll(text, &end, 10);
		if (errno == ERANGE || end == text || end == NULL || *end != '\0') return NO;
		if (result) *result = parsed;
		return YES;
	}
	return NO;
}

static id MADQLNormalizedValue(id value, MADQueryValueKind kind, int16_t scale,
							   NSString * _Nullable * _Nullable failure) {
	if (failure != NULL) *failure = nil;
	if (value == nil || [value isKindOfClass: [NSNull class]]) return [NSNull null];

	if ([value isKindOfClass: [NSDate class]]) {
		NSDate *date = value;
		switch (kind) {
			case MADQueryValueKindDate:			return MADQLISODateString(date, YES, NO);
			case MADQueryValueKindTime:			return MADQLISODateString(date, NO, YES);
			case MADQueryValueKindTimestamp:	return MADQLISODateString(date, NO, NO);
			default:							return MADQLISODateString(date, NO, NO);
		}
	}
	if ([value isKindOfClass: [NSDateComponents class]]) {
		NSDateComponents *components = value;
		switch (kind) {
			case MADQueryValueKindDate:			return MADQLStringFromDateComponents(components, YES, NO);
			case MADQueryValueKindTime:			return MADQLStringFromDateComponents(components, NO, YES);
			case MADQueryValueKindTimestamp:	return MADQLStringFromDateComponents(components, NO, NO);
			default:							return MADQLStringFromDateComponents(components, NO, NO);
		}
	}

	switch (kind) {
		case MADQueryValueKindInteger: {
			long long parsed = 0;
			if (!MADQLStrictInteger(value, &parsed)) {
				if (failure != NULL) {
					*failure = [NSString stringWithFormat:
								@"the value '%@' is not an integer this output can represent", value];
				}
				return nil;
			}
			return @(parsed);
		}
		case MADQueryValueKindBoolean: {
			if ([value isKindOfClass: [NSNumber class]]) return @([(NSNumber *)value boolValue]);
			if ([value isKindOfClass: [NSString class]]) {
				NSString *lower = [(NSString *)value lowercaseString];
				return @(!([lower isEqualToString: @"0"] || [lower isEqualToString: @"false"] || lower.length == 0));
			}
			return @YES;
		}
		case MADQueryValueKindNumber: {
			NSString *text = nil;
			if ([value isKindOfClass: [NSNumber class]]) {
				double number = [(NSNumber *)value doubleValue];
				if (!isfinite(number)) {
					if (failure != NULL) *failure = [NSString stringWithFormat:
						@"the non-finite value '%@'", [(NSNumber *)value stringValue]];
					return nil;
				}
				text = [(NSNumber *)value stringValue];
			} else if ([value isKindOfClass: [NSDecimalNumber class]]) {
				NSDecimalNumber *decimal = value;
				if ([decimal isEqualToNumber: [NSDecimalNumber notANumber]]) {
					if (failure != NULL) *failure = @"the non-finite value 'NaN'";
					return nil;
				}
				text = [decimal stringValue];
			} else {
				text = [value description];
			}
			NSString *lower = text.lowercaseString;
			if ([lower isEqualToString: @"nan"] || [lower isEqualToString: @"inf"] ||
				[lower isEqualToString: @"-inf"] || [lower isEqualToString: @"infinity"] ||
				[lower isEqualToString: @"-infinity"]) {
				if (failure != NULL) *failure = [NSString stringWithFormat:
					@"the non-finite value '%@'", text];
				return nil;
			}
			// The declared decimal scale is part of the value: 40 stored as an
			// integer in NUMERIC(12,2) is "40.00", not "40".
			return scale > 0 ? MADQueryStringAtScale(text, scale) : text;
		}
		case MADQueryValueKindBinary: {
			if ([value isKindOfClass: [NSData class]]) return value;
			return [[value description] dataUsingEncoding: NSUTF8StringEncoding] ?: [NSData data];
		}
		case MADQueryValueKindText:
		case MADQueryValueKindDate:
		case MADQueryValueKindTime:
		case MADQueryValueKindTimestamp:
		case MADQueryValueKindNull:
		case MADQueryValueKindUnknown:
			if ([value isKindOfClass: [NSString class]]) return value;
			return [value description];
	}
	return value;
}

static MADQueryValueKind MADQLKindForValue(id value) {
	if (value == nil || [value isKindOfClass: [NSNull class]]) return MADQueryValueKindNull;
	if ([value isKindOfClass: [NSNumber class]]) {
		const char *type = [(NSNumber *)value objCType];
		BOOL floating = type != NULL && (strcmp(type, "f") == 0 || strcmp(type, "d") == 0);
		return floating ? MADQueryValueKindNumber : MADQueryValueKindInteger;
	}
	if ([value isKindOfClass: [NSData class]]) return MADQueryValueKindBinary;
	if ([value isKindOfClass: [NSDate class]] || [value isKindOfClass: [NSDateComponents class]]) {
		return MADQueryValueKindTimestamp;
	}
	if ([value isKindOfClass: [NSString class]]) return MADQueryValueKindText;
	return MADQueryValueKindText;
}

/// A driver that prepares an aliased projection before its first row reports a
/// Null type for the alias.  Infer the kind from the values once they exist, so
/// the machine result (and JSON) keep the type the data actually has.
static NSArray<MADQueryColumn *> *MADQLInferredColumns(NSArray<MADQueryColumn *> *columns,
													   NSArray<NSArray *> *rows) {
	NSMutableArray<MADQueryColumn *> *result = [NSMutableArray arrayWithCapacity: columns.count];
	for (NSUInteger c = 0; c < columns.count; c++) {
		MADQueryColumn *column = columns[c];
		MADQueryValueKind kind = column.kind;
		if (kind == MADQueryValueKindNull || kind == MADQueryValueKindUnknown) {
			kind = MADQueryValueKindUnknown;
			for (NSArray *row in rows) {
				id value = c < row.count ? row[c] : nil;
				if (value == nil || [value isKindOfClass: [NSNull class]]) continue;
				kind = MADQLKindForValue(value);
				break;
			}
		}
		[result addObject: [[MADQueryColumn alloc] initWithKey: column.key name: column.name kind: kind
														 scale: column.scale]];
	}
	return result;
}

static unsigned long long MADQLApproximateBytesForValue(id value) {
	if (value == nil || [value isKindOfClass: [NSNull class]]) return 1;
	if ([value isKindOfClass: [NSData class]]) return [(NSData *)value length];
	if ([value isKindOfClass: [NSString class]]) return [(NSString *)value lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	return 16;
}

#pragma mark - Decimal aggregates

static NSDecimalNumberHandler *MADQLDecimalHandler(void) {
	static NSDecimalNumberHandler *handler;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		handler = [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode: NSRoundPlain
																		scale: NSDecimalNoScale
															 raiseOnExactness: YES
															  raiseOnOverflow: YES
															 raiseOnUnderflow: YES
														   raiseOnDivideByZero: YES];
	});
	return handler;
}

static BOOL MADQLDecimalPrecisionIsSupported(NSString *string) {
	NSUInteger length = string.length;
	NSUInteger i = 0;
	if (i < length) {
		unichar sign = [string characterAtIndex: i];
		if (sign == '+' || sign == '-') i++;
	}
	NSMutableString *digits = [NSMutableString string];
	BOOL sawDigit = NO;
	while (i < length) {
		unichar c = [string characterAtIndex: i];
		if (c < '0' || c > '9') break;
		[digits appendFormat: @"%C", c];
		sawDigit = YES;
		i++;
	}
	if (i < length && [string characterAtIndex: i] == '.') {
		i++;
		while (i < length) {
			unichar c = [string characterAtIndex: i];
			if (c < '0' || c > '9') break;
			[digits appendFormat: @"%C", c];
			sawDigit = YES;
			i++;
		}
	}
	if (!sawDigit) return NO;
	if (i < length) {
		unichar marker = [string characterAtIndex: i];
		if (marker != 'e' && marker != 'E') return NO;
		i++;
		BOOL negative = NO;
		if (i < length) {
			unichar sign = [string characterAtIndex: i];
			if (sign == '+' || sign == '-') {
				negative = sign == '-';
				i++;
			}
		}
		NSUInteger exponentStart = i;
		while (i < length) {
			unichar c = [string characterAtIndex: i];
			if (c < '0' || c > '9') break;
			i++;
		}
		NSUInteger exponentLength = i - exponentStart;
		if (exponentLength == 0) return NO;
		if (exponentLength > 4) return NO;
		NSInteger exponentValue = [string substringWithRange: NSMakeRange(exponentStart, exponentLength)].integerValue;
		if (negative) exponentValue = -exponentValue;
		if (exponentValue > 127 || exponentValue < -128) return NO;
	}
	if (i != length) return NO;
	NSUInteger first = 0;
	while (first < digits.length && [digits characterAtIndex: first] == '0') first++;
	NSUInteger last = digits.length;
	while (last > first && [digits characterAtIndex: last - 1] == '0') last--;
	return last - first <= 38;
}

static NSDecimalNumber *MADQLDecimalFromValue(sqlite3_value *value) {
	const unsigned char *text = sqlite3_value_text(value);
	if (text == NULL) return nil;
	NSString *string = [NSString stringWithUTF8String: (const char *)text];
	if (string.length == 0) return nil;
	if (!MADQLDecimalPrecisionIsSupported(string)) return nil;
	NSDecimalNumber *number = [NSDecimalNumber decimalNumberWithString: string
																locale: @{ NSLocaleDecimalSeparator: @"." }];
	if (number == nil || [number isEqual: [NSDecimalNumber notANumber]]) return nil;
	return number;
}

static void MADQLDecimalFail(NSMutableDictionary *state, NSString *message) {
	if (state[@"error"] == nil && message.length > 0) state[@"error"] = message;
}

static BOOL MADQLDecimalValueIsUsable(NSDecimalNumber *value) {
	return value != nil && ![value isEqual: [NSDecimalNumber notANumber]];
}

static NSError *MADQLSourceQueryError(NSError *underlying, NSString *sourceName, NSString *querySymbol) {
	NSError *wrapped = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
									  [NSString stringWithFormat: @"The source '%@' could not run the query: %@",
									   sourceName, underlying.localizedDescription ?: @"unknown error"],
									  @"execute", sourceName, querySymbol);
	if (underlying == nil) return wrapped;
	NSMutableDictionary *userInfo = [wrapped.userInfo mutableCopy];
	userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: wrapped.domain code: wrapped.code userInfo: userInfo];
}

static NSMutableDictionary *MADQLAggregateState(sqlite3_context *context) {
	void **slot = sqlite3_aggregate_context(context, sizeof(void *));
	if (slot == NULL) return nil;
	NSMutableDictionary *state = (__bridge NSMutableDictionary *)(*slot);
	if (state == nil) {
		state = [NSMutableDictionary dictionary];
		*slot = (__bridge_retained void *)state;
	}
	return state;
}

static NSUInteger MADQLDecimalScaleForString(NSString *string) {
	NSRange dot = [string rangeOfString: @"."];
	NSRange exponent = [string rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"eE"]];
	NSUInteger end = exponent.location == NSNotFound ? string.length : exponent.location;
	NSInteger fractional = (dot.location != NSNotFound && end > dot.location + 1)
		? (NSInteger)(end - dot.location - 1) : 0;
	NSInteger power = 0;
	if (exponent.location != NSNotFound && exponent.location + 1 < string.length) {
		power = [string substringFromIndex: exponent.location + 1].integerValue;
	}
	NSInteger scale = fractional - power;
	return scale > 0 ? (NSUInteger)scale : 0;
}

static int MADQLDecimalCollation(void *context, int leftLength, const void *leftBytes,
								 int rightLength, const void *rightBytes) {
	(void)context;
	NSString *left = [[NSString alloc] initWithBytes: leftBytes length: (NSUInteger)leftLength encoding: NSUTF8StringEncoding];
	NSString *right = [[NSString alloc] initWithBytes: rightBytes length: (NSUInteger)rightLength encoding: NSUTF8StringEncoding];
	NSDecimalNumber *leftNumber = left.length > 0 && MADQLDecimalPrecisionIsSupported(left)
		? [NSDecimalNumber decimalNumberWithString: left locale: @{ NSLocaleDecimalSeparator: @"." }] : nil;
	NSDecimalNumber *rightNumber = right.length > 0 && MADQLDecimalPrecisionIsSupported(right)
		? [NSDecimalNumber decimalNumberWithString: right locale: @{ NSLocaleDecimalSeparator: @"." }] : nil;
	if (leftNumber != nil && rightNumber != nil &&
		![leftNumber isEqual: [NSDecimalNumber notANumber]] &&
		![rightNumber isEqual: [NSDecimalNumber notANumber]]) {
		return (int)[leftNumber compare: rightNumber];
	}
	NSComparisonResult fallback = [left ?: @"" compare: right ?: @""];
	return (int)fallback;
}

/// Exact decimals are carried as text, so SQLite's default comparison would
/// order "10" before "9".  A numeric output gets this collation in ORDER BY.
static NSString *MADQLOrderedExpression(NSString *expression, MADQueryValueKind kind) {
	return kind == MADQueryValueKindNumber ? [expression stringByAppendingString: @" COLLATE mad_decimal"] : expression;
}

/// The kind the aggregate expression produces, which can differ from its input:
/// SUM over a text column still evaluates to an exact decimal here, and every
/// AVG does.  ORDER BY must use this kind, not the source column's.
static MADQueryValueKind MADQLAggregateOutputKind(MADQLAggregateFunction function,
												  MADQueryValueKind inputKind) {
	switch (function) {
		case MADQLAggregateFunctionCount:
			return MADQueryValueKindInteger;
		case MADQLAggregateFunctionSum:
			return inputKind == MADQueryValueKindInteger ? MADQueryValueKindInteger : MADQueryValueKindNumber;
		case MADQLAggregateFunctionMin:
		case MADQLAggregateFunctionMax:
			return inputKind == MADQueryValueKindNumber ? MADQueryValueKindNumber : inputKind;
		case MADQLAggregateFunctionAverage:
			return MADQueryValueKindNumber;
		case MADQLAggregateFunctionNone:
			return inputKind;
	}
	return inputKind;
}

static NSString *MADQLDecimalString(NSDecimalNumber *number, NSUInteger scale) {
	if (number == nil) return nil;
	NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
	formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
	formatter.numberStyle = NSNumberFormatterDecimalStyle;
	formatter.usesGroupingSeparator = NO;
	formatter.minimumFractionDigits = scale;
	formatter.maximumFractionDigits = scale;
	NSString *string = [formatter stringFromNumber: number];
	return string.length > 0 ? string : number.stringValue;
}

static void MADQLDecimalSumStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = MADQLDecimalFromValue(values[0]);
	if (value == nil) {
		MADQLDecimalFail(state, @"A SUM input is not a representable exact decimal.");
		return;
	}
	NSDecimalNumber *sum = state[@"sum"];
	NSDecimalNumber *next = value;
	@try {
		if (sum != nil) next = [sum decimalNumberByAdding: value withBehavior: MADQLDecimalHandler()];
	} @catch (NSException *exception) {
		MADQLDecimalFail(state, @"The decimal SUM is not exactly representable in the supported exact decimal range.");
		return;
	}
	if (!MADQLDecimalValueIsUsable(next)) {
		MADQLDecimalFail(state, @"The decimal SUM overflowed the supported exact decimal range.");
		return;
	}
	state[@"sum"] = next;
	const unsigned char *raw = sqlite3_value_text(values[0]);
	if (raw != NULL) {
		NSString *string = [NSString stringWithUTF8String: (const char *)raw];
		NSUInteger scale = MADQLDecimalScaleForString(string);
		if (scale > [state[@"scale"] unsignedIntegerValue]) state[@"scale"] = @(scale);
	}
}

static void MADQLDecimalSumFinal(sqlite3_context *context) {
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSMutableDictionary *state = (__bridge_transfer NSMutableDictionary *)(*slot);
	*slot = NULL;
	NSString *failure = state[@"error"];
	if (failure.length > 0) {
		sqlite3_result_error(context, failure.UTF8String, -1);
		return;
	}
	NSDecimalNumber *sum = state[@"sum"];
	if (sum == nil) sqlite3_result_null(context);
	else {
		NSString *text = MADQLDecimalString(sum, [state[@"scale"] unsignedIntegerValue]) ?: sum.stringValue;
		sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
	}
}

static void MADQLDecimalMinStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = MADQLDecimalFromValue(values[0]);
	if (value == nil) {
		MADQLDecimalFail(state, @"A MIN/MAX input is not a representable exact decimal.");
		return;
	}
	NSDecimalNumber *current = state[@"value"];
	if (current == nil || [value compare: current] == NSOrderedAscending) {
		state[@"value"] = value;
		const unsigned char *raw = sqlite3_value_text(values[0]);
		if (raw != NULL) state[@"text"] = [NSString stringWithUTF8String: (const char *)raw] ?: value.stringValue;
	}
}

static void MADQLDecimalMaxStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = MADQLDecimalFromValue(values[0]);
	if (value == nil) {
		MADQLDecimalFail(state, @"A MIN/MAX input is not a representable exact decimal.");
		return;
	}
	NSDecimalNumber *current = state[@"value"];
	if (current == nil || [value compare: current] == NSOrderedDescending) {
		state[@"value"] = value;
		const unsigned char *raw = sqlite3_value_text(values[0]);
		if (raw != NULL) state[@"text"] = [NSString stringWithUTF8String: (const char *)raw] ?: value.stringValue;
	}
}

static void MADQLDecimalValueFinal(sqlite3_context *context) {
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSMutableDictionary *state = (__bridge_transfer NSMutableDictionary *)(*slot);
	*slot = NULL;
	NSString *failure = state[@"error"];
	if (failure.length > 0) {
		sqlite3_result_error(context, failure.UTF8String, -1);
		return;
	}
	NSDecimalNumber *value = state[@"value"];
	if (value == nil) sqlite3_result_null(context);
	else {
		NSString *text = state[@"text"] ?: value.stringValue;
		sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
	}
}

static void MADQLDecimalAverageStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = MADQLDecimalFromValue(values[0]);
	if (value == nil) {
		MADQLDecimalFail(state, @"An AVG input is not a representable exact decimal.");
		return;
	}
	NSDecimalNumber *sum = state[@"sum"];
	NSDecimalNumber *next = value;
	@try {
		if (sum != nil) next = [sum decimalNumberByAdding: value withBehavior: MADQLDecimalHandler()];
	} @catch (NSException *exception) {
		MADQLDecimalFail(state, @"The decimal AVG sum is not exactly representable in the supported exact decimal range.");
		return;
	}
	if (!MADQLDecimalValueIsUsable(next)) {
		MADQLDecimalFail(state, @"The decimal AVG sum overflowed the supported exact decimal range.");
		return;
	}
	state[@"sum"] = next;
	state[@"count"] = @([state[@"count"] unsignedLongLongValue] + 1);
}

/// AVG is documented as six decimal places.  NSDecimalNumber drops trailing
/// zeros from -stringValue, so pad the rounded result back out to the stated
/// scale rather than reporting "3" for "3.000000".
static NSString *MADQLDecimalSixPlaceString(NSDecimalNumber *number) {
	NSString *text = number.stringValue;
	if (text.length == 0) return text;
	if ([text rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"eE"]].location != NSNotFound) {
		NSNumberFormatter *formatter = [[NSNumberFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.numberStyle = NSNumberFormatterDecimalStyle;
		formatter.usesGroupingSeparator = NO;
		formatter.minimumFractionDigits = 6;
		formatter.maximumFractionDigits = 6;
		NSString *formatted = [formatter stringFromNumber: number];
		return formatted.length > 0 ? formatted : text;
	}
	NSRange dot = [text rangeOfString: @"."];
	NSUInteger decimals = dot.location == NSNotFound ? 0 : text.length - dot.location - 1;
	if (decimals >= 6) return text;
	NSMutableString *padded = [text mutableCopy];
	if (dot.location == NSNotFound) [padded appendString: @"."];
	for (NSUInteger i = decimals; i < 6; i++) [padded appendString: @"0"];
	return padded;
}

static void MADQLDecimalAverageFinal(sqlite3_context *context) {
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSMutableDictionary *state = (__bridge_transfer NSMutableDictionary *)(*slot);
	*slot = NULL;
	NSString *failure = state[@"error"];
	if (failure.length > 0) {
		sqlite3_result_error(context, failure.UTF8String, -1);
		return;
	}
	NSDecimalNumber *sum = state[@"sum"];
	unsigned long long count = [state[@"count"] unsignedLongLongValue];
	if (sum == nil || count == 0) {
		sqlite3_result_null(context);
		return;
	}
	NSDecimalNumberHandler *handler =
		[NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode: NSRoundPlain
															   scale: 6
													raiseOnExactness: NO
													 raiseOnOverflow: YES
													raiseOnUnderflow: YES
													raiseOnDivideByZero: YES];
	NSDecimalNumber *average = nil;
	@try {
		average = [sum decimalNumberByDividingBy: [NSDecimalNumber decimalNumberWithString: @(count).stringValue]
									   withBehavior: handler];
	} @catch (NSException *exception) {
		sqlite3_result_error(context, "The decimal AVG could not be represented.", -1);
		return;
	}
	if (!MADQLDecimalValueIsUsable(average)) {
		sqlite3_result_error(context, "The decimal AVG could not be represented.", -1);
		return;
	}
	sqlite3_result_text(context, MADQLDecimalSixPlaceString(average).UTF8String, -1, SQLITE_TRANSIENT);
}

#pragma mark - Executor

@interface MADQLSourceSession : NSObject
@property (nonatomic, strong) MADQLSourceDescriptor *source;
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong, nullable) id connection;
@end

@implementation MADQLSourceSession
@end

/// A generated SQL statement plus the projection names it returns, in order.
@interface MADQLSourceSQL : NSObject
@property (nonatomic, copy) NSString *sql;
@property (nonatomic, copy) NSArray<NSString *> *aliases;
@end

@implementation MADQLSourceSQL
@end

@interface MADQLExecutor ()
@property (nonatomic, strong) MADQLProgram *program;
@property (nonatomic, strong) NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings;
@property (nonatomic, strong) id<MADQLSourceConnectionProvider> provider;
@property (nonatomic, strong) MADQLExecutionOptions *options;
@end

@implementation MADQLExecutor {
	NSMutableDictionary<NSString *, MADQLSourceSession *> *_sessions;
	NSMutableDictionary<NSString *, MADQLQuery *> *_queriesBySymbol;
	NSMutableDictionary<NSString *, NSArray<MADQueryColumn *> *> *_columnsByQuery;
	NSMutableDictionary<NSString *, NSMutableArray<NSArray *> *> *_rowsByQuery;
	NSMutableDictionary<NSString *, NSString *> *_localTableByQuery;
	NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *_localKindsByTable;

	sqlite3 *_sqlite;
	NSString *_temporaryDirectory;
	NSString *_temporaryDatabasePath;
	NSUInteger _sourceRowCount;
	unsigned long long _receivedBytes;
	unsigned long long _temporaryBytes;
	NSTimeInterval _deadline;
	NSUInteger _localTableCounter;
	BOOL _cancelled;
}

- (instancetype)initWithProgram:(MADQLProgram *)program
					   bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
					   provider:(id<MADQLSourceConnectionProvider>)provider
						options:(MADQLExecutionOptions *)options {
	if (self = [super init]) {
		_program = program;
		_bindings = bindings ?: @{};
		_provider = provider;
		_options = options ?: [[MADQLExecutionOptions alloc] init];
		_sessions = [NSMutableDictionary dictionary];
		_queriesBySymbol = [NSMutableDictionary dictionary];
		_columnsByQuery = [NSMutableDictionary dictionary];
		_rowsByQuery = [NSMutableDictionary dictionary];
		_localTableByQuery = [NSMutableDictionary dictionary];
		_localKindsByTable = [NSMutableDictionary dictionary];
		for (MADQLQuery *query in program.queries) _queriesBySymbol[query.symbol] = query;
	}
	return self;
}

- (MADQLCheckedProgram *)checkWithCatalog:(id<MADQLSourceCatalog>)catalog {
	return [MADQLChecker checkProgram: self.program bindings: self.bindings catalog: catalog];
}

#pragma mark - Plan

- (MADQLPlan *)planWithCatalog:(id<MADQLSourceCatalog>)catalog error:(NSError **)error {
	MADQLCheckedProgram *checked = [self checkWithCatalog: catalog];
	if (!checked.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(checked.diagnostics, @"check");
		return nil;
	}

	MADQLPlan *plan = [[MADQLPlan alloc] init];
	NSMutableArray<MADQLPlanStage *> *stages = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSString *> *drivers = [NSMutableDictionary dictionary];

	for (MADQLQuery *query in checked.orderedQueries) {
		MADQLPlanStage *stage = [[MADQLPlanStage alloc] init];
		stage.querySymbol = query.symbol;
		stage.columns = checked.columnsByQuery[query.symbol] ?: @[];
		NSMutableArray<NSString *> *outputKeys = [NSMutableArray array];
		for (MADQueryColumn *column in stage.columns) [outputKeys addObject: column.key];
		stage.outputKeys = outputKeys;

		if (query.isComposing) {
			stage.kind = query.hasAggregates ? MADQLPlanStageKindLocalAggregate : MADQLPlanStageKindLocalJoin;
			NSMutableArray<NSString *> *reads = [NSMutableArray array];
			for (MADQLInput *input in query.inputs) [reads addObject: input.name];
			stage.reads = reads;
			NSMutableArray<NSString *> *operations = [NSMutableArray array];
			if (query.joins.count > 0) [operations addObject: @"join"];
			if (query.predicates.count > 0) [operations addObject: @"predicate"];
			if (query.groupBy.count > 0) [operations addObject: @"group"];
			if (query.orderings.count > 0) [operations addObject: @"order"];
			stage.localOperations = operations;
		} else {
			MADQLSourceDescriptor *descriptor = self.bindings[query.sourceSymbol];
			stage.kind = MADQLPlanStageKindSourceRead;
			stage.sourceName = query.sourceSymbol;
			stage.driverToken = descriptor.driverToken;
			drivers[query.sourceSymbol] = descriptor.driverToken ?: @"unknown";
			NSMutableArray<NSString *> *reads = [NSMutableArray array];
			for (MADQLInput *input in query.inputs) [reads addObject: input.name];
			stage.reads = reads;
			NSString *sql = [self planSourceSQLForQuery: query descriptor: descriptor];
			stage.sql = sql;
			if (query.hasAggregates) {
				MADQLPlanStage *local = [[MADQLPlanStage alloc] init];
				local.kind = MADQLPlanStageKindLocalAggregate;
				local.querySymbol = query.symbol;
				local.reads = @[ query.symbol ];
				local.outputKeys = outputKeys;
				local.columns = stage.columns;
				local.localOperations = @[ @"aggregate", @"group", @"order" ];
				[stages addObject: stage];
				stage = local;
			}
		}
		[stages addObject: stage];
	}

	MADQLPlanStage *root = [[MADQLPlanStage alloc] init];
	root.kind = MADQLPlanStageKindReturn;
	root.querySymbol = self.program.rootSymbol;
	root.reads = @[ self.program.rootSymbol ];
	NSArray<MADQueryColumn *> *rootColumns = checked.columnsByQuery[self.program.rootSymbol] ?: @[];
	root.outputKeys = [rootColumns valueForKey: @"key"] ?: @[];
	root.columns = rootColumns;
	[stages addObject: root];

	plan.stages = stages;
	plan.warnings = checked.warnings;
	plan.checksPerformed = checked.catalogChecked ? @[ @"grammar", @"symbols", @"references", @"outputs", @"bindings", @"catalog" ]
												  : @[ @"grammar", @"symbols", @"references", @"outputs", @"bindings" ];
	plan.checksPending = checked.catalogChecked ? @[] : @[ @"physical-field", @"field-types" ];
	plan.sourceDrivers = drivers;
	return plan;
}

/// A human-reference SQL form for the plan.  It uses the same dialect hooks as
/// execution when a driver instance can be built without connecting.
- (NSString *)planSourceSQLForQuery:(MADQLQuery *)query descriptor:(MADQLSourceDescriptor *)descriptor {
	MADDatabaseConnection *connection = nil;
	if ([self.provider respondsToSelector: @selector(connectionForSource:error:)]) {
		connection = [self.provider connectionForSource: descriptor error: NULL];
	}
	MADDatabase *database = connection ? [MADDatabase newDatabaseWithConnection: connection] : nil;
	if (database == nil) return nil;
	if (query.hasAggregates) {
		// Aggregates run locally: the source read projects every referenced field
		// and the plan must show that statement, not a raw projection of the
		// aggregate expression.
		NSArray<NSString *> *references = [self referencedFieldsForQuery: query];
		return [self sourceReadSQLForReferences: references query: query database: database connection: nil].sql;
	}
	return [self sourceSQLForQuery: query database: database includeOrdering: YES connection: nil];
}

#pragma mark - Execution entry

- (MADQueryResult *)executeWithError:(NSError **)error {
	MADQLCheckedProgram *checked = [self checkWithCatalog: nil];
	if (!checked.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(checked.diagnostics, @"check");
		return nil;
	}

	_cancelled = NO;
	_deadline = self.options.timeout > 0 ? [NSDate timeIntervalSinceReferenceDate] + self.options.timeout : 0;
	NSError *localError = nil;
	MADQueryResult *result = nil;

	@try {
		if (![self openLocalDatabaseWithError: &localError]) {
			if (error) *error = localError;
			return nil;
		}

		for (MADQLQuery *query in checked.orderedQueries) {
			if ([self operationWasCancelled]) {
				localError = [self cancellationError];
				break;
			}
			if (![self executeQuery: query error: &localError]) break;
		}

		if (localError == nil) {
			NSArray<MADQueryColumn *> *rootColumns = _columnsByQuery[self.program.rootSymbol];
			MADQueryResult *rootTable = [[MADQueryResult alloc] initWithColumns: rootColumns
																		   rows: _rowsByQuery[self.program.rootSymbol] ?: @[]
																	   rowCount: (_rowsByQuery[self.program.rootSymbol] ?: @[]).count
																	  truncated: NO];
			result = [self pageResult: rootTable];
		}
	} @finally {
		[self closeSessions];
		[self closeLocalDatabase];
	}

	if (result == nil && error) *error = localError ?: MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
																	  @"The MADQL execution did not complete.",
																	  @"execute", nil, nil);
	return result;
}

- (BOOL)operationWasCancelled {
	if (self.options.cancelled) return YES;
	if (_deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > _deadline) return YES;
	return NO;
}

- (NSError *)cancellationError {
	BOOL timedOut = _deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > _deadline && !self.options.cancelled;
	return MADQLErrorMake(timedOut ? MADQLErrorTimeout : MADQLErrorCancelled,
						  timedOut ? @"E_TIMEOUT" : @"E_CANCELLED",
						  timedOut ? @"The operation exceeded its time limit." : @"The operation was cancelled.",
						  @"execute", nil, nil);
}

#pragma mark - Local database

- (BOOL)openLocalDatabaseWithError:(NSError **)error {
	_temporaryDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [NSString stringWithFormat: @"mad-run-%@", NSUUID.UUID.UUIDString]];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *createError = nil;
	if (![fileManager createDirectoryAtPath: _temporaryDirectory
				withIntermediateDirectories: YES
								 attributes: @{ NSFilePosixPermissions: @(0700) }
									  error: &createError]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   [NSString stringWithFormat: @"Could not create a temporary workspace: %@",
											createError.localizedDescription ?: @"unknown error"],
										   @"execute", nil, nil);
		return NO;
	}
	_temporaryDatabasePath = [_temporaryDirectory stringByAppendingPathComponent: @"rows.sqlite3"];
	int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
	if (sqlite3_open_v2(_temporaryDatabasePath.UTF8String, &_sqlite, flags, NULL) != SQLITE_OK) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   @"Could not open the local workspace.",
										   @"execute", nil, nil);
		return NO;
	}
	sqlite3_exec(_sqlite, "PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA temp_store=FILE;", NULL, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_sum", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalSumStep, MADQLDecimalSumFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_min", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalMinStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_max", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalMaxStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_avg", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalAverageStep, MADQLDecimalAverageFinal);
	sqlite3_create_collation(_sqlite, "mad_decimal", SQLITE_UTF8, NULL, MADQLDecimalCollation);
	[fileManager setAttributes: @{ NSFilePosixPermissions: @(0600) }
				  ofItemAtPath: _temporaryDatabasePath error: NULL];
	return YES;
}

- (void)closeLocalDatabase {
	if (_sqlite != NULL) {
		sqlite3_close_v2(_sqlite);
		_sqlite = NULL;
	}
	if (_temporaryDirectory.length > 0) {
		[[NSFileManager defaultManager] removeItemAtPath: _temporaryDirectory error: NULL];
		_temporaryDirectory = nil;
		_temporaryDatabasePath = nil;
	}
}

#pragma mark - Sessions

- (nullable MADQLSourceSession *)sessionForSource:(MADQLSourceDescriptor *)descriptor
											error:(NSError **)error {
	MADQLSourceSession *session = _sessions[descriptor.logicalName];
	if (session != nil) return session;

	MADDatabaseConnection *connection = [self.provider connectionForSource: descriptor error: error];
	if (connection == nil) {
		if (error && *error == nil) {
			*error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
									[NSString stringWithFormat: @"The source '%@' could not be opened.", descriptor.logicalName],
									@"connect", descriptor.logicalName, nil);
		}
		return nil;
	}

	MADCredential *credential = nil;
	if (descriptor.requiresCredentials) {
		credential = [self.provider credentialForSource: descriptor error: error];
		if (credential == nil) {
			if (error && *error == nil) {
				*error = MADQLErrorMake(MADQLErrorCredential, @"E_CREDENTIAL",
										[NSString stringWithFormat: @"The source '%@' needs credentials and none were supplied.",
										 descriptor.logicalName],
										@"credential", descriptor.logicalName, nil);
			}
			return nil;
		}
	}

	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   [NSString stringWithFormat: @"This build has no %@ driver.", descriptor.driverToken],
										   @"connect", descriptor.logicalName, nil);
		return nil;
	}

	NSError *connectError = nil;
	id dbconn = [database connectWithConnection: connection credentals: credential connectionError: &connectError];
	if (dbconn == nil) {
		if (error) *error = MADQLErrorWithConnectionFailure(connectError, descriptor.logicalName);
		return nil;
	}

	session = [[MADQLSourceSession alloc] init];
	session.source = descriptor;
	session.database = database;
	session.connection = dbconn;
	// SQL Server's -executeSQL: closes the process it was given; the connection
	// cannot be reused or closed a second time.  Every TDS read gets its own.
	if (![descriptor.driverToken isEqualToString: @"sqlserver"]) {
		_sessions[descriptor.logicalName] = session;
	}
	return session;
}

- (void)closeSessions {
	for (MADQLSourceSession *session in _sessions.allValues) {
		if ([session.source.driverToken isEqualToString: @"sqlserver"]) continue;
		if ([session.database respondsToSelector: @selector(closeConnection:)]) {
			[session.database closeConnection: session.connection];
		}
	}
	[_sessions removeAllObjects];
}

#pragma mark - Query execution

- (BOOL)executeQuery:(MADQLQuery *)query error:(NSError **)error {
	if (query.isComposing) {
		return [self executeComposingQuery: query error: error];
	}
	if (query.hasAggregates) {
		return [self executeAggregateLeafQuery: query error: error];
	}
	return [self executePlainLeafQuery: query error: error];
}

- (MADQLSourceDescriptor *)descriptorForLeafQuery:(MADQLQuery *)query error:(NSError **)error {
	MADQLSourceDescriptor *descriptor = self.bindings[query.sourceSymbol];
	if (descriptor == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   [NSString stringWithFormat: @"The source '%@' has no binding.", query.sourceSymbol],
										   @"bind", query.sourceSymbol, query.symbol);
		return nil;
	}
	return descriptor;
}

- (BOOL)rejectUnsupportedJoinsForQuery:(MADQLQuery *)query
							  database:(MADDatabase *)database
								 error:(NSError **)error {
	if (database.databaseConnection.databaseType != MADDatabaseTypeMySQL) return YES;
	for (MADQLJoin *join in query.joins) {
		if (join.kind != MADQLJoinKindFull) continue;
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"MySQL has no FULL JOIN; use LEFT JOIN or a composing query.",
										   @"execute", nil, query.symbol);
		return NO;
	}
	return YES;
}

- (BOOL)executePlainLeafQuery:(MADQLQuery *)query error:(NSError **)error {
	MADQLSourceDescriptor *descriptor = [self descriptorForLeafQuery: query error: error];
	if (descriptor == nil) return NO;
	MADQLSourceSession *session = [self sessionForSource: descriptor error: error];
	if (session == nil) return NO;
	if (![self rejectUnsupportedJoinsForQuery: query database: session.database error: error]) return NO;

	NSString *sql = [self sourceSQLForQuery: query database: session.database includeOrdering: YES
								 connection: session.connection];
	MADDataTableVirtual *table = [[MADDataTableVirtual alloc] initWithNumberOfColumns: query.outputs.count];
	NSMutableArray<NSString *> *fieldKeys = [NSMutableArray array];
	for (NSUInteger i = 0; i < query.outputs.count; i++) [fieldKeys addObject: [NSString stringWithFormat: @"o%lu", (unsigned long)i]];

	NSError *executeError = nil;
	BOOL ok = [session.database executeSQL: sql
								 fieldKeys: fieldKeys
							  onConnection: session.connection
						   intoResultTable: table
								 withError: &executeError];
	if (!ok) {
		if (error) *error = MADQLSourceQueryError(executeError, session.source.logicalName, query.symbol);
		return NO;
	}

	if (table.numberOfRows > self.options.maximumRows) {
		if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
										   [NSString stringWithFormat: @"The source '%@' returned more than %lu rows.",
											session.source.logicalName, (unsigned long)self.options.maximumRows],
										   @"execute", session.source.logicalName, query.symbol);
		return NO;
	}

	// Column kinds come from the driver's declared result columns.
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray array];
	NSUInteger index = 0;
	for (NSString *key in table.columnKeys) {
		MADDataColumn *dataColumn = table.columns[key];
		MADQueryValueKind kind = MADQLKindForColumnType(dataColumn.type);
		MADQLOutput *output = query.outputs[index];
		int16_t scale = (kind == MADQueryValueKindNumber) ? dataColumn.dataPercision : 0;
		[columns addObject: [[MADQueryColumn alloc] initWithKey: output.key name: output.key kind: kind scale: scale]];
		index++;
	}
	if (columns.count != query.outputs.count) {
		// A driver that names its result columns differently still returns the
		// projection in order; a count mismatch is a broken result, not a guess.
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   [NSString stringWithFormat: @"The source '%@' returned %lu columns for %lu outputs.",
											session.source.logicalName, (unsigned long)columns.count, (unsigned long)query.outputs.count],
										   @"execute", session.source.logicalName, query.symbol);
		return NO;
	}

	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: table.numberOfRows];
	for (NSUInteger r = 0; r < table.numberOfRows; r++) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
			return NO;
		}
		NSDictionary *row = [table objectAtRow: r];
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			NSString *key = table.columnKeys[c];
			id raw = row[key];
			NSString *normalizationFailure = nil;
			id value = MADQLNormalizedValue(raw, column.kind, column.scale, &normalizationFailure);
			if (value == nil) {
				if (error) *error = MADQLErrorMake(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												   [NSString stringWithFormat:
													@"The source '%@' returned %@ for the integer output '%@'.",
													session.source.logicalName,
													normalizationFailure ?: @"an unrepresentable value",
													column.name],
												   @"execute", session.source.logicalName, query.symbol);
				return NO;
			}
			[values addObject: value];
			_receivedBytes += MADQLApproximateBytesForValue(value);
			if (self.options.maximumBytes > 0 && _receivedBytes > self.options.maximumBytes) {
				if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
												   @"The result exceeded the received-byte ceiling.",
												   @"execute", session.source.logicalName, query.symbol);
				return NO;
			}
		}
		[rows addObject: values];
	}
	_sourceRowCount += rows.count;
	if (_sourceRowCount > self.options.maximumRows) {
		if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
										   @"The sources returned more rows than the configured ceiling.",
										   @"execute", nil, query.symbol);
		return NO;
	}

	columns = [MADQLInferredColumns(columns, rows) mutableCopy];
	_columnsByQuery[query.symbol] = columns;
	_rowsByQuery[query.symbol] = rows;
	if (![self materializeRows: rows columns: columns forQuery: query error: error]) return NO;
	return YES;
}

- (BOOL)executeAggregateLeafQuery:(MADQLQuery *)query error:(NSError **)error {
	MADQLSourceDescriptor *descriptor = [self descriptorForLeafQuery: query error: error];
	if (descriptor == nil) return NO;
	MADQLSourceSession *session = [self sessionForSource: descriptor error: error];
	if (session == nil) return NO;
	if (![self rejectUnsupportedJoinsForQuery: query database: session.database error: error]) return NO;

	// Read every referenced field once, then aggregate locally so the exact
	// decimal rules are the same for every source.
	NSArray<NSString *> *references = [self referencedFieldsForQuery: query];
	for (NSString *reference in references) {
		if ([reference componentsSeparatedByString: @"."].count != 2) {
			if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											   @"An aggregate query cannot reference a quoted field name that contains a dot.",
											   @"execute", nil, query.symbol);
			return NO;
		}
	}
	MADQLSourceSQL *read = [self sourceReadSQLForReferences: references
													  query: query
												   database: session.database
												 connection: session.connection];
	MADDataTableVirtual *table = [[MADDataTableVirtual alloc] initWithNumberOfColumns: read.aliases.count];
	NSError *executeError = nil;
	if (![session.database executeSQL: read.sql
							fieldKeys: read.aliases
						 onConnection: session.connection
					  intoResultTable: table
							withError: &executeError]) {
		if (error) *error = MADQLSourceQueryError(executeError, session.source.logicalName, query.symbol);
		return NO;
	}
	if (table.numberOfRows > self.options.maximumRows) {
		if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
										   [NSString stringWithFormat: @"The source '%@' returned more than %lu rows.",
											session.source.logicalName, (unsigned long)self.options.maximumRows],
										   @"execute", session.source.logicalName, query.symbol);
		return NO;
	}

	NSMutableArray<MADQueryColumn *> *readColumns = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSNumber *> *kinds = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSString *> *referenceToSQL = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < read.aliases.count; i++) {
		MADDataColumn *dataColumn = table.columns[table.columnKeys[i]];
		MADQueryValueKind kind = MADQLKindForColumnType(dataColumn.type);
		int16_t scale = (kind == MADQueryValueKindNumber) ? dataColumn.dataPercision : 0;
		[readColumns addObject: [[MADQueryColumn alloc] initWithKey: read.aliases[i]
															  name: read.aliases[i]
															  kind: kind
															 scale: scale]];
		kinds[read.aliases[i]] = @(kind);
	}
	for (NSUInteger i = 0; i < references.count; i++) {
		referenceToSQL[references[i]] = read.aliases[i];
	}
	NSString *tableName = [self nextLocalTableName];
	if (![self createLocalTable: tableName columns: readColumns error: error]) return NO;

	NSMutableArray<NSArray *> *readRows = [NSMutableArray arrayWithCapacity: table.numberOfRows];
	for (NSUInteger r = 0; r < table.numberOfRows; r++) {
		if ([self operationWasCancelled]) { if (error) *error = [self cancellationError]; return NO; }
		NSDictionary *row = [table objectAtRow: r];
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: readColumns.count];
		for (NSUInteger c = 0; c < readColumns.count; c++) {
			NSString *key = table.columnKeys[c];
			MADQueryColumn *column = readColumns[c];
			NSString *normalizationFailure = nil;
			id value = MADQLNormalizedValue(row[key], column.kind, column.scale, &normalizationFailure);
			if (value == nil) {
				if (error) *error = MADQLErrorMake(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												   [NSString stringWithFormat:
													@"The source '%@' returned %@ for the integer output '%@'.",
													session.source.logicalName,
													normalizationFailure ?: @"an unrepresentable value",
													read.aliases[c]],
												   @"execute", session.source.logicalName, query.symbol);
				return NO;
			}
			[values addObject: value];
			_receivedBytes += MADQLApproximateBytesForValue(value);
		}
		if (self.options.maximumBytes > 0 && _receivedBytes > self.options.maximumBytes) {
			if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
											   @"The sources returned more bytes than the configured ceiling.",
											   @"execute", session.source.logicalName, query.symbol);
			return NO;
		}
		[readRows addObject: values];
	}
	_sourceRowCount += readRows.count;
	if (_sourceRowCount > self.options.maximumRows) {
		if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
										   @"The sources returned more rows than the configured ceiling.",
										   @"execute", session.source.logicalName, query.symbol);
		return NO;
	}
	NSArray<MADQueryColumn *> *inferredRead = MADQLInferredColumns(readColumns, readRows);
	for (NSUInteger i = 0; i < inferredRead.count; i++) {
		kinds[read.aliases[i]] = @([inferredRead[i] kind]);
	}
	for (NSUInteger i = 0; i < references.count && i < inferredRead.count; i++) {
		kinds[references[i]] = @([inferredRead[i] kind]);
	}
	if (![self insertRows: readRows intoTable: tableName columns: inferredRead error: error]) return NO;

	MADQLSourceSQL *sql = [self localAggregateSQLForQuery: query
												tableName: tableName
											referenceToSQL: referenceToSQL
													kinds: kinds];
	return [self executeLocalSQL: sql query: query kinds: kinds error: error];
}

- (BOOL)validateLocalKindsForQuery:(MADQLQuery *)query
					  kindsByAlias:(NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *)kindsByAlias
							 error:(NSError **)error {
	BOOL (^isNumeric)(MADQueryValueKind) = ^BOOL(MADQueryValueKind kind) {
		return kind == MADQueryValueKindInteger || kind == MADQueryValueKindBoolean;
	};
	BOOL (^isTextual)(MADQueryValueKind) = ^BOOL(MADQueryValueKind kind) {
		return kind == MADQueryValueKindText || kind == MADQueryValueKindDate ||
			   kind == MADQueryValueKindTime || kind == MADQueryValueKindTimestamp;
	};
	BOOL (^compare)(NSString *, NSString *, NSString *, NSString *) =
		^BOOL(NSString *leftAlias, NSString *leftField, NSString *rightAlias, NSString *rightField) {
		NSNumber *leftNumber = kindsByAlias[leftAlias][leftField];
		NSNumber *rightNumber = kindsByAlias[rightAlias][rightField];
		if (leftNumber == nil || rightNumber == nil) return YES;
		MADQueryValueKind left = leftNumber.integerValue;
		MADQueryValueKind right = rightNumber.integerValue;
		if (left == MADQueryValueKindUnknown || right == MADQueryValueKindUnknown) return YES;
		if (left == MADQueryValueKindNumber || right == MADQueryValueKindNumber ||
			left == MADQueryValueKindBinary || right == MADQueryValueKindBinary) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_TYPE",
											   @"A local join or predicate cannot compare an exact decimal or binary value without loss.",
											   @"execute", nil, query.symbol);
			return NO;
		}
		if ((isNumeric(left) && isNumeric(right)) || (isTextual(left) && isTextual(right))) return YES;
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_TYPE",
										   @"The two operands have incompatible types for a local comparison.",
										   @"execute", nil, query.symbol);
		return NO;
	};

	if (!query.isComposing) return YES;
	for (MADQLJoin *join in query.joins) {
		if (!compare(join.leftAlias, join.leftField, join.rightAlias, join.rightField)) return NO;
	}
	for (MADQLPredicate *predicate in query.predicates) {
		if (predicate.rightAlias == nil) continue;
		if (!compare(predicate.leftAlias, predicate.leftField, predicate.rightAlias, predicate.rightField)) return NO;
	}
	return YES;
}

- (BOOL)executeComposingQuery:(MADQLQuery *)query error:(NSError **)error {
	NSMutableDictionary<NSString *, NSString *> *tableByAlias = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *kindsByAlias = [NSMutableDictionary dictionary];
	for (MADQLInput *input in query.inputs) {
		NSString *tableName = _localTableByQuery[input.name];
		if (tableName.length == 0) {
			if (error) *error = MADQLErrorMake(MADQLErrorReference, @"E_REFERENCE",
											   [NSString stringWithFormat: @"The query '%@' has no materialized input '%@'.",
												input.name, query.symbol],
											   @"plan", nil, query.symbol);
			return NO;
		}
		tableByAlias[input.alias] = tableName;
		NSArray<MADQueryColumn *> *columns = _columnsByQuery[input.name] ?: @[];
		NSMutableDictionary<NSString *, NSNumber *> *kinds = [NSMutableDictionary dictionary];
		for (MADQueryColumn *column in columns) kinds[column.key] = @(column.kind);
		kindsByAlias[input.alias] = kinds;
	}

	if (![self validateLocalKindsForQuery: query kindsByAlias: kindsByAlias error: error]) return NO;

	MADQLSourceSQL *local = [self localComposingSQLForQuery: query
											  tableByAlias: tableByAlias
											  kindsByAlias: kindsByAlias];
	NSMutableDictionary<NSString *, NSNumber *> *kinds = [NSMutableDictionary dictionary];
	for (NSString *alias in kindsByAlias) {
		for (NSString *key in kindsByAlias[alias]) {
			kinds[key] = kindsByAlias[alias][key];
			kinds[[NSString stringWithFormat: @"%@.%@", alias, key]] = kindsByAlias[alias][key];
		}
	}
	return [self executeLocalSQL: local query: query kinds: kinds error: error];
}

#pragma mark - Local SQL execution

- (BOOL)executeLocalSQL:(MADQLSourceSQL *)statement
				  query:(MADQLQuery *)query
				  kinds:(NSDictionary<NSString *, NSNumber *> *)kinds
				  error:(NSError **)error {
	sqlite3_stmt *statementHandle = NULL;
	if (sqlite3_prepare_v2(_sqlite, statement.sql.UTF8String, -1, &statementHandle, NULL) != SQLITE_OK) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   [NSString stringWithFormat: @"The local query for '%@' failed to prepare: %s",
											query.symbol, sqlite3_errmsg(_sqlite)],
										   @"execute", nil, query.symbol);
		return NO;
	}

	NSArray<MADQueryColumn *> *columns = [self outputColumnsForQuery: query kinds: kinds];
	NSMutableArray<NSArray *> *rows = [NSMutableArray array];
	BOOL success = YES;
	int stepResult = SQLITE_ROW;

	while ((stepResult = sqlite3_step(statementHandle)) == SQLITE_ROW) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
			success = NO;
			break;
		}
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			id value = [self valueFromStatement: statementHandle column: (int)c kind: column.kind];
			[values addObject: value];
			_temporaryBytes += MADQLApproximateBytesForValue(value);
			if (self.options.maximumTemporaryBytes > 0 && _temporaryBytes > self.options.maximumTemporaryBytes) {
				if (error) *error = MADQLErrorMake(MADQLErrorLimit, @"E_LIMIT",
												   @"The result exceeded the temporary-storage ceiling.",
												   @"execute", nil, query.symbol);
				success = NO;
				break;
			}
		}
		if (!success) break;
		[rows addObject: values];
	}
	if (success && stepResult != SQLITE_DONE) {
		NSString *message = [NSString stringWithUTF8String: sqlite3_errmsg(_sqlite)] ?: @"";
		BOOL decimal = [message rangeOfString: @"decimal" options: NSCaseInsensitiveSearch].location != NSNotFound;
		BOOL integerOverflow = [message rangeOfString: @"integer overflow" options: NSCaseInsensitiveSearch].location != NSNotFound;
		BOOL unrepresentable = decimal || integerOverflow;
		if (error) *error = MADQLErrorMake(unrepresentable ? MADQLErrorUnrepresentable : MADQLErrorInternal,
										   unrepresentable ? @"E_UNREPRESENTABLE" : @"E_INTERNAL",
										   [NSString stringWithFormat: @"The local query for '%@' failed: %@",
											query.symbol, message],
										   @"execute", nil, query.symbol);
		success = NO;
	}
	sqlite3_finalize(statementHandle);
	if (!success) return NO;

	columns = MADQLInferredColumns(columns, rows);
	_columnsByQuery[query.symbol] = columns;
	_rowsByQuery[query.symbol] = rows;
	if (![self materializeRows: rows columns: columns forQuery: query error: error]) return NO;
	return YES;
}

- (id)valueFromStatement:(sqlite3_stmt *)statement column:(int)column kind:(MADQueryValueKind)kind {
	switch (sqlite3_column_type(statement, column)) {
		case SQLITE_NULL: return [NSNull null];
		case SQLITE_INTEGER:
			if (kind == MADQueryValueKindBoolean) return @(sqlite3_column_int(statement, column) != 0);
			if (kind == MADQueryValueKindNumber) {
				return [NSString stringWithFormat: @"%lld", sqlite3_column_int64(statement, column)];
			}
			return @(sqlite3_column_int64(statement, column));
		case SQLITE_FLOAT:
			return [NSString stringWithFormat: @"%.17g", sqlite3_column_double(statement, column)];
		case SQLITE_TEXT: {
			const unsigned char *text = sqlite3_column_text(statement, column);
			NSString *string = text ? [NSString stringWithUTF8String: (const char *)text] : @"";
			return string ?: @"";
		}
		case SQLITE_BLOB: {
			const void *bytes = sqlite3_column_blob(statement, column);
			int length = sqlite3_column_bytes(statement, column);
			return bytes ? [NSData dataWithBytes: bytes length: (NSUInteger)length] : [NSData data];
		}
	}
	return [NSNull null];
}

- (NSArray<MADQueryColumn *> *)outputColumnsForQuery:(MADQLQuery *)query
											   kinds:(NSDictionary<NSString *, NSNumber *> *)kinds {
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray array];
	for (MADQLOutput *output in query.outputs) {
		MADQueryValueKind kind = MADQueryValueKindUnknown;
		MADQueryValueKind inputKind = kinds[[NSString stringWithFormat: @"%@.%@", output.inputAlias, output.fieldName]].integerValue;
		if (output.aggregate == MADQLAggregateFunctionCount) kind = MADQueryValueKindInteger;
		else if (output.aggregate == MADQLAggregateFunctionSum) {
			kind = inputKind == MADQueryValueKindInteger ? MADQueryValueKindInteger : MADQueryValueKindNumber;
		} else if (output.aggregate == MADQLAggregateFunctionAverage) {
			kind = MADQueryValueKindNumber;
		} else if (output.aggregate == MADQLAggregateFunctionMin ||
				 output.aggregate == MADQLAggregateFunctionMax) {
			kind = inputKind;
		} else {
			kind = inputKind;
		}
		if (kind == MADQueryValueKindUnknown) {
			// A child result's own column kind is authoritative for composing.
			if (query.isComposing) {
				for (MADQLInput *input in query.inputs) {
					if (![input.alias isEqualToString: output.inputAlias]) continue;
					for (MADQueryColumn *column in _columnsByQuery[input.name] ?: @[]) {
						if ([column.key isEqualToString: output.fieldName]) kind = column.kind;
					}
				}
			}
		}
		[columns addObject: [[MADQueryColumn alloc] initWithKey: output.key name: output.key kind: kind]];
	}
	return columns;
}

#pragma mark - Local table storage

- (NSString *)nextLocalTableName {
	_localTableCounter++;
	return [NSString stringWithFormat: @"l%lu", (unsigned long)_localTableCounter];
}

- (BOOL)createLocalTable:(NSString *)tableName
				 columns:(NSArray<MADQueryColumn *> *)columns
				   error:(NSError **)error {
	NSMutableArray<NSString *> *definitions = [NSMutableArray array];
	for (MADQueryColumn *column in columns) {
		NSString *affinity = @"TEXT";
		switch (column.kind) {
			case MADQueryValueKindInteger:
			case MADQueryValueKindBoolean:	affinity = @"INTEGER"; break;
			case MADQueryValueKindBinary:	affinity = @"BLOB"; break;
			default:						affinity = @"TEXT"; break;
		}
		[definitions addObject: [NSString stringWithFormat: @"%@ %@",
								 MADQLSQLiteIdentifier(column.key), affinity]];
	}
	NSString *sql = [NSString stringWithFormat: @"CREATE TABLE %@ (%@);",
					 MADQLSQLiteIdentifier(tableName), [definitions componentsJoinedByString: @", "]];
	char *message = NULL;
	if (sqlite3_exec(_sqlite, sql.UTF8String, NULL, NULL, &message) != SQLITE_OK) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   [NSString stringWithFormat: @"Could not create the local table: %s",
											message ?: "unknown error"],
										   @"execute", nil, nil);
		sqlite3_free(message);
		return NO;
	}
	return YES;
}

- (BOOL)insertRows:(NSArray<NSArray *> *)rows
		  intoTable:(NSString *)tableName
			columns:(NSArray<MADQueryColumn *> *)columns
			  error:(NSError **)error {
	if (rows.count == 0) return YES;
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	NSMutableArray<NSString *> *placeholders = [NSMutableArray array];
	for (MADQueryColumn *column in columns) {
		[keys addObject: MADQLSQLiteIdentifier(column.key)];
		[placeholders addObject: @"?"];
	}
	NSString *sql = [NSString stringWithFormat: @"INSERT INTO %@ (%@) VALUES (%@);",
					 MADQLSQLiteIdentifier(tableName),
					 [keys componentsJoinedByString: @", "],
					 [placeholders componentsJoinedByString: @", "]];
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(_sqlite, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   @"Could not prepare the local insert.", @"execute", nil, nil);
		return NO;
	}
	sqlite3_exec(_sqlite, "BEGIN;", NULL, NULL, NULL);
	BOOL success = YES;
	for (NSArray *row in rows) {
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			id value = c < row.count ? row[c] : [NSNull null];
			int index = (int)(c + 1);
			if (value == nil || [value isKindOfClass: [NSNull class]]) {
				sqlite3_bind_null(statement, index);
				continue;
			}
			switch (column.kind) {
				case MADQueryValueKindInteger:
					sqlite3_bind_int64(statement, index, [value longLongValue]);
					break;
				case MADQueryValueKindBoolean:
					sqlite3_bind_int(statement, index, [value boolValue] ? 1 : 0);
					break;
				case MADQueryValueKindBinary: {
					NSData *data = [value isKindOfClass: [NSData class]] ? value : [NSData data];
					sqlite3_bind_blob(statement, index, data.bytes, (int)data.length, SQLITE_TRANSIENT);
				} break;
				default: {
					NSString *text = [value isKindOfClass: [NSString class]] ? value : [value description];
					sqlite3_bind_text(statement, index, text.UTF8String, -1, SQLITE_TRANSIENT);
				} break;
			}
		}
		if (sqlite3_step(statement) != SQLITE_DONE) {
			if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
											   [NSString stringWithFormat: @"Could not store a local row: %s",
												sqlite3_errmsg(_sqlite)],
											   @"execute", nil, nil);
			success = NO;
			break;
		}
		sqlite3_reset(statement);
	}
	sqlite3_finalize(statement);
	if (success) sqlite3_exec(_sqlite, "COMMIT;", NULL, NULL, NULL);
	else sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
	return success;
}

- (BOOL)materializeRows:(NSArray<NSArray *> *)rows
				columns:(NSArray<MADQueryColumn *> *)columns
			   forQuery:(MADQLQuery *)query
				  error:(NSError **)error {
	NSString *tableName = [self nextLocalTableName];
	if (![self createLocalTable: tableName columns: columns error: error]) return NO;
	if (![self insertRows: rows intoTable: tableName columns: columns error: error]) return NO;
	_localTableByQuery[query.symbol] = tableName;
	return YES;
}

#pragma mark - SQL generation

/// Every distinct `alias.field` the query references.
- (NSArray<NSString *> *)referencedFieldsForQuery:(MADQLQuery *)query {
	NSMutableArray<NSString *> *references = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	void (^add)(NSString *, NSString *) = ^(NSString *alias, NSString *field) {
		if (alias.length == 0 || field.length == 0) return;
		NSString *reference = [NSString stringWithFormat: @"%@.%@", alias, field];
		if ([seen containsObject: reference]) return;
		[seen addObject: reference];
		[references addObject: reference];
	};
	for (MADQLOutput *output in query.outputs) add(output.inputAlias, output.fieldName);
	for (MADQLJoin *join in query.joins) {
		add(join.leftAlias, join.leftField);
		add(join.rightAlias, join.rightField);
	}
	for (MADQLPredicate *predicate in query.predicates) {
		add(predicate.leftAlias, predicate.leftField);
		if (predicate.rightAlias != nil) add(predicate.rightAlias, predicate.rightField);
	}
	for (NSString *entry in query.groupBy) {
		NSArray<NSString *> *parts = [entry componentsSeparatedByString: @"."];
		if (parts.count == 2) add(parts[0], parts[1]);
	}
	for (MADQLOrdering *ordering in query.orderings) add(ordering.inputAlias, ordering.fieldName);
	return references;
}

- (NSDictionary<NSString *, MADQLInput *> *)inputsByAliasForQuery:(MADQLQuery *)query {
	NSMutableDictionary *inputs = [NSMutableDictionary dictionary];
	for (MADQLInput *input in query.inputs) inputs[input.alias] = input;
	return inputs;
}

- (NSString *)sourceSQLForQuery:(MADQLQuery *)query
					   database:(MADDatabase *)database
			   includeOrdering:(BOOL)includeOrdering
					 connection:(id)connection {
	NSMutableDictionary<NSString *, NSString *> *sqlAliasByAlias = [NSMutableDictionary dictionary];
	NSUInteger index = 0;
	for (MADQLInput *input in query.inputs) {
		sqlAliasByAlias[input.alias] = [NSString stringWithFormat: @"t%lu", (unsigned long)index];
		index++;
	}

	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	index = 0;
	for (MADQLOutput *output in query.outputs) {
		NSString *sqlAlias = sqlAliasByAlias[output.inputAlias];
		NSString *field = [database newSafeFieldIdentifier: output.fieldName];
		[projections addObject: [NSString stringWithFormat: @"%@.%@ AS %@",
								 sqlAlias, field, [database newSafeIdentifier:
												   [NSString stringWithFormat: @"o%lu", (unsigned long)index]]]];
		index++;
	}

	MADQLInput *first = query.inputs.firstObject;
	NSMutableString *from = [NSMutableString string];
	[from appendFormat: @"%@ AS %@", [database newSafeIdentifier: first.name], sqlAliasByAlias[first.alias]];
	for (MADQLJoin *join in query.joins) {
		NSString *left = [NSString stringWithFormat: @"%@.%@",
						  sqlAliasByAlias[join.leftAlias], [database newSafeFieldIdentifier: join.leftField]];
		NSString *right = [NSString stringWithFormat: @"%@.%@",
						   sqlAliasByAlias[join.rightAlias], [database newSafeFieldIdentifier: join.rightField]];
		[from appendFormat: @"\n%@ %@ AS %@ ON %@ = %@",
			MADQLStringForJoinSQL(join.kind),
			[database newSafeIdentifier: join.input.name],
			sqlAliasByAlias[join.input.alias], left, right];
	}

	NSString *where = [self predicateSQLForQuery: query
								   sqlAliasByAlias: sqlAliasByAlias
										  database: database
										connection: connection];
	NSString *order = @"";
	if (includeOrdering && query.orderings.count > 0 && !query.hasAggregates) {
		NSMutableArray<NSString *> *terms = [NSMutableArray array];
		for (MADQLOrdering *ordering in query.orderings) {
			NSString *alias = sqlAliasByAlias[ordering.inputAlias];
			NSString *field = [database newSafeFieldIdentifier: ordering.fieldName];
			[terms addObject: [NSString stringWithFormat: @"%@.%@ %@", alias, field,
							   ordering.ascending ? @"ASC" : @"DESC"]];
		}
		order = [NSString stringWithFormat: @"\nORDER BY %@", [terms componentsJoinedByString: @", "]];
	}

	NSString *selectPart = [database selectPart];
	NSString *limit = @"";
	if (self.options.maximumRows > 0) {
		NSUInteger cap = self.options.maximumRows + 1;
		if (database.databaseConnection.databaseType == MADDatabaseTypeTDS) {
			selectPart = [database selectPartWithLimitedResults: cap];
		} else {
			NSString *clause = [database sqlLimitClause: cap];
			if (clause.length > 0) limit = clause;
		}
	}

	return [NSString stringWithFormat: @"%@ %@\nFROM\n%@%@%@%@;",
			selectPart,
			[projections componentsJoinedByString: @",\n"],
			from, where, order, limit];
}

- (MADQLSourceSQL *)sourceReadSQLForReferences:(NSArray<NSString *> *)references
										 query:(MADQLQuery *)query
									  database:(MADDatabase *)database
									connection:(id)connection {
	NSDictionary<NSString *, MADQLInput *> *inputs = [self inputsByAliasForQuery: query];
	NSMutableDictionary<NSString *, NSString *> *sqlAliasByAlias = [NSMutableDictionary dictionary];
	NSUInteger index = 0;
	for (MADQLInput *input in query.inputs) {
		sqlAliasByAlias[input.alias] = [NSString stringWithFormat: @"t%lu", (unsigned long)index];
		index++;
	}
	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	NSMutableArray<NSString *> *aliases = [NSMutableArray array];
	for (NSString *reference in references) {
		NSArray<NSString *> *parts = [reference componentsSeparatedByString: @"."];
		if (parts.count != 2) continue;
		NSString *alias = sqlAliasByAlias[parts[0]];
		NSString *field = [database newSafeFieldIdentifier: parts[1]];
		NSString *name = [NSString stringWithFormat: @"f%lu", (unsigned long)aliases.count];
		[projections addObject: [NSString stringWithFormat: @"%@.%@ AS %@",
								 alias, field, [database newSafeIdentifier: name]]];
		[aliases addObject: name];
	}
	if (projections.count == 0) {
		// COUNT(*) alone references no field.  A constant projection keeps one
		// source row per output row without inventing a column to aggregate.
		[projections addObject: @"1 AS \"f0\""];
		[aliases addObject: @"f0"];
	}

	MADQLInput *first = query.inputs.firstObject;
	NSMutableString *from = [NSMutableString string];
	[from appendFormat: @"%@ AS %@", [database newSafeIdentifier: first.name], sqlAliasByAlias[first.alias]];
	for (MADQLJoin *join in query.joins) {
		NSString *left = [NSString stringWithFormat: @"%@.%@",
						  sqlAliasByAlias[join.leftAlias], [database newSafeFieldIdentifier: join.leftField]];
		NSString *right = [NSString stringWithFormat: @"%@.%@",
						   sqlAliasByAlias[join.rightAlias], [database newSafeFieldIdentifier: join.rightField]];
		[from appendFormat: @"\n%@ %@ AS %@ ON %@ = %@",
			MADQLStringForJoinSQL(join.kind),
			[database newSafeIdentifier: join.input.name],
			sqlAliasByAlias[join.input.alias], left, right];
	}
	NSString *where = [self predicateSQLForQuery: query sqlAliasByAlias: sqlAliasByAlias
										  database: database connection: connection];
	NSString *limit = @"";
	NSString *selectPart = [database selectPart];
	if (self.options.maximumRows > 0) {
		NSUInteger cap = self.options.maximumRows + 1;
		if (database.databaseConnection.databaseType == MADDatabaseTypeTDS) {
			selectPart = [database selectPartWithLimitedResults: cap];
		} else {
			NSString *clause = [database sqlLimitClause: cap];
			if (clause.length > 0) limit = clause;
		}
	}
	MADQLSourceSQL *result = [[MADQLSourceSQL alloc] init];
	result.sql = [NSString stringWithFormat: @"%@ %@\nFROM\n%@%@%@;",
				  selectPart, [projections componentsJoinedByString: @",\n"], from, where, limit];
	result.aliases = aliases;
	return result;
}

- (NSString *)predicateSQLForQuery:(MADQLQuery *)query
				   sqlAliasByAlias:(NSDictionary<NSString *, NSString *> *)sqlAliasByAlias
						  database:(MADDatabase *)database
						connection:(id)connection {
	if (query.predicates.count == 0) return @"";
	NSMutableArray<NSString *> *terms = [NSMutableArray array];
	for (MADQLPredicate *predicate in query.predicates) {
		NSString *left = [NSString stringWithFormat: @"%@.%@",
						  sqlAliasByAlias[predicate.leftAlias], [database newSafeFieldIdentifier: predicate.leftField]];
		NSString *right = nil;
		if (predicate.rightAlias != nil) {
			right = [NSString stringWithFormat: @"%@.%@",
					 sqlAliasByAlias[predicate.rightAlias], [database newSafeFieldIdentifier: predicate.rightField]];
		} else {
			right = [database newSafeLiteral: predicate.literalValue ?: @""
								onConnection: connection];
		}
		[terms addObject: [NSString stringWithFormat: @"(%@ %@ %@)",
						   left, MADQLStringForOperatorSQL(predicate.predicateOperator), right]];
	}
	return [NSString stringWithFormat: @"\nWHERE\n%@", [terms componentsJoinedByString: @" AND "]];
}

#pragma mark - Local SQL builders

- (MADQLSourceSQL *)localAggregateSQLForQuery:(MADQLQuery *)query
									tableName:(NSString *)tableName
								referenceToSQL:(NSDictionary<NSString *, NSString *> *)referenceToSQL
										kinds:(NSDictionary<NSString *, NSNumber *> *)kinds {
	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	NSUInteger index = 0;
	for (MADQLOutput *output in query.outputs) {
		NSString *expression = nil;
		NSString *reference = [NSString stringWithFormat: @"%@.%@", output.inputAlias, output.fieldName];
		NSString *column = referenceToSQL[reference];
		NSString *sqlColumn = [NSString stringWithFormat: @"%@.%@",
							   MADQLSQLiteIdentifier(@"i0"), MADQLSQLiteIdentifier(column ?: output.fieldName)];
		switch (output.aggregate) {
			case MADQLAggregateFunctionNone:
				expression = sqlColumn;
				break;
			case MADQLAggregateFunctionCount:
				expression = output.aggregateStar ? @"COUNT(*)" :
					[NSString stringWithFormat: @"COUNT(%@)", sqlColumn];
				break;
			case MADQLAggregateFunctionSum: {
				MADQueryValueKind kind = kinds[reference].integerValue;
				expression = kind == MADQueryValueKindInteger ?
					[NSString stringWithFormat: @"SUM(%@)", sqlColumn] :
					[NSString stringWithFormat: @"mad_decimal_sum(%@)", sqlColumn];
			} break;
			case MADQLAggregateFunctionMin: {
				MADQueryValueKind kind = kinds[reference].integerValue;
				expression = kind == MADQueryValueKindNumber ?
					[NSString stringWithFormat: @"mad_decimal_min(%@)", sqlColumn] :
					[NSString stringWithFormat: @"MIN(%@)", sqlColumn];
			} break;
			case MADQLAggregateFunctionMax: {
				MADQueryValueKind kind = kinds[reference].integerValue;
				expression = kind == MADQueryValueKindNumber ?
					[NSString stringWithFormat: @"mad_decimal_max(%@)", sqlColumn] :
					[NSString stringWithFormat: @"MAX(%@)", sqlColumn];
			} break;
			case MADQLAggregateFunctionAverage:
				expression = [NSString stringWithFormat: @"mad_decimal_avg(%@)", sqlColumn];
				break;
		}
		[projections addObject: [NSString stringWithFormat: @"%@ AS %@", expression,
								 MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)index])]];
		index++;
	}

	NSString *from = [NSString stringWithFormat: @"%@ AS %@",
					  MADQLSQLiteIdentifier(tableName), MADQLSQLiteIdentifier(@"i0")];

	NSMutableArray<NSString *> *groups = [NSMutableArray array];
	for (NSString *entry in query.groupBy) {
		NSArray<NSString *> *parts = [entry componentsSeparatedByString: @"."];
		if (parts.count != 2) continue;
		NSString *column = referenceToSQL[entry] ?: parts[1];
		[groups addObject: [NSString stringWithFormat: @"%@.%@",
							MADQLSQLiteIdentifier(@"i0"), MADQLSQLiteIdentifier(column)]];
	}

	NSMutableArray<NSString *> *orders = [NSMutableArray array];
	for (MADQLOrdering *ordering in query.orderings) {
		NSString *expression = nil;
		MADQueryValueKind kind = MADQueryValueKindUnknown;
		NSUInteger outputIndex = 0;
		for (MADQLOutput *output in query.outputs) {
			if (output.aggregate != MADQLAggregateFunctionNone &&
				[output.inputAlias isEqualToString: ordering.inputAlias] &&
				[output.fieldName isEqualToString: ordering.fieldName]) {
				// Order by the aggregate result, never by an arbitrary row's raw
				// operand (SQLite accepts a bare column there with arbitrary choice).
				expression = MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)outputIndex]);
				NSString *reference = [NSString stringWithFormat: @"%@.%@", output.inputAlias, output.fieldName];
				kind = MADQLAggregateOutputKind(output.aggregate, kinds[reference].integerValue);
				break;
			}
			outputIndex++;
		}
		if (expression == nil) {
			NSString *reference = [NSString stringWithFormat: @"%@.%@", ordering.inputAlias, ordering.fieldName];
			NSString *column = referenceToSQL[reference] ?: ordering.fieldName;
			expression = [NSString stringWithFormat: @"%@.%@",
						  MADQLSQLiteIdentifier(@"i0"), MADQLSQLiteIdentifier(column)];
			kind = kinds[reference].integerValue;
		}
		[orders addObject: [NSString stringWithFormat: @"%@ %@", MADQLOrderedExpression(expression, kind),
							ordering.ascending ? @"ASC" : @"DESC"]];
	}

	NSMutableString *sql = [NSMutableString string];
	[sql appendFormat: @"SELECT %@\nFROM %@", [projections componentsJoinedByString: @",\n"], from];
	if (groups.count > 0) [sql appendFormat: @"\nGROUP BY %@", [groups componentsJoinedByString: @", "]];
	if (orders.count > 0) [sql appendFormat: @"\nORDER BY %@", [orders componentsJoinedByString: @", "]];
	[sql appendString: @";"];

	MADQLSourceSQL *holder = [[MADQLSourceSQL alloc] init];
	holder.sql = sql;
	holder.aliases = @[];
	return holder;
}

- (MADQLSourceSQL *)localComposingSQLForQuery:(MADQLQuery *)query
								  tableByAlias:(NSDictionary<NSString *, NSString *> *)tableByAlias
								  kindsByAlias:(NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *)kindsByAlias {
	NSMutableDictionary<NSString *, NSString *> *sqlAliasByAlias = [NSMutableDictionary dictionary];
	NSUInteger index = 0;
	for (MADQLInput *input in query.inputs) {
		sqlAliasByAlias[input.alias] = [NSString stringWithFormat: @"i%lu", (unsigned long)index];
		index++;
	}

	NSString *(^expressionFor)(NSString *, NSString *) = ^NSString *(NSString *alias, NSString *field) {
		NSString *sqlAlias = sqlAliasByAlias[alias];
		return [NSString stringWithFormat: @"%@.%@",
				MADQLSQLiteIdentifier(sqlAlias), MADQLSQLiteIdentifier(field)];
	};

	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	index = 0;
	for (MADQLOutput *output in query.outputs) {
		NSString *column = expressionFor(output.inputAlias, output.fieldName);
		NSString *expression = column;
		MADQueryValueKind kind = kindsByAlias[output.inputAlias][output.fieldName].integerValue;
		switch (output.aggregate) {
			case MADQLAggregateFunctionNone:
				break;
			case MADQLAggregateFunctionCount:
				expression = output.aggregateStar ? @"COUNT(*)" : [NSString stringWithFormat: @"COUNT(%@)", column];
				break;
			case MADQLAggregateFunctionSum:
				expression = kind == MADQueryValueKindInteger ?
					[NSString stringWithFormat: @"SUM(%@)", column] :
					[NSString stringWithFormat: @"mad_decimal_sum(%@)", column];
				break;
			case MADQLAggregateFunctionMin:
				expression = kind == MADQueryValueKindNumber ?
					[NSString stringWithFormat: @"mad_decimal_min(%@)", column] :
					[NSString stringWithFormat: @"MIN(%@)", column];
				break;
			case MADQLAggregateFunctionMax:
				expression = kind == MADQueryValueKindNumber ?
					[NSString stringWithFormat: @"mad_decimal_max(%@)", column] :
					[NSString stringWithFormat: @"MAX(%@)", column];
				break;
			case MADQLAggregateFunctionAverage:
				expression = [NSString stringWithFormat: @"mad_decimal_avg(%@)", column];
				break;
		}
		[projections addObject: [NSString stringWithFormat: @"%@ AS %@", expression,
								 MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)index])]];
		index++;
	}

	MADQLInput *first = query.inputs.firstObject;
	NSMutableString *from = [NSMutableString string];
	[from appendFormat: @"%@ AS %@",
		MADQLSQLiteIdentifier(tableByAlias[first.alias]),
		MADQLSQLiteIdentifier(sqlAliasByAlias[first.alias])];
	for (MADQLJoin *join in query.joins) {
		[from appendFormat: @"\n%@ %@ AS %@ ON %@ = %@",
			MADQLStringForJoinSQL(join.kind),
			MADQLSQLiteIdentifier(tableByAlias[join.input.alias]),
			MADQLSQLiteIdentifier(sqlAliasByAlias[join.input.alias]),
			expressionFor(join.leftAlias, join.leftField),
			expressionFor(join.rightAlias, join.rightField)];
	}

	NSString *where = @"";
	if (query.predicates.count > 0) {
		NSMutableArray<NSString *> *terms = [NSMutableArray array];
		for (MADQLPredicate *predicate in query.predicates) {
			NSString *left = expressionFor(predicate.leftAlias, predicate.leftField);
			NSString *right = predicate.rightAlias != nil ?
				expressionFor(predicate.rightAlias, predicate.rightField) :
				MADQLSQLiteLiteral(predicate.literalValue ?: @"");
			[terms addObject: [NSString stringWithFormat: @"(%@ %@ %@)",
							   left, MADQLStringForOperatorSQL(predicate.predicateOperator), right]];
		}
		where = [NSString stringWithFormat: @"\nWHERE %@", [terms componentsJoinedByString: @" AND "]];
	}

	NSMutableArray<NSString *> *groups = [NSMutableArray array];
	for (NSString *entry in query.groupBy) {
		NSArray<NSString *> *parts = [entry componentsSeparatedByString: @"."];
		if (parts.count == 2) [groups addObject: expressionFor(parts[0], parts[1])];
	}
	NSMutableArray<NSString *> *orders = [NSMutableArray array];
	for (MADQLOrdering *ordering in query.orderings) {
		NSString *expression = nil;
		MADQueryValueKind kind = MADQueryValueKindUnknown;
		NSUInteger outputIndex = 0;
		for (MADQLOutput *output in query.outputs) {
			if (output.aggregate != MADQLAggregateFunctionNone &&
				[output.inputAlias isEqualToString: ordering.inputAlias] &&
				[output.fieldName isEqualToString: ordering.fieldName]) {
				expression = MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)outputIndex]);
				kind = MADQLAggregateOutputKind(output.aggregate,
												kindsByAlias[output.inputAlias][output.fieldName].integerValue);
				break;
			}
			outputIndex++;
		}
		if (expression == nil) {
			expression = expressionFor(ordering.inputAlias, ordering.fieldName);
			kind = kindsByAlias[ordering.inputAlias][ordering.fieldName].integerValue;
		}
		[orders addObject: [NSString stringWithFormat: @"%@ %@", MADQLOrderedExpression(expression, kind),
							ordering.ascending ? @"ASC" : @"DESC"]];
	}

	NSMutableString *sql = [NSMutableString string];
	[sql appendFormat: @"SELECT %@\nFROM %@", [projections componentsJoinedByString: @",\n"], from];
	[sql appendString: where];
	if (groups.count > 0) [sql appendFormat: @"\nGROUP BY %@", [groups componentsJoinedByString: @", "]];
	if (orders.count > 0) [sql appendFormat: @"\nORDER BY %@", [orders componentsJoinedByString: @", "]];
	[sql appendString: @";"];

	MADQLSourceSQL *holder = [[MADQLSourceSQL alloc] init];
	holder.sql = sql;
	holder.aliases = @[];
	return holder;
}

#pragma mark - Paging

- (MADQueryResult *)pageResult:(MADQueryResult *)result {
	NSArray<MADQueryColumn *> *columns = result.columns;
	NSMutableArray<NSNumber *> *selectedIndexes = [NSMutableArray array];
	if (self.options.selectedColumnKeys.count > 0) {
		for (NSString *key in self.options.selectedColumnKeys) {
			NSUInteger index = [result indexOfColumnWithKey: key];
			if (index != NSNotFound) [selectedIndexes addObject: @(index)];
		}
	} else {
		for (NSUInteger i = 0; i < columns.count; i++) [selectedIndexes addObject: @(i)];
	}

	NSMutableArray<MADQueryColumn *> *selectedColumns = [NSMutableArray array];
	for (NSNumber *number in selectedIndexes) [selectedColumns addObject: columns[number.unsignedIntegerValue]];

	NSUInteger offset = self.options.pageOffset;
	NSUInteger limit = self.options.pageLimit;
	NSUInteger total = result.rows.count;
	if (offset > total) offset = total;
	NSUInteger end = total;
	if (limit > 0) end = MIN(total, offset + limit);
	NSMutableArray<NSArray *> *page = [NSMutableArray array];
	for (NSUInteger r = offset; r < end; r++) {
		NSArray *row = result.rows[r];
		NSMutableArray *selected = [NSMutableArray arrayWithCapacity: selectedIndexes.count];
		for (NSNumber *number in selectedIndexes) {
			NSUInteger index = number.unsignedIntegerValue;
			[selected addObject: index < row.count ? row[index] : [NSNull null]];
		}
		[page addObject: selected];
	}

	MADQueryResult *paged = [[MADQueryResult alloc] initWithColumns: selectedColumns
															   rows: page
														   rowCount: total
														  truncated: (offset > 0 || end < total)];
	return paged;
}

@end
