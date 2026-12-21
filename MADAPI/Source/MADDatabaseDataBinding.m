//
//  MADDatabaseDataBinding.m
//  MAD
//
//  Created by Michael Thomason on 4/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDatabaseDataBinding.h"

#import <MADFoundation/MADDataType.h>
#include <math.h>
#include <limits.h>

#import <Foundation/NSNull.h>
#import <Foundation/NSException.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSCalendar.h>
#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSTimeZone.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSValue.h>
#import <string.h>
#import <MADFoundation/madlog.h>
#import <dispatch/dispatch.h>

NSString * const MADDatabaseDataBindingErrorDomain = @"com.everydayapps.mad.databasebinding";
NSString * const MADDatabaseDataBindingFieldIndexErrorKey = @"MADDatabaseDataBindingFieldIndex";
NSString * const MADDatabaseDataBindingColumnNumberErrorKey = @"MADDatabaseDataBindingColumnNumber";
NSString * const MADDatabaseDataBindingDataTypeErrorKey = @"MADDatabaseDataBindingDataType";

static inline MADDataType DataTypeLimited(MADDataType);
static inline MADDataType DataTypeLimited(MADDataType expandedDataType) {
	switch (expandedDataType) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum: {
			return MADDataTypeInteger;
			break;
		}
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeGeometry: {
			return MADDataTypeString;
			break;
		}
		case MADDataTypeImage:
		case MADDataTypeBlob: {
			return MADDataTypeBlob;
			break;
		}
		case MADDataTypeFloat: {
			return MADDataTypeFloat;
			break;
		}
		case MADDataTypeDouble:
		case MADDataTypeNumber: {
			return MADDataTypeDouble;
			break;
		}
		case MADDataTypeDecimal: {
			return MADDataTypeDecimal;
			break;
		}
		case MADDataTypeUnknown:
		default: {
			return MADDataTypeUnknown;
			break;
		}
	}
}

//  The date/time family stores as the epoch number (REAL): the class the report's
//  display path already reads (RptqDocumentElement value formatting).  The
//  family's limited type is String, so the declared type is checked before
//  limiting.
static inline BOOL MADDataTypeIsDateFamily(MADDataType);
static inline BOOL MADDataTypeIsDateFamily(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
			return YES;
		default:
			return NO;
	}
}

//  One log line per (declared type, value class) pair per process: a value
//  outside its column's canonical class is worth hearing about, not once per row.
static void MADBindingLogViolation(MADDataType declaredType, Class valueClass, NSString *resolution) {
	static NSMutableSet *loggedViolations;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		loggedViolations = [[NSMutableSet alloc] init];
	});
	NSString *key = [[NSString alloc] initWithFormat:@"%d:%@", (int)declaredType, NSStringFromClass(valueClass)];
	@synchronized (loggedViolations) {
		if (![loggedViolations containsObject:key]) {
			[loggedViolations addObject:key];
			os_log_error(OS_LOG_DEFAULT, "%s: a %@ value in a %@ column is not the column's canonical class; %@.",
						 __PRETTY_FUNCTION__, NSStringFromClass(valueClass), NSStringFromMADDataType(declaredType), resolution);
		}
	}
}


#pragma mark - Temporal text

static BOOL MADTemporalInteger(NSString *text, NSInteger *value) {
	if (text.length == 0) return NO;
	NSInteger result = 0;
	for (NSUInteger i = 0; i < text.length; i++) {
		unichar c = [text characterAtIndex: i];
		if (c < '0' || c > '9') return NO;
		result = result * 10 + (c - '0');
	}
	if (value) *value = result;
	return YES;
}

/// A date-family text from a driver is a calendar value, not an epoch number.
/// Parse the ISO forms the drivers emit, including fractional seconds and an
/// explicit UTC offset, so a refreshed report does not turn 2026 into 1970.
static NSDate *MADDateFromTemporalString(NSString *text, MADDataType declaredType __unused) {
	NSString *trimmed = [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0) return nil;

	NSString *datePart = nil;
	NSString *timePart = nil;
	NSRange separator = [trimmed rangeOfString: @"T"];
	if (separator.location == NSNotFound) separator = [trimmed rangeOfString: @" "];
	if (separator.location != NSNotFound) {
		datePart = [trimmed substringToIndex: separator.location];
		timePart = [trimmed substringFromIndex: separator.location + 1];
	} else {
		// A clock may carry a negative offset ("14:35:20-05:00"), so a '-' alone
		// does not make the value a date; only the yyyy- prefix does.
		NSUInteger digits = 0;
		while (digits < trimmed.length && [trimmed characterAtIndex: digits] >= '0' &&
			   [trimmed characterAtIndex: digits] <= '9') {
			digits++;
		}
		BOOL dateOnly = digits == 4 && trimmed.length > 5 && [trimmed characterAtIndex: 4] == '-';
		if (dateOnly) {
			datePart = trimmed;
		} else {
			timePart = trimmed;
		}
	}

	NSDateComponents *components = [[NSDateComponents alloc] init];
	if (datePart.length > 0) {
		NSArray<NSString *> *date = [datePart componentsSeparatedByString: @"-"];
		NSInteger year = 0, month = 0, day = 0;
		if (date.count != 3 || !MADTemporalInteger(date[0], &year) ||
			!MADTemporalInteger(date[1], &month) || !MADTemporalInteger(date[2], &day)) return nil;
		components.year = year;
		components.month = month;
		components.day = day;
	} else {
		// A time without a date needs a stable anchor; the calendar day is not
		// part of the value, and display formats read only the clock.
		components.year = 2000;
		components.month = 1;
		components.day = 1;
	}

	NSInteger offsetSeconds = 0;
	BOOL hasOffset = NO;
	if (timePart.length > 0) {
		NSString *clock = timePart;
		NSRange zulu = [clock rangeOfString: @"Z" options: NSBackwardsSearch];
		if (zulu.location != NSNotFound && zulu.location == clock.length - 1) {
			hasOffset = YES;
			clock = [clock substringToIndex: zulu.location];
		} else {
			NSRange plus = [clock rangeOfString: @"+" options: NSBackwardsSearch];
			NSRange minus = [clock rangeOfString: @"-" options: NSBackwardsSearch];
			NSRange sign = plus.location != NSNotFound ? plus : minus;
			if (sign.location != NSNotFound && sign.location > 0) {
				NSString *suffix = [clock substringFromIndex: sign.location + 1];
				suffix = [suffix stringByReplacingOccurrencesOfString: @":" withString: @""];
				NSInteger hours = 0, minutes = 0;
				BOOL valid = suffix.length == 2 && MADTemporalInteger(suffix, &hours);
				if (!valid && suffix.length == 4) {
					valid = MADTemporalInteger([suffix substringToIndex: 2], &hours) &&
							MADTemporalInteger([suffix substringFromIndex: 2], &minutes);
				}
				if (!valid || hours > 23 || minutes > 59) return nil;
				hasOffset = YES;
				offsetSeconds = (hours * 3600 + minutes * 60) * (plus.location != NSNotFound ? 1 : -1);
				clock = [clock substringToIndex: sign.location];
			}
		}

		NSArray<NSString *> *time = [clock componentsSeparatedByString: @":"];
		if (time.count < 2 || time.count > 3) return nil;
		NSInteger hour = 0, minute = 0, second = 0;
		if (!MADTemporalInteger(time[0], &hour) || !MADTemporalInteger(time[1], &minute)) return nil;
		NSInteger nanosecond = 0;
		if (time.count == 3) {
			NSArray<NSString *> *secondParts = [time[2] componentsSeparatedByString: @"."];
			if (!MADTemporalInteger(secondParts[0], &second)) return nil;
			if (secondParts.count == 2) {
				NSString *fraction = secondParts[1];
				NSMutableString *nanos = [fraction mutableCopy];
				while (nanos.length < 9) [nanos appendString: @"0"];
				if (nanos.length > 9) [nanos setString: [nanos substringToIndex: 9]];
				if (!MADTemporalInteger(nanos, &nanosecond)) return nil;
			} else if (secondParts.count > 2) {
				return nil;
			}
		}
		if (hour > 23 || minute > 59 || second > 60) return nil;
		components.hour = hour;
		components.minute = minute;
		components.second = second;
		components.nanosecond = nanosecond;
	}

	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier: NSCalendarIdentifierGregorian];
	// An offsetless timestamp is a wall-clock value.  It is anchored in UTC, not
	// in the host's zone, so the same database row means the same clock time on
	// every machine and two process time zones produce identical output.
	calendar.timeZone = hasOffset ? [NSTimeZone timeZoneForSecondsFromGMT: offsetSeconds]
								  : [NSTimeZone timeZoneWithAbbreviation: @"UTC"];
	return [calendar dateFromComponents: components];
}

