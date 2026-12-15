//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQueryResult.m
//  MAD
//

#import "MADQueryResult.h"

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


/// Pads a decimal string to the declared scale without changing its value.
/// A string already carrying more fraction digits is returned unchanged: the
/// declared scale pads exact values with trailing zeros; when a binary real
/// carries more fractional digits than the declared scale (a float artifact
/// such as 1158.3799999999999), it is rounded to that scale instead of being
/// exported verbatim.
NSString *MADQueryStringAtScale(NSString *text, int16_t scale) {
	if (scale <= 0 || text.length == 0) return text;
	NSDictionary<NSString *, NSString *> *posix = @{ NSLocaleDecimalSeparator: @"." };
	NSString *value = text;
	NSRange exponent = [value rangeOfString: @"e" options: NSCaseInsensitiveSearch];
	if (exponent.location == NSNotFound) exponent = [value rangeOfString: @"E"];
	if (exponent.location != NSNotFound) {
		NSDecimalNumber *decimal = [NSDecimalNumber decimalNumberWithString: value locale: posix];
		if ([decimal isEqualToNumber: [NSDecimalNumber notANumber]]) return text;
		value = decimal.stringValue;
	}
	NSRange dot = [value rangeOfString: @"."];
	NSUInteger fraction = dot.location == NSNotFound ? 0 : value.length - dot.location - 1;
	if (fraction > (NSUInteger)scale) {
		// A value whose fraction has more digits than the field declares is a
		// binary real carrying a float artifact (a declared NUMERIC(14,2) sum
		// arriving as 1158.3799999999999).  Round it to the declared scale so the
		// export never publishes the artifact as if it were data.
		NSDecimalNumber *decimal = [NSDecimalNumber decimalNumberWithString: value locale: posix];
		if ([decimal isEqualToNumber: [NSDecimalNumber notANumber]]) return text;
		NSDecimalNumberHandler *handler = [NSDecimalNumberHandler
			decimalNumberHandlerWithRoundingMode: NSRoundPlain
										   scale: (short)scale
								raiseOnExactness: NO
								 raiseOnOverflow: NO
								raiseOnUnderflow: NO
							 raiseOnDivideByZero: NO];
		NSString *rounded = [[decimal decimalNumberByRoundingAccordingToBehavior: handler] stringValue];
		if (rounded.length == 0) return text;
		value = rounded;
		dot = [value rangeOfString: @"."];
		fraction = dot.location == NSNotFound ? 0 : value.length - dot.location - 1;
	}
	if (dot.location == NSNotFound) {
		NSMutableString *padded = [value mutableCopy];
		[padded appendString: @"."];
		for (int16_t i = 0; i < scale; i++) [padded appendString: @"0"];
		return padded;
	}
	if (fraction >= (NSUInteger)scale) return value;
	NSMutableString *padded = [value mutableCopy];
	for (NSUInteger i = fraction; i < (NSUInteger)scale; i++) [padded appendString: @"0"];
	return padded;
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
