//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQueryResult.m
//  MAD
//

#import "MADQueryResult.h"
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

/// The largest integer a JSON consumer can hold exactly in a double.
static const long long MADQuerySafeIntegerLimit = 9007199254740992LL;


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
	const char *bytes = text.UTF8String;
	if (bytes == NULL) return text;
	size_t length = strlen(bytes);
	char *digits = (char *)malloc(length + 1);
	if (digits == NULL) return text;
	BOOL negative = NO;
	size_t i = 0;
	if (bytes[0] == '+' || bytes[0] == '-') {
		negative = bytes[0] == '-';
		i = 1;
	}
	BOOL sawDigit = NO;
	BOOL sawDot = NO;
	BOOL valid = YES;
	size_t dotPosition = 0;
	size_t count = 0;
	long long exponent = 0;
	while (i < length) {
		char c = bytes[i];
		if (c >= '0' && c <= '9') {
			digits[count++] = c;
			sawDigit = YES;
			i++;
		} else if (c == '.' && !sawDot) {
			sawDot = YES;
			dotPosition = count;
			i++;
		} else if ((c == 'e' || c == 'E') && sawDigit) {
			i++;
			BOOL exponentNegative = NO;
			if (i < length && (bytes[i] == '+' || bytes[i] == '-')) {
				exponentNegative = bytes[i] == '-';
				i++;
			}
			if (i >= length || bytes[i] < '0' || bytes[i] > '9') {
				valid = NO;
				break;
			}
			long long magnitude = 0;
			while (i < length && bytes[i] >= '0' && bytes[i] <= '9') {
				magnitude = magnitude * 10 + (bytes[i] - '0');
				if (magnitude > 2000000) magnitude = 2000000;
				i++;
			}
			exponent = exponentNegative ? -magnitude : magnitude;
			break;
		} else {
			valid = NO;
			break;
		}
	}
	if (!valid || !sawDigit || count == 0 || i != length) {
		free(digits);
		return text;
	}
	size_t integerDigits = sawDot ? dotPosition : count;
	long long pointPosition = (long long)integerDigits + exponent;
	long long keep = pointPosition + (long long)scale;
	if (keep > 1000000) {
		free(digits);
		return text;
	}

	char *raw = (char *)malloc((size_t)(keep > 0 ? keep : 0) + 3);
	if (raw == NULL) {
		free(digits);
		return text;
	}
	const char *rawBytes = raw;
	size_t rawLength = 0;
	if (keep <= 0) {
		raw[0] = (keep == 0 && digits[0] >= '5') ? '1' : '0';
		rawLength = 1;
	} else {
		size_t keepCount = (size_t)keep;
		char *buffer = raw + 1;
		size_t copied = keepCount < count ? keepCount : count;
		memcpy(buffer, digits, copied);
		if (keepCount > copied) memset(buffer + copied, '0', keepCount - copied);
		BOOL roundUp = keepCount < count && digits[keepCount] >= '5';
		BOOL carryPrefix = NO;
		rawLength = keepCount;
		if (roundUp) {
			BOOL carry = YES;
			for (size_t j = keepCount; j > 0 && carry; j--) {
				if (buffer[j - 1] == '9') {
					buffer[j - 1] = '0';
				} else {
					buffer[j - 1] = (char)(buffer[j - 1] + 1);
					carry = NO;
				}
			}
			if (carry) {
				raw[0] = '1';
				rawLength = keepCount + 1;
				carryPrefix = YES;
			}
		}
		if (!carryPrefix) rawBytes = buffer;
	}
	BOOL nonzero = NO;
	for (size_t j = 0; j < rawLength; j++) {
		if (rawBytes[j] != '0') { nonzero = YES; break; }
	}
	NSMutableString *result = [NSMutableString string];
	if (negative && nonzero) [result appendString: @"-"];
	if (rawLength <= (size_t)scale) {
		[result appendString: @"0."];
		for (size_t j = rawLength; j < (size_t)scale; j++) [result appendString: @"0"];
		[result appendFormat: @"%.*s", (int)rawLength, rawBytes];
	} else {
		size_t integerLength = rawLength - (size_t)scale;
		[result appendFormat: @"%.*s.%.*s",
			(int)integerLength, rawBytes,
			(int)scale, rawBytes + integerLength];
	}
	free(raw);
	free(digits);
	return result;
}


static NSString *MADQueryISOString(NSDate *date, MADQueryValueKind kind) {
	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier: NSCalendarIdentifierGregorian];
	calendar.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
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
			if (self.scale > 0) {
				if ([value isKindOfClass: [NSString class]]) return MADQueryStringAtScale(value, self.scale);
				if ([value isKindOfClass: [NSDecimalNumber class]]) return MADQueryStringAtScale([(NSDecimalNumber *)value stringValue], self.scale);
				if ([value isKindOfClass: [NSNumber class]]) return MADQueryStringAtScale([(NSNumber *)value stringValue], self.scale);
			}
			if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value stringValue];
			return [value description];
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

@implementation MADQueryResult

- (instancetype)initWithColumns:(NSArray<MADQueryColumn *> *)columns
						   rows:(NSArray<NSArray *> *)rows
					   rowCount:(NSUInteger)rowCount
					  truncated:(BOOL)truncated {
	if (self = [super init]) {
		_columns = [columns copy];
		_rows = [rows copy];
		_rowCount = rowCount;
		_truncated = truncated;
	}
	return self;
}

- (NSUInteger)returned { return self.rows.count; }

- (NSUInteger)indexOfColumnWithKey:(NSString *)key {
	NSUInteger index = 0;
	for (MADQueryColumn *column in self.columns) {
		if ([column.key isEqualToString:key]) return index;
		index++;
	}
	return NSNotFound;
}

@end