//  The canonical cache value for a column: one class per declared type, decided
//  here so the sqlite binder never meets a value outside it (docs/project/registers/BUGS.md,
//  "MADReportFormatter compares untyped values through id").  A value the type
//  can represent is converted or kept; one it cannot is stored NULL with a
//  one-time log -- never silently as another class, and never a crash.
//
//  Decimal is the exception: financial values are never silently dropped.  A
//  malformed, empty or out-of-range Decimal token is a recoverable failure that
//  returns NO with an NSError, so bind/execute/materialization can fail
//  explicitly instead of storing SQL NULL.  Non-finite Decimal tokens (NaN,
//  Infinity) are still preserved verbatim as text so refresh and the cache
//  readers reject them explicitly with E_UNREPRESENTABLE rather than storing
//  NULL or manufacturing a non-finite decimal.

static BOOL MADDecimalTextIsBlank(NSString *text) {
	if (text.length == 0) return YES;
	NSUInteger byteLength = [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
	const char *raw = byteLength > 0 ? text.UTF8String : NULL;
	if (raw == NULL) return NO;
	for (size_t i = 0; i < (size_t)byteLength; i++) {
		char c = raw[i];
		if (c != ' ' && c != '\t' && c != '\n' && c != '\r') return NO;
	}
	return YES;
}

static BOOL MADDecimalTextHasFiniteSyntax(NSString *text) {
	if (text.length == 0) return NO;
	NSUInteger byteLength = [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
	const char *raw = byteLength > 0 ? text.UTF8String : NULL;
	if (raw == NULL) return NO;
	size_t start = 0, end = (size_t)byteLength;
	while (start < end && (raw[start] == ' ' || raw[start] == '\t' || raw[start] == '\n' || raw[start] == '\r')) start++;
	while (end > start && (raw[end - 1] == ' ' || raw[end - 1] == '\t' || raw[end - 1] == '\n' || raw[end - 1] == '\r')) end--;
	if (start == end) return NO;
	size_t i = start;
	if (raw[i] == '+' || raw[i] == '-') i++;
	if (i >= end) return NO;
	BOOL sawDigit = NO;
	while (i < end && raw[i] >= '0' && raw[i] <= '9') { sawDigit = YES; i++; }
	if (i < end && raw[i] == '.') {
		i++;
		while (i < end && raw[i] >= '0' && raw[i] <= '9') { sawDigit = YES; i++; }
	}
	if (!sawDigit) return NO;
	if (i < end && (raw[i] == 'e' || raw[i] == 'E')) {
		i++;
		if (i < end && (raw[i] == '+' || raw[i] == '-')) i++;
		if (i >= end || raw[i] < '0' || raw[i] > '9') return NO;
		while (i < end && raw[i] >= '0' && raw[i] <= '9') i++;
	}
	return i == end;
}

static NSError *MADDecimalBindingError(MADDataType declaredType,
									   NSUInteger fieldIndex,
									   MADDatabaseDataBindingErrorCode code,
									   NSString *reason) {
	NSString *detail = reason.length > 0 ? reason
		: NSLocalizedString(@"The exact decimal result could not be parsed as a finite decimal.", @"Failure reason when a query returns non-finite or unparseable decimal text.");
	return [NSError errorWithDomain:MADDatabaseDataBindingErrorDomain
							   code:code
						   userInfo:@{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The query result is not a representable decimal.", @"Error when an exact decimal query result cannot be represented."),
		NSLocalizedFailureReasonErrorKey: detail,
		MADDatabaseDataBindingFieldIndexErrorKey: @(fieldIndex),
		MADDatabaseDataBindingColumnNumberErrorKey: @(fieldIndex + 1),
		MADDatabaseDataBindingDataTypeErrorKey: @(declaredType),
	}];
}

static NSError *MADDecimalBindingErrorForText(NSString *text, MADDataType declaredType, NSUInteger fieldIndex) {
	unsigned long columnNumber = (unsigned long)(fieldIndex + 1);
	if (text == nil) {
		return MADDecimalBindingError(declaredType, fieldIndex,
									  MADDatabaseDataBindingErrorInvalidDecimal,
									  [NSString stringWithFormat: @"The value in column %lu could not be converted to decimal text.", columnNumber]);
	}
	if (MADDecimalTextIsBlank(text)) {
		return MADDecimalBindingError(declaredType, fieldIndex,
									  MADDatabaseDataBindingErrorEmptyDecimal,
									  [NSString stringWithFormat: @"The value in column %lu is empty text, not an exact decimal.", columnNumber]);
	}
	if (!MADDecimalTextHasFiniteSyntax(text)) {
		return MADDecimalBindingError(declaredType, fieldIndex,
									  MADDatabaseDataBindingErrorInvalidDecimal,
									  [NSString stringWithFormat: @"The value in column %lu is not a well-formed exact decimal.", columnNumber]);
	}
	return MADDecimalBindingError(declaredType, fieldIndex,
								  MADDatabaseDataBindingErrorDecimalOutOfRange,
								  [NSString stringWithFormat: @"The decimal value in column %lu is outside the supported exact range (at most 38 significant digits and 38 fractional digits).", columnNumber]);
}

static NSError *MADBindingValueError(MADDataType declaredType,
									 NSUInteger fieldIndex,
									 MADDatabaseDataBindingErrorCode code,
									 NSString *reason) {
	return [NSError errorWithDomain: MADDatabaseDataBindingErrorDomain
							   code: code
						   userInfo: @{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The query result value is not representable in its column.", @"Error when a result value cannot be represented."),
		NSLocalizedFailureReasonErrorKey: reason ?: @"The value cannot be represented in this column.",
		MADDatabaseDataBindingFieldIndexErrorKey: @(fieldIndex),
		MADDatabaseDataBindingColumnNumberErrorKey: @(fieldIndex + 1),
		MADDatabaseDataBindingDataTypeErrorKey: @(declaredType),
	}];
}

static BOOL MADExactInt64FromCanonicalDecimal(NSString *text, long long *outValue) {
	if (text.length == 0) return NO;
	const char *raw = text.UTF8String;
	if (raw == NULL) return NO;
	const char *cursor = raw;
	BOOL negative = NO;
	if (*cursor == '+' || *cursor == '-') {
		negative = (*cursor == '-');
		cursor++;
	}
	if (*cursor == '\0') return NO;
	unsigned long long magnitude = 0;
	BOOL sawDigit = NO;
	while (*cursor >= '0' && *cursor <= '9') {
		sawDigit = YES;
		unsigned digit = (unsigned)(*cursor - '0');
		if (magnitude > (ULLONG_MAX - digit) / 10ULL) return NO;
		magnitude = magnitude * 10ULL + digit;
		cursor++;
	}
	if (*cursor == '.') {
		cursor++;
		while (*cursor >= '0' && *cursor <= '9') {
			if (*cursor != '0') return NO;
			cursor++;
		}
	}
	if (!sawDigit || *cursor != '\0') return NO;
	unsigned long long limit = negative ? ((unsigned long long)LLONG_MAX + 1ULL) : (unsigned long long)LLONG_MAX;
	if (magnitude > limit) return NO;
	if (negative) {
		if (magnitude == ((unsigned long long)LLONG_MAX + 1ULL)) {
			if (outValue) *outValue = LLONG_MIN;
		} else if (outValue != NULL) {
			*outValue = -(long long)magnitude;
		}
	} else if (outValue != NULL) {
		*outValue = (long long)magnitude;
	}
	return YES;
}

static BOOL MADExactInt64FromNumber(NSNumber *number, long long *outValue) {
	if ([number isKindOfClass: [NSDecimalNumber class]]) {
		NSString *text = number.stringValue;
		if (text == nil || MADDecimalStringIsNonFinite(text)) return NO;
		NSString *canonical = MADDecimalCanonicalString(text);
		return canonical != nil && MADExactInt64FromCanonicalDecimal(canonical, outValue);
	}
	const char *type = number.objCType;
	if (type == NULL) return NO;
	switch (type[0]) {
		case 'c': case 's': case 'i': case 'l': case 'q': {
			if (outValue != NULL) *outValue = number.longLongValue;
			return YES;
		}
		case 'B': {
			long long value = number.longLongValue;
			if (value != 0 && value != 1) return NO;
			if (outValue != NULL) *outValue = value;
			return YES;
		}
		case 'C': case 'S': case 'I': case 'L': case 'Q': {
			unsigned long long value = number.unsignedLongLongValue;
			if (value > (unsigned long long)LLONG_MAX) return NO;
			if (outValue != NULL) *outValue = (long long)value;
			return YES;
		}
		case 'f': case 'd': {
			double value = number.doubleValue;
			if (!isfinite(value) || trunc(value) != value) return NO;
			if (value < -9223372036854775808.0 || value >= 9223372036854775808.0) return NO;
			if (outValue != NULL) *outValue = (long long)value;
			return YES;
		}
		default: {
			NSString *text = number.stringValue;
			if (text == nil || MADDecimalStringIsNonFinite(text)) return NO;
			NSString *canonical = MADDecimalCanonicalString(text);
			return canonical != nil && MADExactInt64FromCanonicalDecimal(canonical, outValue);
		}
	}
}

static BOOL MADTextIsRepresentableUTF8(NSString *text) {
	NSUInteger units = text.length;
	if (units == 0) return YES;
	// Short ASCII text is valid UTF-8 without an encoder pass.
	if (units <= 128) {
		unichar characters[128];
		[text getCharacters:characters range:NSMakeRange(0, units)];
		BOOL ascii = YES;
		for (NSUInteger index = 0; index < units; index++) {
			if (characters[index] >= 0x80) {
				ascii = NO;
				break;
			}
		}
		if (ascii) return YES;
	}
	NSUInteger length = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	if (length == 0 || length > (NSUInteger)INT_MAX) return NO;
	return text.UTF8String != NULL;
}

static BOOL MADCanonicalValueForType(MADResult *value,
									 MADDataType datatype,
									 MADDataType declaredType,
									 NSUInteger fieldIndex,
									 id _Nullable * _Nullable outValue,
									 NSError * _Nullable * _Nullable outError) {
	if (outError != NULL) *outError = nil;
	switch (datatype) {
		case MADDataTypeInteger: {
			if ([value isKindOfClass:[NSNumber class]]) {
				long long integer = 0;
				if (!MADExactInt64FromNumber((NSNumber *)value, &integer)) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableIntegerValue,
						[NSString stringWithFormat: @"The value in column %lu is not an exact signed 64-bit integer.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = @(integer);
				return YES;
			}
			if ([value isKindOfClass:[NSString class]]) {
				MADBindingLogViolation(declaredType, [value class], @"parsing the number");
				NSString *text = (NSString *)value;
				long long integer = 0;
				NSString *canonical = MADDecimalStringIsNonFinite(text) ? nil : MADDecimalCanonicalString(text);
				if (canonical == nil || !MADExactInt64FromCanonicalDecimal(canonical, &integer)) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableIntegerValue,
						[NSString stringWithFormat: @"The text in column %lu is not an exact signed 64-bit integer.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = @(integer);
				return YES;
			}
			break;
		}
		case MADDataTypeDecimal: {
			if ([value isKindOfClass:[NSDecimalNumber class]]) {
				NSString *text = [(NSDecimalNumber *)value stringValue];
				if (text != nil && MADDecimalStringIsNonFinite(text)) {
					if (outValue != NULL) *outValue = [text copy];
					return YES;
				}
				NSString *canonical = text != nil ? MADDecimalCanonicalString(text) : nil;
				if (canonical != nil) {
					if (outValue != NULL) *outValue = canonical;
					return YES;
				}
				if (outError != NULL) *outError = MADDecimalBindingErrorForText(text, declaredType, fieldIndex);
				return NO;
			}
			if ([value isKindOfClass:[NSNumber class]]) {
				NSNumber *number = (NSNumber *)value;
				const char *type = number.objCType;
				BOOL floating = type != NULL && (type[0] == 'f' || type[0] == 'd');
				if (floating && !isfinite(number.doubleValue)) {
					if (outValue != NULL) *outValue = [number.stringValue copy];
					return YES;
				}
				NSString *text = number.stringValue;
				if (text != nil && MADDecimalStringIsNonFinite(text)) {
					if (outValue != NULL) *outValue = [text copy];
					return YES;
				}
				NSString *canonical = text != nil ? MADDecimalCanonicalString(text) : nil;
				if (canonical != nil) {
					if (outValue != NULL) *outValue = canonical;
					return YES;
				}
				if (outError != NULL) *outError = MADDecimalBindingErrorForText(text, declaredType, fieldIndex);
				return NO;
			}
			if ([value isKindOfClass:[NSString class]]) {
				NSString *text = (NSString *)value;
				if (MADDecimalStringIsNonFinite(text)) {
					if (outValue != NULL) *outValue = [text copy];
					return YES;
				}
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil) {
					if (outValue != NULL) *outValue = canonical;
					return YES;
				}
				if (outError != NULL) *outError = MADDecimalBindingErrorForText(text, declaredType, fieldIndex);
				return NO;
			}
			if (outError != NULL) {
				*outError = MADDecimalBindingError(declaredType, fieldIndex,
												   MADDatabaseDataBindingErrorUnrepresentableDecimalValue,
												   [NSString stringWithFormat: @"A %@ value in column %lu cannot be represented as an exact decimal.",
													NSStringFromClass([value class]), (unsigned long)(fieldIndex + 1)]);
			}
			return NO;
		}
		case MADDataTypeFloat:
		case MADDataTypeDouble:
		case MADDataTypeNumber: {
			if ([value isKindOfClass:[NSNumber class]]) {
				double numeric = ((NSNumber *)value).doubleValue;
				BOOL negativeZero = (numeric == 0.0 && signbit(numeric));
				if (!isfinite(numeric) || negativeZero) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableFloatingValue,
						negativeZero
							? NSLocalizedString(@"Negative zero cannot be stored exactly in a SQLite floating-point column.", @"Failure reason when a floating-point column would silently change negative zero.")
							: [NSString stringWithFormat: @"The value in column %lu is not a finite floating-point number.",
								(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = [value copy];
				return YES;
			}
			if ([value isKindOfClass:[NSString class]]) {
				MADBindingLogViolation(declaredType, [value class], @"coercing the number");
				double numeric = ((NSString *)value).doubleValue;
				BOOL negativeZero = (numeric == 0.0 && signbit(numeric));
				if (!isfinite(numeric) || negativeZero) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableFloatingValue,
						negativeZero
							? NSLocalizedString(@"Negative zero cannot be stored exactly in a SQLite floating-point column.", @"Failure reason when a floating-point column would silently change negative zero.")
							: [NSString stringWithFormat: @"The text in column %lu is not a finite floating-point number.",
								(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = [[NSNumber alloc] initWithDouble:numeric];
				return YES;
			}
			break;
		}
		case MADDataTypeString: {
			if (MADDataTypeIsDateFamily(declaredType)) {
				// The date family's canonical class is the epoch number, so a
				// date, its components, or an epoch string all become one.
				if ([value isKindOfClass:[NSNumber class]]) {
					if (outValue != NULL) *outValue = [value copy];
					return YES;
				}
				if ([value isKindOfClass:[NSDate class]]) {
					if (outValue != NULL) *outValue = [[NSNumber alloc] initWithDouble:((NSDate *)value).timeIntervalSince1970];
					return YES;
				}
				if ([value isKindOfClass:[NSDateComponents class]]) {
					NSDate *date = ((NSDateComponents *)value).date != nil ? ((NSDateComponents *)value).date :
					[[NSCalendar currentCalendar] dateFromComponents:(NSDateComponents *)value];
					if (outValue != NULL) *outValue = [[NSNumber alloc] initWithDouble:date.timeIntervalSince1970];
					return YES;
				}
				if ([value isKindOfClass:[NSString class]]) {
					NSDate *parsed = MADDateFromTemporalString((NSString *)value, declaredType);
					if (parsed != nil) {
						if (outValue != NULL) *outValue = [[NSNumber alloc] initWithDouble: parsed.timeIntervalSince1970];
						return YES;
					}
					MADBindingLogViolation(declaredType, [value class], @"parsing the epoch");
					if (outValue != NULL) *outValue = [[NSNumber alloc] initWithDouble:((NSString *)value).doubleValue];
					return YES;
				}
				break;
			}
			if ([value isKindOfClass:[NSString class]]) {
				if (!MADTextIsRepresentableUTF8((NSString *)value)) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableTextValue,
						[NSString stringWithFormat: @"The text in column %lu cannot be represented as UTF-8 text.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = [value copy];
				return YES;
			}
			if ([value isKindOfClass:[NSNumber class]]) {
				MADBindingLogViolation(declaredType, [value class], @"storing its text");
				NSString *text = [[NSString alloc] initWithFormat:@"%@", value];
				if (!MADTextIsRepresentableUTF8(text)) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableTextValue,
						[NSString stringWithFormat: @"The text in column %lu cannot be represented as UTF-8 text.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = text;
				return YES;
			}
			break;
		}
		case MADDataTypeBlob: {
			if ([value isKindOfClass:[NSData class]]) {
				NSUInteger length = ((NSData *)value).length;
				if (length > (NSUInteger)INT_MAX) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableBlobValue,
						[NSString stringWithFormat: @"The blob in column %lu is too large or has no bytes.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				const void *bytes = length > 0 ? ((NSData *)value).bytes : NULL;
				if (length > 0 && bytes == NULL) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableBlobValue,
						[NSString stringWithFormat: @"The blob in column %lu is too large or has no bytes.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				if (outValue != NULL) *outValue = [value copy];
				return YES;
			}
			if ([value isKindOfClass:[NSString class]]) {
				// A string the UTF-8 encoder cannot represent (an unpaired
				// surrogate) is refused rather than silently stored as NULL.
				NSData *data = [((NSString *)value) dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
				if (data == nil || data.length > (NSUInteger)INT_MAX ||
					(data.length > 0 && data.bytes == NULL)) {
					if (outError != NULL) *outError = MADBindingValueError(declaredType, fieldIndex,
						MADDatabaseDataBindingErrorUnrepresentableBlobValue,
						[NSString stringWithFormat: @"The text in column %lu cannot be represented as UTF-8 blob bytes.",
							(unsigned long)(fieldIndex + 1)]);
					return NO;
				}
				MADBindingLogViolation(declaredType, [value class], @"storing its UTF-8 bytes");
				if (outValue != NULL) *outValue = data;
				return YES;
			}
			break;
		}
		default:
			break;
	}
	MADBindingLogViolation(declaredType, [value class], @"storing NULL");
	if (outValue != NULL) *outValue = [NSNull null];
	return YES;
}

static BOOL MADBindingResolveValue(MADResult *value,
								   MADDataType declaredType,
								   NSUInteger fieldIndex,
								   MADResult * _Nullable * _Nullable outValue,
								   MADDataType *outDatatype,
								   NSError * _Nullable * _Nullable outError) {
	if (outError != NULL) *outError = nil;
	if (value == nil || [value isKindOfClass:[NSNull class]]) {
		if (outValue != NULL) *outValue = [NSNull null];
		if (outDatatype != NULL) *outDatatype = MADDataTypeNull;
		return YES;
	}
	MADDataType limited = DataTypeLimited(declaredType);
	if (limited == MADDataTypeUnknown) {
		if (outValue != NULL) *outValue = [[NSString alloc] initWithFormat:@"%@", value];
		if (outDatatype != NULL) *outDatatype = MADDataTypeString;
		return YES;
	}
	id resolved = nil;
	NSError *error = nil;
	if (!MADCanonicalValueForType(value, limited, declaredType, fieldIndex, &resolved, &error)) {
		if (outValue != NULL) *outValue = nil;
		if (outDatatype != NULL) *outDatatype = limited;
		if (outError != NULL) *outError = error;
		return NO;
	}
	if (outValue != NULL) *outValue = resolved;
	if (outDatatype != NULL) *outDatatype = limited;
	return YES;
}

static BOOL MADBindingDataTypeIsCanonical(MADDataType datatype) {
	switch (datatype) {
		case MADDataTypeNull:
		case MADDataTypeInteger:
		case MADDataTypeFloat:
		case MADDataTypeDouble:
		case MADDataTypeDecimal:
		case MADDataTypeString:
		case MADDataTypeBlob:
			return YES;
		default:
			return NO;
	}
}

static NSString *MADBindingValueClassDescription(id value) {
	if (value == nil) return @"nil";
	if ([value isKindOfClass:[NSNull class]]) return @"NSNull";
	if ([value isKindOfClass:[NSDecimalNumber class]]) return @"NSDecimalNumber";
	if ([value isKindOfClass:[NSNumber class]]) return @"NSNumber";
	if ([value isKindOfClass:[NSString class]]) return @"NSString";
	if ([value isKindOfClass:[NSData class]]) return @"NSData";
	if ([value isKindOfClass:[NSDate class]]) return @"NSDate";
	if ([value isKindOfClass:[NSDateComponents class]]) return @"NSDateComponents";
	NSString *name = value != nil ? NSStringFromClass([value class]) : nil;
	return name.length > 0 ? name : @"unknown class";
}

static NSError *MADBindingCanonicalPairingError(MADDataType datatype,
												NSUInteger fieldIndex,
												id value,
												NSString *detail) {
	NSString *className = MADBindingValueClassDescription(value);
	NSString *reason = [NSString stringWithFormat:
		@"Column %lu declares %@ but carries %@; %@.",
		(unsigned long)(fieldIndex + 1), NSStringFromMADDataType(datatype), className, detail];
	return [NSError errorWithDomain: MADDatabaseDataBindingErrorDomain
							   code: MADDatabaseDataBindingErrorMalformedValuePairing
						   userInfo: @{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The query result value is not representable in its column.", @"Error when a result value cannot be represented."),
		NSLocalizedFailureReasonErrorKey: reason,
		MADDatabaseDataBindingFieldIndexErrorKey: @(fieldIndex),
		MADDatabaseDataBindingColumnNumberErrorKey: @(fieldIndex + 1),
		MADDatabaseDataBindingDataTypeErrorKey: @(datatype),
	}];
}

/// Checks a stored value against the canonical class/range for its resolved
/// datatype without echoing the value in the error payload.
static BOOL MADBindingCanonicalValueIsValid(id value,
											MADDataType datatype,
											NSUInteger fieldIndex,
											NSError * _Nullable * _Nullable outError) {
	if (outError != NULL) *outError = nil;
	NSString *reason = nil;
	switch (datatype) {
		case MADDataTypeNull: {
			if (value == nil || [value isKindOfClass:[NSNull class]]) return YES;
			reason = @"the NULL type requires nil or NSNull";
			break;
		}
		case MADDataTypeInteger: {
			if ([value isKindOfClass:[NSNumber class]]) {
				long long integer = 0;
				if (MADExactInt64FromNumber((NSNumber *)value, &integer)) return YES;
			}
			reason = @"the value is not an exact signed 64-bit integer";
			break;
		}
		case MADDataTypeFloat:
		case MADDataTypeDouble: {
			if ([value isKindOfClass:[NSNumber class]]) {
				double numeric = ((NSNumber *)value).doubleValue;
				if (isfinite(numeric) && !(numeric == 0.0 && signbit(numeric))) return YES;
			}
			reason = @"the value is not a finite floating-point number";
			break;
		}
		case MADDataTypeString: {
			if ([value isKindOfClass:[NSString class]]) {
				if (MADTextIsRepresentableUTF8((NSString *)value)) return YES;
				reason = @"the text cannot be represented as UTF-8";
				break;
			}
			if ([value isKindOfClass:[NSNumber class]]) {
				if (isfinite(((NSNumber *)value).doubleValue)) return YES;
				reason = @"the epoch value is not finite";
				break;
			}
			reason = @"the value is not UTF-8 text or a finite epoch number";
			break;
		}
		case MADDataTypeDecimal: {
			if ([value isKindOfClass:[NSString class]]) {
				NSString *text = (NSString *)value;
				if (MADDecimalStringIsNonFinite(text)) return YES;
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil && [canonical isEqualToString:text]) return YES;
			}
			reason = @"the value is not canonical decimal text";
			break;
		}
		case MADDataTypeBlob: {
			if ([value isKindOfClass:[NSData class]]) {
				NSUInteger length = ((NSData *)value).length;
				if (length <= (NSUInteger)INT_MAX &&
					(length == 0 || ((NSData *)value).bytes != NULL)) return YES;
			}
			reason = @"the value is not bounded binary data";
			break;
		}
		default: {
			reason = @"the stored datatype is not a canonical binding type";
			break;
		}
	}
	if (outError != NULL) {
		*outError = MADBindingCanonicalPairingError(datatype, fieldIndex, value, reason);
	}
	return NO;
}

@interface MADDatabaseDataBinding ()

@property (nonatomic, strong, readwrite, nullable) MADResult *value;
@property (nonatomic, assign, readwrite) MADDataType datatype;
@property (nonatomic, assign, readwrite) NSUInteger fieldIndex;
@property (nonatomic, strong, readwrite, nullable) NSError *error;

- (instancetype)init NS_DESIGNATED_INITIALIZER;

@end

@implementation MADDatabaseDataBinding

#pragma mark - NSSecureCoding

+ (BOOL)supportsSecureCoding {
	return YES;
}

#pragma mark - NSCoding

- (void)encodeWithCoder:(NSCoder *)coder {
	NSUInteger fieldIndex = _fieldIndex;
	[coder encodeBytes:(const void *)&fieldIndex length:sizeof(NSUInteger) forKey:NSStringFromSelector(@selector(fieldIndex))];
	[coder encodeObject:_value forKey:NSStringFromSelector(@selector(value))];
	[coder encodeInt:_datatype forKey:NSStringFromSelector(@selector(datatype))];
	if (_error != nil) {
		[coder encodeObject:_error forKey:NSStringFromSelector(@selector(error))];
	}
}

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [self init]) {
		NSUInteger fieldIndex = 0;
		NSUInteger returnedLength = 0;
		const uint8_t *bytes = [decoder decodeBytesForKey:NSStringFromSelector(@selector(fieldIndex)) returnedLength:&returnedLength];
		if (returnedLength != sizeof(NSUInteger) || bytes == NULL) {
			os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive: missing field index", __PRETTY_FUNCTION__);
			return nil;
		}
		memcpy(&fieldIndex, bytes, sizeof(NSUInteger));
		_fieldIndex = fieldIndex;
		if ([decoder containsValueForKey:NSStringFromSelector(@selector(value))]) {
			NSSet *valueClasses = [NSSet setWithObjects:[NSNull class], [NSString class], [NSNumber class], [NSData class], [NSDate class], nil];
			@try {
				_value = [decoder decodeObjectOfClasses:valueClasses
												 forKey:NSStringFromSelector(@selector(value))];
			} @catch (NSException *exception) {
				os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive value: %@", __PRETTY_FUNCTION__, exception.name);
				return nil;
			}
		}
		if (![decoder containsValueForKey:NSStringFromSelector(@selector(datatype))]) {
			os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive: missing datatype", __PRETTY_FUNCTION__);
			return nil;
		}
		_datatype = (MADDataType)[decoder decodeIntForKey:NSStringFromSelector(@selector(datatype))];
		if ([decoder containsValueForKey:NSStringFromSelector(@selector(error))]) {
			NSSet *errorClasses = [NSSet setWithObjects:[NSError class], [NSString class],
								   [NSNumber class], [NSDictionary class], [NSArray class], [NSNull class], nil];
			@try {
				_error = [decoder decodeObjectOfClasses:errorClasses
												 forKey:NSStringFromSelector(@selector(error))];
			} @catch (NSException *exception) {
				os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive error: %@", __PRETTY_FUNCTION__, exception.name);
				return nil;
			}
		}
		if (_error != nil) {
			// A failed binding legitimately carries its construction error and no
			// value; it remains un-bindable.  Any value beside an error is malformed.
			if (_value != nil || !MADBindingDataTypeIsCanonical(_datatype)) {
				os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive: inconsistent failed binding", __PRETTY_FUNCTION__);
				return nil;
			}
			return self;
		}
		NSError *pairingError = nil;
		if (!MADBindingCanonicalValueIsValid(_value, _datatype, _fieldIndex, &pairingError)) {
			os_log_error(OS_LOG_DEFAULT, "%s: malformed binding archive: %@", __PRETTY_FUNCTION__,
						 pairingError.localizedFailureReason ?: pairingError.localizedDescription);
			return nil;
		}
	}
	return self;
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
	MADDatabaseDataBinding *copy = [[[self class] allocWithZone:zone] init];
	if (copy) {
		copy->_value = [_value copy];
		copy->_fieldIndex = _fieldIndex;
		copy->_datatype = _datatype;
		copy->_error = [_error copy];
	}
	return copy;
}

#pragma mark - Initialization

- (instancetype)init {
	if (self = [super init]) {
		self.value = nil;
		self.datatype = MADDataTypeNull;
		self.fieldIndex = 0;
		self.error = nil;
	}
	return self;
}

- (nullable NSError *)canonicalValidationError {
	if (_error != nil) return _error;
	NSError *pairingError = nil;
	if (!MADBindingCanonicalValueIsValid(_value, _datatype, _fieldIndex, &pairingError)) {
		return pairingError;
	}
	return nil;
}

- (nullable instancetype)initWithDataType:(MADDataType)datatype
							   fieldIndex:(NSUInteger)fieldIndex
									value:(nullable MADResult *)value
									error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	if (self = [super init]) {
		MADResult *resolved = nil;
		MADDataType resolvedType = MADDataTypeNull;
		NSError *bindingError = nil;
		BOOL ok = MADBindingResolveValue(value, datatype, fieldIndex, &resolved, &resolvedType, &bindingError);
		self.fieldIndex = fieldIndex;
		self.datatype = resolvedType;
		if (!ok) {
			self.value = nil;
			self.error = bindingError;
			if (outError != NULL) *outError = bindingError;
			return nil;
		}
		self.value = resolved;
		self.error = nil;
	}
	return self;
}

- (instancetype)initWithDataType:(MADDataType)datatype
					  fieldIndex:(NSUInteger)fieldIndex
						   value:(nullable MADResult *)value {
	if (self = [super init]) {
		MADResult *resolved = nil;
		MADDataType resolvedType = MADDataTypeNull;
		NSError *bindingError = nil;
		if (!MADBindingResolveValue(value, datatype, fieldIndex, &resolved, &resolvedType, &bindingError)) {
			// Never silently turn an unrepresentable financial value into SQL NULL:
			// the binding carries the failure, and the sqlite binder refuses to bind it.
			self.value = nil;
			self.datatype = resolvedType;
			self.fieldIndex = fieldIndex;
			self.error = bindingError;
		} else {
			self.value = resolved;
			self.datatype = resolvedType;
			self.fieldIndex = fieldIndex;
			self.error = nil;
		}
	}
	return self;
}

- (NSUInteger)columnNumber {
	return _fieldIndex + 1;
}

@end

static BOOL MADParameterNumberIsExactInteger(NSNumber *number, long long *outValue) {
	if (![number isKindOfClass: [NSNumber class]]) return NO;
	const char *type = number.objCType;
	if (type == NULL) return NO;
	switch (type[0]) {
		case 'C': case 'S': case 'I': case 'L': case 'Q': {
			unsigned long long u = number.unsignedLongLongValue;
			if (u > (unsigned long long)LLONG_MAX) return NO;
			if (outValue != NULL) *outValue = (long long)u;
			return YES;
		}
		case 'c': case 's': case 'i': case 'l': case 'q': case 'B': {
			if (outValue != NULL) *outValue = number.longLongValue;
			return YES;
		}
		case 'f': case 'd': {
			double d = number.doubleValue;
			if (!isfinite(d) || trunc(d) != d) return NO;
			if (d < -9223372036854775808.0 || d >= 9223372036854775808.0) return NO;
			if (outValue != NULL) *outValue = (long long)d;
			return YES;
		}
		default:
			return NO;
	}
}

static BOOL MADParameterNumberIsCleanBoolean(NSNumber *number, BOOL *outValue) {
	if (![number isKindOfClass: [NSNumber class]]) return NO;
	const char *type = number.objCType;
	if (type == NULL) return NO;
	switch (type[0]) {
		case 'C': case 'S': case 'I': case 'L': case 'Q': {
			unsigned long long u = number.unsignedLongLongValue;
			if (u > 1) return NO;
			if (outValue != NULL) *outValue = (u == 1);
			return YES;
		}
		case 'c': case 's': case 'i': case 'l': case 'q': case 'B': {
			long long v = number.longLongValue;
			if (v != 0 && v != 1) return NO;
			if (outValue != NULL) *outValue = (v != 0);
			return YES;
		}
		case 'f': case 'd': {
			double d = number.doubleValue;
			if (!isfinite(d) || (d != 0.0 && d != 1.0)) return NO;
			if (outValue != NULL) *outValue = (d == 1.0);
			return YES;
		}
		default:
			return NO;
	}
}

static BOOL MADParameterDecimalSyntaxIsValid(NSString *text) {
	if (![text isKindOfClass: [NSString class]] || text.length == 0) return NO;
	NSUInteger length = text.length;
	NSUInteger i = 0;
	unichar c = [text characterAtIndex: i];
	if (c == '+' || c == '-') i++;
	NSUInteger integerDigits = 0;
	while (i < length) {
		c = [text characterAtIndex: i];
		if (c < '0' || c > '9') break;
		integerDigits++;
		i++;
	}
	NSUInteger fractionDigits = 0;
	if (i < length && [text characterAtIndex: i] == '.') {
		i++;
		while (i < length) {
			c = [text characterAtIndex: i];
			if (c < '0' || c > '9') break;
			fractionDigits++;
			i++;
		}
	}
	if (integerDigits == 0 && fractionDigits == 0) return NO;
	if (i < length) {
		c = [text characterAtIndex: i];
		if (c != 'e' && c != 'E') return NO;
		i++;
		if (i < length) {
			c = [text characterAtIndex: i];
			if (c == '+' || c == '-') i++;
		}
		NSUInteger exponentDigits = 0;
		while (i < length) {
			c = [text characterAtIndex: i];
			if (c < '0' || c > '9') break;
			exponentDigits++;
			i++;
		}
		if (exponentDigits == 0) return NO;
	}
	return i == length;
}

static BOOL MADParameterDigitValue(NSString *text, NSUInteger start, NSUInteger length, NSUInteger *outValue) {
	NSUInteger value = 0;
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = [text characterAtIndex: start + i];
		if (c < '0' || c > '9') return NO;
		value = value * 10 + (NSUInteger)(c - '0');
	}
	if (outValue != NULL) *outValue = value;
	return YES;
}

static BOOL MADParameterDateIsValid(NSString *text) {
	if (text.length != 10) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	NSUInteger year = 0, month = 0, day = 0;
	if (!MADParameterDigitValue(text, 0, 4, &year) ||
		!MADParameterDigitValue(text, 5, 2, &month) ||
		!MADParameterDigitValue(text, 8, 2, &day)) return NO;
	if (month < 1 || month > 12 || day < 1) return NO;
	static const NSUInteger daysByMonth[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	NSUInteger days = daysByMonth[month - 1];
	if (month == 2 && year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) days = 29;
	return day <= days;
}

static BOOL MADParameterTimeIsValid(NSString *text) {
	if (text.length < 8) return NO;
	if ([text characterAtIndex: 2] != ':' || [text characterAtIndex: 5] != ':') return NO;
	NSUInteger hour = 0, minute = 0, second = 0;
	if (!MADParameterDigitValue(text, 0, 2, &hour) ||
		!MADParameterDigitValue(text, 3, 2, &minute) ||
		!MADParameterDigitValue(text, 6, 2, &second)) return NO;
	if (hour > 23 || minute > 59 || second > 59) return NO;
	if (text.length == 8) return YES;
	if ([text characterAtIndex: 8] != '.') return NO;
	NSUInteger fractionLength = text.length - 9;
	if (fractionLength < 1 || fractionLength > 9) return NO;
	return MADParameterDigitValue(text, 9, fractionLength, NULL);
}

static BOOL MADParameterTimestampIsValid(NSString *text, BOOL offsetAware) {
	if (text.length < 19) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	unichar separator = [text characterAtIndex: 10];
	if (separator != 'T' && separator != ' ') return NO;
	if (!MADParameterDateIsValid([text substringToIndex: 10])) return NO;
	NSString *timeAndOffset = [text substringFromIndex: 11];
	if (!offsetAware) return MADParameterTimeIsValid(timeAndOffset);
	if (timeAndOffset.length == 0) return NO;
	unichar last = [timeAndOffset characterAtIndex: timeAndOffset.length - 1];
	if (last == 'Z') {
		return MADParameterTimeIsValid([timeAndOffset substringToIndex: timeAndOffset.length - 1]);
	}
	NSRange plus = [timeAndOffset rangeOfString: @"+" options: NSLiteralSearch];
	NSRange minus = [timeAndOffset rangeOfString: @"-" options: NSLiteralSearch];
	NSRange sign = plus.location != NSNotFound ? plus : minus;
	if (sign.location == NSNotFound || sign.location == 0) return NO;
	if (timeAndOffset.length - sign.location != 6) return NO;
	if ([timeAndOffset characterAtIndex: sign.location + 3] != ':') return NO;
	if (!MADParameterTimeIsValid([timeAndOffset substringToIndex: sign.location])) return NO;
	NSUInteger offsetHours = 0, offsetMinutes = 0;
	if (!MADParameterDigitValue(timeAndOffset, sign.location + 1, 2, &offsetHours) ||
		!MADParameterDigitValue(timeAndOffset, sign.location + 4, 2, &offsetMinutes)) return NO;
	if (offsetHours > 14 || offsetMinutes > 59) return NO;
	if (offsetHours == 14 && offsetMinutes != 0) return NO;
	return YES;
}

@implementation MADDatabaseParameter

- (instancetype)initWithKind:(MADDatabaseParameterKind)kind
					   value:(nullable id)value
				   precision:(NSUInteger)precision
					   scale:(NSUInteger)scale {
	if (self = [super init]) {
		if (kind < MADDatabaseParameterKindInteger || kind > MADDatabaseParameterKindTimestamptz) {
			@throw [NSException exceptionWithName: NSInvalidArgumentException
										   reason: @"Unknown MADDatabaseParameterKind."
										 userInfo: nil];
		}
		if (kind == MADDatabaseParameterKindDecimal &&
			(precision > 38 || scale > 38 || (precision > 0 && scale > precision))) {
			@throw [NSException exceptionWithName: NSInvalidArgumentException
										   reason: @"The decimal precision and scale must be between 0 and 38, with scale not exceeding a non-zero precision."
										 userInfo: nil];
		}
		_kind = kind;
		_precision = precision;
		_scale = scale;
		if (value == nil || [value isKindOfClass: [NSNull class]]) {
			_isNull = YES;
			_value = nil;
			return self;
		}
		switch (kind) {
			case MADDatabaseParameterKindInteger: {
				long long integerValue = 0;
				if (![value isKindOfClass: [NSNumber class]] ||
					!MADParameterNumberIsExactInteger((NSNumber *)value, &integerValue)) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"An integer parameter requires an exact integral NSNumber within the int64 range."
												 userInfo: nil];
				}
				_value = @(integerValue);
				break;
			}
			case MADDatabaseParameterKindBoolean: {
				BOOL booleanValue = NO;
				if (![value isKindOfClass: [NSNumber class]] ||
					!MADParameterNumberIsCleanBoolean((NSNumber *)value, &booleanValue)) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"A boolean parameter requires an NSNumber value of exactly 0 or 1."
												 userInfo: nil];
				}
				_value = @(booleanValue);
				break;
			}
			case MADDatabaseParameterKindDecimal: {
				if (![value isKindOfClass: [NSString class]] ||
					!MADParameterDecimalSyntaxIsValid((NSString *)value)) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"A decimal parameter requires a finite decimal string."
												 userInfo: nil];
				}
				_value = [value copy];
				break;
			}
			case MADDatabaseParameterKindText: {
				if (![value isKindOfClass: [NSString class]]) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"A text parameter requires an NSString value."
												 userInfo: nil];
				}
				_value = [value copy];
				break;
			}
			case MADDatabaseParameterKindDate:
			case MADDatabaseParameterKindTime:
			case MADDatabaseParameterKindTimestamp:
			case MADDatabaseParameterKindTimestamptz: {
				if (![value isKindOfClass: [NSString class]]) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"A temporal parameter requires an NSString value."
												 userInfo: nil];
				}
				NSString *text = (NSString *)value;
				BOOL valid = NO;
				switch (kind) {
					case MADDatabaseParameterKindDate:
						valid = MADParameterDateIsValid(text);
						break;
					case MADDatabaseParameterKindTime:
						valid = MADParameterTimeIsValid(text);
						break;
					case MADDatabaseParameterKindTimestamp:
						valid = MADParameterTimestampIsValid(text, NO);
						break;
					case MADDatabaseParameterKindTimestamptz:
						valid = MADParameterTimestampIsValid(text, YES);
						break;
					default:
						break;
				}
				if (!valid) {
					@throw [NSException exceptionWithName: NSInvalidArgumentException
												   reason: @"The temporal parameter is not a valid DATE, TIME, TIMESTAMP or TIMESTAMPTZ value."
												 userInfo: nil];
				}
				_value = [text copy];
				break;
			}
		}
	}
	return self;
}

