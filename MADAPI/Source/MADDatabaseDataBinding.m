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

#import <Foundation/NSNull.h>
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
static id MADCanonicalValueForType(MADResult *value, MADDataType datatype, MADDataType declaredType) {
	switch (datatype) {
		case MADDataTypeInteger: {
			if ([value isKindOfClass:[NSNumber class]]) return [value copy];
			if ([value isKindOfClass:[NSString class]]) {
				MADBindingLogViolation(declaredType, [value class], @"parsing the number");
				return [[NSNumber alloc] initWithLongLong:((NSString *)value).longLongValue];
			}
			break;
		}
		case MADDataTypeDecimal: {
			if ([value isKindOfClass:[NSDecimalNumber class]]) {
				NSString *text = [(NSDecimalNumber *)value stringValue];
				if (text != nil && MADDecimalStringIsNonFinite(text)) return [text copy];
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil) return canonical;
				break;
			}
			if ([value isKindOfClass:[NSNumber class]]) {
				NSNumber *number = (NSNumber *)value;
				const char *type = number.objCType;
				BOOL floating = type != NULL && (type[0] == 'f' || type[0] == 'd');
				if (floating && !isfinite(number.doubleValue)) {
					return [number.stringValue copy];
				}
				NSString *text = number.stringValue;
				if (text != nil && MADDecimalStringIsNonFinite(text)) return [text copy];
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil) return canonical;
				break;
			}
			if ([value isKindOfClass:[NSString class]]) {
				NSString *text = (NSString *)value;
				if (MADDecimalStringIsNonFinite(text)) return [text copy];
				NSString *canonical = MADDecimalCanonicalString(text);
				if (canonical != nil) return canonical;
				break;
			}
			break;
		}
		case MADDataTypeFloat:
		case MADDataTypeDouble:
		case MADDataTypeNumber: {
			if ([value isKindOfClass:[NSNumber class]]) return [value copy];
			if ([value isKindOfClass:[NSString class]]) {
				MADBindingLogViolation(declaredType, [value class], @"coercing the number");
				return [[NSNumber alloc] initWithDouble:((NSString *)value).doubleValue];
			}
			break;
		}
		case MADDataTypeString: {
			if (MADDataTypeIsDateFamily(declaredType)) {
				// The date family's canonical class is the epoch number, so a
				// date, its components, or an epoch string all become one.
				if ([value isKindOfClass:[NSNumber class]]) return [value copy];
				if ([value isKindOfClass:[NSDate class]]) {
					return [[NSNumber alloc] initWithDouble:((NSDate *)value).timeIntervalSince1970];
				}
				if ([value isKindOfClass:[NSDateComponents class]]) {
					NSDate *date = ((NSDateComponents *)value).date != nil ? ((NSDateComponents *)value).date :
					[[NSCalendar currentCalendar] dateFromComponents:(NSDateComponents *)value];
					return [[NSNumber alloc] initWithDouble:date.timeIntervalSince1970];
				}
				if ([value isKindOfClass:[NSString class]]) {
					NSDate *parsed = MADDateFromTemporalString((NSString *)value, declaredType);
					if (parsed != nil) {
						return [[NSNumber alloc] initWithDouble: parsed.timeIntervalSince1970];
					}
					MADBindingLogViolation(declaredType, [value class], @"parsing the epoch");
					return [[NSNumber alloc] initWithDouble:((NSString *)value).doubleValue];
				}
				break;
			}
			if ([value isKindOfClass:[NSString class]]) return [value copy];
			if ([value isKindOfClass:[NSNumber class]]) {
				MADBindingLogViolation(declaredType, [value class], @"storing its text");
				return [[NSString alloc] initWithFormat:@"%@", value];
			}
			break;
		}
		case MADDataTypeBlob: {
			if ([value isKindOfClass:[NSData class]]) return [value copy];
			if ([value isKindOfClass:[NSString class]]) {
				// A string the UTF-8 encoder cannot represent (an unpaired
				// surrogate) answers nil; store NULL with the log below rather
				// than a nil value.
				NSData *data = [((NSString *)value) dataUsingEncoding:NSUTF8StringEncoding];
				if (data != nil) {
					MADBindingLogViolation(declaredType, [value class], @"storing its UTF-8 bytes");
					return data;
				}
				break;
			}
			break;
		}
		default:
			break;
	}
	MADBindingLogViolation(declaredType, [value class], @"storing NULL");
	return [NSNull null];
}

@interface MADDatabaseDataBinding ()

@property (nonatomic, strong, readwrite) MADResult *value;
@property (nonatomic, assign, readwrite) MADDataType datatype;
@property (nonatomic, assign, readwrite) NSUInteger fieldIndex;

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
}

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [self init]) {
		NSUInteger fieldIndex = 0;
		NSUInteger returnedLength = 0;
		const uint8_t *bytes = [decoder decodeBytesForKey:NSStringFromSelector(@selector(fieldIndex)) returnedLength:&returnedLength];
		if (returnedLength == sizeof(NSUInteger) && bytes != NULL) {
			memcpy(&fieldIndex, bytes, sizeof(NSUInteger));
			_fieldIndex = fieldIndex;
		} else {
			os_log_error(OS_LOG_DEFAULT, "Error decoding calculatedWidth");
		}
		NSError *error = nil;
		_value = [decoder decodeTopLevelObjectOfClasses: [NSSet setWithObjects:[NSNull class], [NSString class], [NSNumber class], [NSData class], [NSDate class], nil]
												 forKey: NSStringFromSelector(@selector(value))
												  error: &error];
		if (error != nil) {
			os_log_error(OS_LOG_DEFAULT, "%s: Error decoding fieldIndex: %@", __PRETTY_FUNCTION__, error);
		}
		_datatype = (MADDataType)[decoder decodeIntForKey:NSStringFromSelector(@selector(datatype))];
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
	}
	return copy;
}

#pragma mark - Initialization

- (instancetype)init {
	if (self = [super init]) {
		self.value = nil;
		self.datatype = MADDataTypeNull;
		self.fieldIndex = 0;
	}
	return self;
}

- (instancetype)initWithDataType:(MADDataType)datatype
					  fieldIndex:(NSUInteger)fieldIndex
						   value:(MADResult *)value {

	if (self = [super init]) {
		
		if (value == nil || [value isKindOfClass:[NSNull class]]) {
			// Both "no value" spellings normalise to the same stored form. They used to
			// differ (nil stored [NSNull null], an explicit NSNull left value nil), which
			// was harmless only because the SQL bind path treats both as SQL NULL.
			datatype = MADDataTypeNull;
			self.value = [NSNull null];
		} else {
			MADDataType declaredType = datatype;
			datatype = DataTypeLimited(datatype);
			if (datatype == MADDataTypeUnknown) {
				self.value = [[NSString alloc] initWithFormat:@"%@", value];
				datatype = MADDataTypeString;
			} else {
				// The canonical class for the column's declared type, so the
				// binder can trust the pair it is handed (docs/project/registers/BUGS.md, the
				// untyped-compare entry).
				self.value = MADCanonicalValueForType(value, datatype, declaredType);
			}
		}
		self.datatype = datatype;
		self.fieldIndex = fieldIndex;
	}
	return self;
}

- (NSUInteger)columnNumber {
	return _fieldIndex + 1;
}

@end