+ (instancetype)integerParameterWithValue:(long long)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindInteger
								value: @(value)
							precision: 0
								scale: 0];
}

+ (instancetype)decimalParameterWithValue:(NSString *)value
								precision:(NSUInteger)precision
									scale:(NSUInteger)scale {
	return [[self alloc] initWithKind: MADDatabaseParameterKindDecimal
								value: value
							precision: precision
								scale: scale];
}

+ (instancetype)textParameterWithValue:(NSString *)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindText
								value: value
							precision: 0
								scale: 0];
}

+ (instancetype)booleanParameterWithValue:(BOOL)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindBoolean
								value: @(value)
							precision: 0
								scale: 0];
}

+ (instancetype)dateParameterWithValue:(NSString *)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindDate
								value: value
							precision: 0
								scale: 0];
}

+ (instancetype)timeParameterWithValue:(NSString *)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindTime
								value: value
							precision: 0
								scale: 0];
}

+ (instancetype)timestampParameterWithValue:(NSString *)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindTimestamp
								value: value
							precision: 0
								scale: 0];
}

+ (instancetype)timestamptzParameterWithValue:(NSString *)value {
	return [[self alloc] initWithKind: MADDatabaseParameterKindTimestamptz
								value: value
							precision: 0
								scale: 0];
}

+ (instancetype)nullParameterWithKind:(MADDatabaseParameterKind)kind
							precision:(NSUInteger)precision
								scale:(NSUInteger)scale {
	return [[self alloc] initWithKind: kind value: nil precision: precision scale: scale];
}

- (id)copyWithZone:(NSZone *)__unused zone {
	return self;
}

@end
