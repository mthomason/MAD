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
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseSQLProtocol.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <sqlite3.h>

#pragma mark - Small helpers

static NSString *MADQLSQLiteIdentifier(NSString *identifier) {
	NSString *escaped = [identifier stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
}

static NSString * const MADQLDummyRowColumn = @"__madql_row";

static BOOL MADQLSQLiteResultIsInterrupt(int result) {
	return (result & 0xFF) == SQLITE_INTERRUPT;
}

static NSString *MADQLSQLiteLiteral(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString: @"'" withString: @"''"];
	return [NSString stringWithFormat: @"'%@'", escaped];
}

static NSString *MADQLStringForJoinSQL(MADQLJoinType kind) {
	switch (kind) {
		case MADQLJoinTypeInner:	return @"INNER JOIN";
		case MADQLJoinTypeLeft:		return @"LEFT OUTER JOIN";
		case MADQLJoinTypeRight:	return @"RIGHT OUTER JOIN";
		case MADQLJoinTypeFull:		return @"FULL OUTER JOIN";
	}
	return @"INNER JOIN";
}

static NSString *MADQLStringForComparisonSQL(MADQLExpressionOperator op) {
	switch (op) {
		case MADQLExpressionOperatorEqual:				return @"=";
		case MADQLExpressionOperatorNotEqual:			return @"<>";
		case MADQLExpressionOperatorLessThan:			return @"<";
		case MADQLExpressionOperatorLessThanOrEqual:	return @"<=";
		case MADQLExpressionOperatorGreaterThan:		return @">";
		case MADQLExpressionOperatorGreaterThanOrEqual:	return @">=";
		default:										return @"=";
	}
}

static NSString *MADQLStringForArithmeticSQL(MADQLExpressionOperator op) {
	switch (op) {
		case MADQLExpressionOperatorAdd:		return @"+";
		case MADQLExpressionOperatorSubtract:	return @"-";
		case MADQLExpressionOperatorMultiply:	return @"*";
		case MADQLExpressionOperatorDivide:		return @"/";
		default:								return @"+";
	}
}

static BOOL MADQLASCIIFoldEqual(NSString *left, NSString *right) {
	if (left == nil || right == nil) return NO;
	if ([left isEqualToString: right]) return YES;
	const char *leftText = left.UTF8String;
	const char *rightText = right.UTF8String;
	if (leftText == NULL || rightText == NULL) return NO;
	while (*leftText != '\0' && *rightText != '\0') {
		unsigned char a = (unsigned char)*leftText++;
		unsigned char b = (unsigned char)*rightText++;
		if (a >= 'A' && a <= 'Z') a = (unsigned char)(a + 32);
		if (b >= 'A' && b <= 'Z') b = (unsigned char)(b + 32);
		if (a != b) return NO;
	}
	return *leftText == '\0' && *rightText == '\0';
}

static id MADQLLookupName(NSDictionary *dictionary, NSString *name, NSString **outKey) {
	if (dictionary == nil || name.length == 0) return nil;
	id value = dictionary[name];
	if (value != nil) {
		if (outKey != NULL) *outKey = name;
		return value;
	}
	for (NSString *key in dictionary) {
		if (MADQLASCIIFoldEqual(key, name)) {
			if (outKey != NULL) *outKey = key;
			return dictionary[key];
		}
	}
	return nil;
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
		while (digits.length > 1 && [digits hasSuffix: @"0"]) {
			[digits deleteCharactersInRange: NSMakeRange(digits.length - 1, 1)];
		}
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

static BOOL MADQLStrictIntegerText(const char *text, size_t length, long long *result) {
	if (text == NULL || length == 0) return NO;
	const char *first = text;
	if (*first == '+' || *first == '-') first++;
	if (*first < '0' || *first > '9') return NO;
	char *end = NULL;
	errno = 0;
	long long parsed = strtoll(text, &end, 10);
	if (errno == ERANGE || end == text || end == NULL ||
		(size_t)(end - text) != length) {
		return NO;
	}
	if (result) *result = parsed;
	return YES;
}

static BOOL MADQLStrictInteger(id value, long long *result) {
	if ([value isKindOfClass: [NSDecimalNumber class]]) {
		NSString *spelled = [(NSDecimalNumber *)value stringValue];
		NSString *canonical = spelled != nil ? MADDecimalCanonicalString(spelled) : nil;
		if (canonical == nil || [canonical rangeOfString: @"."].location != NSNotFound) return NO;
		NSUInteger length = [canonical lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
		const char *bytes = length > 0 ? canonical.UTF8String : NULL;
		return MADQLStrictIntegerText(bytes, (size_t)length, result);
	}
	if ([value isKindOfClass: [NSNumber class]]) {
		NSNumber *number = value;
		const char *type = number.objCType;
		if (type != NULL && (type[0] == 'd' || type[0] == 'f')) {
			double numberValue = number.doubleValue;
			if (!isfinite(numberValue) || numberValue != trunc(numberValue) ||
				numberValue < -9223372036854775808.0 ||
				numberValue >= 9223372036854775808.0) {
				return NO;
			}
		}
		if (result) *result = number.longLongValue;
		return YES;
	}
	if ([value isKindOfClass: [NSString class]]) {
		NSUInteger length = [(NSString *)value lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
		const char *text = length > 0 ? [(NSString *)value UTF8String] : NULL;
		return MADQLStrictIntegerText(text, (size_t)length, result);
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
			if ([value isKindOfClass: [NSDecimalNumber class]]) {
				NSDecimalNumber *decimal = value;
				if ([decimal isEqualToNumber: [NSDecimalNumber notANumber]]) {
					if (failure != NULL) *failure = @"the non-finite value 'NaN'";
					return nil;
				}
				text = [decimal stringValue];
			} else if ([value isKindOfClass: [NSNumber class]]) {
				double number = [(NSNumber *)value doubleValue];
				if (!isfinite(number)) {
					if (failure != NULL) *failure = [NSString stringWithFormat:
						@"the non-finite value '%@'", [(NSNumber *)value stringValue]];
					return nil;
				}
				text = [(NSNumber *)value stringValue];
			} else {
				text = [value description];
			}
			if (text == nil) {
				if (failure != NULL) *failure = @"the value is not a representable decimal";
				return nil;
			}
			NSString *lower = text.lowercaseString;
			if ([lower isEqualToString: @"nan"] || [lower isEqualToString: @"inf"] ||
				[lower isEqualToString: @"-inf"] || [lower isEqualToString: @"+inf"] ||
				[lower isEqualToString: @"infinity"] || [lower isEqualToString: @"-infinity"] ||
				[lower isEqualToString: @"+infinity"] || [lower isEqualToString: @"-nan"]) {
				if (failure != NULL) *failure = [NSString stringWithFormat:
					@"the non-finite value '%@'", text];
				return nil;
			}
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

static NSError *MADQLMakeError(MADQLErrorCode code,
							   NSString *diagnosticCode,
							   NSString *message,
							   NSString *phase,
							   NSString *sourceName,
							   NSString *querySymbol,
							   NSString *reason) {
	NSError *error = MADQLErrorMake(code, diagnosticCode, message, phase, sourceName, querySymbol);
	NSMutableDictionary *userInfo = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	if (reason.length > 0) userInfo[MADQLReasonErrorKey] = reason;
	NSArray<MADQLDiagnostic *> *existing = userInfo[MADQLDiagnosticsErrorKey];
	MADQLDiagnostic *diagnostic = existing.firstObject;
	if (diagnostic == nil && diagnosticCode.length > 0) {
		diagnostic = [[MADQLDiagnostic alloc] initWithCode: diagnosticCode
												   message: message ?: @""
												 messageId: nil
													  span: nil
												   arguments: @[]];
		userInfo[MADQLDiagnosticsErrorKey] = @[ diagnostic ];
	}
	if (diagnostic != nil) {
		if (reason.length > 0) diagnostic.reason = reason;
		if (phase.length > 0) diagnostic.phase = phase;
		diagnostic.severity = @"error";
		if (querySymbol.length > 0) {
			diagnostic.querySymbol = querySymbol;
			diagnostic.nodePath = querySymbol;
		}
		if (sourceName.length > 0) diagnostic.identifier = sourceName;
	}
	return [NSError errorWithDomain: error.domain code: error.code userInfo: userInfo];
}

static NSError *MADQLEnsureDiagnostics(NSError *error) {
	if (error == nil || error.userInfo[MADQLDiagnosticsErrorKey] != nil) return error;
	NSString *diagnosticCode = error.userInfo[MADQLDiagnosticCodeErrorKey] ?: @"E_INTERNAL";
	NSString *message = error.userInfo[NSLocalizedDescriptionKey] ?: error.localizedDescription ?: @"The MADQL operation failed.";
	MADQLDiagnostic *diagnostic = [[MADQLDiagnostic alloc] initWithCode: diagnosticCode
																message: message
															  messageId: nil
																 span: nil
															  arguments: @[]];
	diagnostic.reason = error.userInfo[MADQLReasonErrorKey];
	diagnostic.phase = error.userInfo[MADQLPhaseErrorKey];
	diagnostic.severity = @"error";
	diagnostic.querySymbol = error.userInfo[MADQLQuerySymbolErrorKey];
	diagnostic.nodePath = error.userInfo[MADQLQuerySymbolErrorKey];
	diagnostic.identifier = error.userInfo[MADQLSourceNameErrorKey];
	NSMutableDictionary *userInfo = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	userInfo[MADQLDiagnosticsErrorKey] = @[ diagnostic ];
	return [NSError errorWithDomain: error.domain code: error.code userInfo: userInfo];
}

static NSError *MADQLSourceQueryError(NSError *underlying, NSString *sourceName, NSString *querySymbol) {
	NSError *wrapped = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
									  [NSString stringWithFormat: @"The source '%@' could not run the query: %@",
									   sourceName ?: @"", underlying.localizedDescription ?: @"unknown error"],
									  @"execute", sourceName, querySymbol, nil);
	if (underlying == nil) return wrapped;
	NSMutableDictionary *userInfo = [wrapped.userInfo mutableCopy];
	userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: wrapped.domain code: wrapped.code userInfo: userInfo];
}

static BOOL MADQLNumericLiteralSyntaxIsValid(NSString *text, BOOL integerOnly) {
	if (text.length == 0) return NO;
	const char *bytes = text.UTF8String;
	if (bytes == NULL) return NO;
	NSUInteger i = 0;
	if (bytes[i] == '+' || bytes[i] == '-') i++;
	BOOL sawDigit = NO;
	while (bytes[i] >= '0' && bytes[i] <= '9') { i++; sawDigit = YES; }
	if (!sawDigit) return NO;
	if (!integerOnly && bytes[i] == '.') {
		i++;
		while (bytes[i] >= '0' && bytes[i] <= '9') i++;
	}
	if (!integerOnly && (bytes[i] == 'e' || bytes[i] == 'E')) {
		i++;
		if (bytes[i] == '+' || bytes[i] == '-') i++;
		BOOL expDigit = NO;
		while (bytes[i] >= '0' && bytes[i] <= '9') { i++; expDigit = YES; }
		if (!expDigit) return NO;
	}
	return bytes[i] == '\0';
}

static BOOL MADQLInt64Add(int64_t a, int64_t b, int64_t *result) {
	if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) return NO;
	*result = a + b;
	return YES;
}

static BOOL MADQLInt64Sub(int64_t a, int64_t b, int64_t *result) {
	if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) return NO;
	*result = a - b;
	return YES;
}

static BOOL MADQLInt64Mul(int64_t a, int64_t b, int64_t *result) {
	if (a == 0 || b == 0) { *result = 0; return YES; }
	if (a > 0) {
		if (b > 0) {
			if (a > INT64_MAX / b) return NO;
		} else {
			if (b < INT64_MIN / a) return NO;
		}
	} else {
		if (b > 0) {
			if (a < INT64_MIN / b) return NO;
		} else {
			if (a != 0 && b < INT64_MAX / a) return NO;
		}
	}
	*result = a * b;
	return YES;
}

#pragma mark - Exact decimal helpers

static BOOL MADQLDecimalParseString(NSString *text,
									NSDecimalNumber **outNumber,
									NSInteger *outScale,
									NSString **outFixed,
									NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	if (text.length == 0) {
		if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
		return NO;
	}
	const char *bytes = text.UTF8String;
	if (bytes == NULL) {
		if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
		return NO;
	}
	NSUInteger length = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	NSUInteger i = 0;
	BOOL negative = NO;
	if (bytes[i] == '+' || bytes[i] == '-') {
		negative = bytes[i] == '-';
		i++;
	}
	NSUInteger integerStart = i;
	while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
	NSUInteger integerLength = i - integerStart;
	NSUInteger fractionStart = i;
	NSUInteger fractionLength = 0;
	if (i < length && bytes[i] == '.') {
		i++;
		fractionStart = i;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
		fractionLength = i - fractionStart;
	}
	if (integerLength == 0 && fractionLength == 0) {
		if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
		return NO;
	}
	NSInteger exponent = 0;
	if (i < length && (bytes[i] == 'e' || bytes[i] == 'E')) {
		i++;
		BOOL expNegative = NO;
		if (i < length && (bytes[i] == '+' || bytes[i] == '-')) {
			expNegative = bytes[i] == '-';
			i++;
		}
		NSUInteger expStart = i;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
		if (i == expStart) {
			if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
			return NO;
		}
		NSInteger expValue = 0;
		for (NSUInteger j = expStart; j < i; j++) {
			if (expValue > 10000) break;
			expValue = expValue * 10 + (bytes[j] - '0');
		}
		if (expValue > 10000) {
			if (outFailure != NULL) *outFailure = @"The exact decimal exponent is outside the supported range.";
			return NO;
		}
		if (expNegative) expValue = -expValue;
		exponent = expValue;
	}
	if (i != length) {
		if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
		return NO;
	}
	if (exponent > 127 || exponent < -128) {
		if (outFailure != NULL) *outFailure = @"The exact decimal exponent is outside the supported range.";
		return NO;
	}
	NSInteger scale = (NSInteger)fractionLength - exponent;
	if (scale < 0) scale = 0;
	if (scale > 38) {
		if (outFailure != NULL) *outFailure = @"The exact decimal scale exceeds the supported maximum of 38.";
		return NO;
	}

	NSMutableString *digits = [NSMutableString stringWithCapacity: integerLength + fractionLength];
	for (NSUInteger j = integerStart; j < integerStart + integerLength; j++) {
		[digits appendFormat: @"%c", bytes[j]];
	}
	for (NSUInteger j = fractionStart; j < fractionStart + fractionLength; j++) {
		[digits appendFormat: @"%c", bytes[j]];
	}
	NSUInteger leading = 0;
	while (leading < digits.length && [digits characterAtIndex: leading] == '0') leading++;
	if (leading == digits.length) {
		if (outNumber != NULL) *outNumber = [NSDecimalNumber zero];
		if (outScale != NULL) *outScale = scale;
		if (outFixed != NULL) *outFixed = @"0";
		return YES;
	}
	NSString *significant = [digits substringFromIndex: leading];
	NSUInteger trailing = significant.length;
	while (trailing > 0 && [significant characterAtIndex: trailing - 1] == '0') trailing--;
	if (trailing > 38) {
		if (outFailure != NULL) *outFailure = @"The exact decimal value exceeds the supported precision of 38 digits.";
		return NO;
	}

	NSInteger point = (NSInteger)integerLength + exponent - (NSInteger)leading;
	NSMutableString *fixed = [NSMutableString string];
	if (negative) [fixed appendString: @"-"];
	if (point <= 0) {
		[fixed appendString: @"0."];
		for (NSInteger j = 0; j < -point; j++) [fixed appendString: @"0"];
		[fixed appendString: significant];
	} else if (point >= (NSInteger)significant.length) {
		[fixed appendString: significant];
		for (NSInteger j = 0; j < point - (NSInteger)significant.length; j++) [fixed appendString: @"0"];
	} else {
		[fixed appendString: [significant substringToIndex: (NSUInteger)point]];
		[fixed appendString: @"."];
		[fixed appendString: [significant substringFromIndex: (NSUInteger)point]];
	}
	NSUInteger precision = 0;
	BOOL afterPoint = NO;
	BOOL startedInteger = NO;
	for (NSUInteger j = 0; j < fixed.length; j++) {
		unichar c = [fixed characterAtIndex: j];
		if (c == '-' || c == '+') continue;
		if (c == '.') { afterPoint = YES; continue; }
		if (!afterPoint) {
			if (c == '0' && !startedInteger) continue;
			startedInteger = YES;
			precision++;
		} else {
			precision++;
		}
	}
	if (precision > 38) {
		if (outFailure != NULL) *outFailure = @"The exact decimal value exceeds the supported precision of 38 digits.";
		return NO;
	}
	NSDecimalNumber *number = [NSDecimalNumber decimalNumberWithString: fixed
																 locale: @{ NSLocaleDecimalSeparator: @"." }];
	if (number == nil || [number isEqualToNumber: [NSDecimalNumber notANumber]]) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	if (outNumber != NULL) *outNumber = number;
	if (outScale != NULL) *outScale = scale;
	if (outFixed != NULL) *outFixed = fixed;
	return YES;
}

static BOOL MADQLDecimalFormatNumber(NSDecimalNumber *number,
									 NSInteger scale,
									 NSString **outText,
									 NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	if (number == nil || [number isEqualToNumber: [NSDecimalNumber notANumber]]) {
		if (outFailure != NULL) *outFailure = @"The exact decimal result is not representable.";
		return NO;
	}
	if (scale < 0) scale = 0;
	if (scale > 38) {
		if (outFailure != NULL) *outFailure = @"The exact decimal scale exceeds the supported maximum of 38.";
		return NO;
	}
	NSString *fixed = nil;
	NSInteger actualScale = 0;
	if (!MADQLDecimalParseString(number.stringValue, NULL, &actualScale, &fixed, outFailure)) {
		if (outFailure != NULL && *outFailure == nil) {
			*outFailure = @"The exact decimal result is not representable.";
		}
		return NO;
	}
	if (actualScale > scale) {
		NSRange dot = [fixed rangeOfString: @"."];
		if (dot.location == NSNotFound) {
			if (outFailure != NULL) *outFailure = @"The exact decimal result is not representable at the required scale.";
			return NO;
		}
		NSUInteger keep = dot.location + 1 + (NSUInteger)scale;
		if (fixed.length > keep) {
			NSString *extra = [fixed substringFromIndex: keep];
			for (NSUInteger j = 0; j < extra.length; j++) {
				if ([extra characterAtIndex: j] != '0') {
					if (outFailure != NULL) *outFailure = @"The exact decimal result is not exactly representable at the required scale.";
					return NO;
				}
			}
			fixed = [fixed substringToIndex: keep];
		}
	}
	if (actualScale > scale) {
		NSRange dot = [fixed rangeOfString: @"."];
		if (scale == 0 && dot.location != NSNotFound) fixed = [fixed substringToIndex: dot.location];
		actualScale = scale;
	}
	if (actualScale < scale) fixed = MADQueryStringAtScale(fixed, (int16_t)scale);
	if (outText != NULL) *outText = fixed;
	return YES;
}

static NSDecimalNumber *MADQLDecimalCompute(NSDecimalNumber *left,
											NSDecimalNumber *right,
											NSInteger resultScale,
											NSRoundingMode roundingMode,
											BOOL raiseOnExactness,
											int operation,
											NSString **outFailure) {
	NSDecimalNumberHandler *handler =
		[NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode: roundingMode
															   scale: (short)resultScale
													raiseOnExactness: raiseOnExactness
													 raiseOnOverflow: YES
													raiseOnUnderflow: YES
												 raiseOnDivideByZero: YES];
	@try {
		switch (operation) {
			case 0: return [left decimalNumberByAdding: right withBehavior: handler];
			case 1: return [left decimalNumberBySubtracting: right withBehavior: handler];
			case 2: return [left decimalNumberByMultiplyingBy: right withBehavior: handler];
			case 3: return [left decimalNumberByDividingBy: right withBehavior: handler];
			case 4: return [[NSDecimalNumber zero] decimalNumberBySubtracting: left withBehavior: handler];
		}
	} @catch (NSException *exception) {
		if (outFailure != NULL) {
			*outFailure = @"The exact decimal operation is not representable in the supported range.";
		}
		return nil;
	}
	if (outFailure != NULL) *outFailure = @"The exact decimal operation is not representable in the supported range.";
	return nil;
}

static BOOL MADQLDecimalOperate(NSDecimalNumber *left,
								NSInteger leftScale,
								NSDecimalNumber *right,
								NSInteger rightScale,
								int operation,
								NSString **outText,
								NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	NSInteger resultScale = 0;
	NSRoundingMode mode = NSRoundPlain;
	BOOL exact = YES;
	switch (operation) {
		case 0:
		case 1:
			resultScale = MAX(leftScale, rightScale);
			break;
		case 2:
			resultScale = leftScale + rightScale;
			break;
		case 3: {
			if (right == nil || [right compare: [NSDecimalNumber zero]] == NSOrderedSame) {
				if (outFailure != NULL) *outFailure = @"Division by zero in exact decimal arithmetic.";
				return NO;
			}
			// The documented contract rounds division and AVG to six decimal
			// places; the same half-away-from-zero mode is used by the cache
			// aggregates and report formatting.
			resultScale = 6;
			mode = NSRoundPlain;
			exact = NO;
			break;
		}
		case 4:
			resultScale = leftScale;
			break;
	}
	if (resultScale > 38) {
		if (outFailure != NULL) *outFailure = @"The exact decimal scale exceeds the supported maximum of 38.";
		return NO;
	}
	NSDecimalNumber *result = MADQLDecimalCompute(left, right, resultScale, mode, exact, operation, outFailure);
	if (result == nil) return NO;
	return MADQLDecimalFormatNumber(result, resultScale, outText, outFailure);
}

static BOOL MADQLDecimalSQLValueFixed(sqlite3_value *value,
									  NSDecimalNumber **outNumber,
									  NSInteger *outScale,
									  NSString **outFixed,
									  NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	int type = sqlite3_value_type(value);
	if (type == SQLITE_FLOAT) {
		if (outFailure != NULL) *outFailure = @"A floating value is not a representable exact decimal.";
		return NO;
	}
	if (type != SQLITE_INTEGER && type != SQLITE_TEXT) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	const unsigned char *bytes = sqlite3_value_text(value);
	int byteCount = sqlite3_value_bytes(value);
	if (bytes == NULL) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	NSString *text = [[NSString alloc] initWithBytes: (const void *)bytes
											  length: (NSUInteger)byteCount
											encoding: NSUTF8StringEncoding];
	if (text == nil) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	return MADQLDecimalParseString(text, outNumber, outScale, outFixed, outFailure);
}

static BOOL MADQLDecimalSQLValue(sqlite3_value *value,
								 NSDecimalNumber **outNumber,
								 NSInteger *outScale,
								 NSString **outFailure) {
	return MADQLDecimalSQLValueFixed(value, outNumber, outScale, NULL, outFailure);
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

static void MADQLDecimalFail(NSMutableDictionary *state, NSString *message) {
	if (state[@"error"] == nil && message.length > 0) state[@"error"] = message;
}

static void MADQLDecimalSumStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = nil;
	NSInteger valueScale = 0;
	NSString *failure = nil;
	if (!MADQLDecimalSQLValue(values[0], &value, &valueScale, &failure)) {
		MADQLDecimalFail(state, failure ?: @"The SUM input is not a representable exact decimal.");
		return;
	}
	if (sqlite3_user_data(context) != NULL) {
		NSMutableSet *seen = state[@"seen"];
		if (seen == nil) { seen = [NSMutableSet set]; state[@"seen"] = seen; }
		NSString *key = value.stringValue;
		if ([seen containsObject: key]) return;
		[seen addObject: key];
	}
	NSString *sumText = state[@"sumText"];
	NSString *resultText = nil;
	if (sumText.length == 0) {
		if (!MADQLDecimalFormatNumber(value, valueScale, &resultText, &failure)) {
			MADQLDecimalFail(state, failure ?: @"The decimal SUM is not representable.");
			return;
		}
	} else {
		NSInteger sumScale = [state[@"scale"] integerValue];
		NSDecimalNumber *sum = nil;
		if (!MADQLDecimalParseString(sumText, &sum, &sumScale, NULL, &failure) ||
			!MADQLDecimalOperate(sum, sumScale, value, valueScale, 0, &resultText, &failure)) {
			MADQLDecimalFail(state, failure ?: @"The decimal SUM is not representable.");
			return;
		}
	}
	state[@"sumText"] = resultText;
	state[@"scale"] = @(MAX([state[@"scale"] integerValue], valueScale));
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
	NSString *text = state[@"sumText"];
	if (text.length == 0) sqlite3_result_null(context);
	else sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADQLDecimalMinMaxStep(sqlite3_context *context, int count, sqlite3_value **values, BOOL maximum) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = nil;
	NSInteger valueScale = 0;
	NSString *failure = nil;
	NSString *fixed = nil;
	if (!MADQLDecimalSQLValueFixed(values[0], &value, &valueScale, &fixed, &failure)) {
		MADQLDecimalFail(state, failure ?: @"The MIN/MAX input is not a representable exact decimal.");
		return;
	}
	if (sqlite3_user_data(context) != NULL) {
		NSMutableSet *seen = state[@"seen"];
		if (seen == nil) { seen = [NSMutableSet set]; state[@"seen"] = seen; }
		NSString *key = value.stringValue;
		if ([seen containsObject: key]) return;
		[seen addObject: key];
	}
	NSDecimalNumber *current = state[@"value"];
	if (current == nil ||
		(maximum ? [value compare: current] == NSOrderedDescending
				 : [value compare: current] == NSOrderedAscending)) {
		state[@"value"] = value;
		state[@"text"] = fixed ?: value.stringValue;
	}
}

static void MADQLDecimalMinStep(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalMinMaxStep(context, count, values, NO);
}

static void MADQLDecimalMaxStep(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalMinMaxStep(context, count, values, YES);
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
	NSString *text = state[@"text"];
	if (text.length == 0) sqlite3_result_null(context);
	else sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADQLDecimalAverageStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) return;
	NSMutableDictionary *state = MADQLAggregateState(context);
	if (state == nil || state[@"error"] != nil) return;
	NSDecimalNumber *value = nil;
	NSInteger valueScale = 0;
	NSString *failure = nil;
	if (!MADQLDecimalSQLValue(values[0], &value, &valueScale, &failure)) {
		MADQLDecimalFail(state, failure ?: @"The AVG input is not a representable exact decimal.");
		return;
	}
	if (sqlite3_user_data(context) != NULL) {
		NSMutableSet *seen = state[@"seen"];
		if (seen == nil) { seen = [NSMutableSet set]; state[@"seen"] = seen; }
		NSString *key = value.stringValue;
		if ([seen containsObject: key]) return;
		[seen addObject: key];
	}
	NSString *sumText = state[@"sumText"];
	NSString *resultText = nil;
	if (sumText.length == 0) {
		if (!MADQLDecimalFormatNumber(value, valueScale, &resultText, &failure)) {
			MADQLDecimalFail(state, failure ?: @"The decimal AVG sum is not representable.");
			return;
		}
	} else {
		NSInteger sumScale = [state[@"scale"] integerValue];
		NSDecimalNumber *sum = nil;
		if (!MADQLDecimalParseString(sumText, &sum, &sumScale, NULL, &failure) ||
			!MADQLDecimalOperate(sum, sumScale, value, valueScale, 0, &resultText, &failure)) {
			MADQLDecimalFail(state, failure ?: @"The decimal AVG sum is not representable.");
			return;
		}
	}
	state[@"sumText"] = resultText;
	state[@"scale"] = @(MAX([state[@"scale"] integerValue], valueScale));
	state[@"count"] = @([state[@"count"] unsignedLongLongValue] + 1);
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
	NSString *sumText = state[@"sumText"];
	unsigned long long count = [state[@"count"] unsignedLongLongValue];
	if (sumText.length == 0 || count == 0) {
		sqlite3_result_null(context);
		return;
	}
	NSDecimalNumber *sum = nil;
	NSInteger sumScale = 0;
	if (!MADQLDecimalParseString(sumText, &sum, &sumScale, NULL, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The exact decimal AVG is not representable.").UTF8String, -1);
		return;
	}
	NSDecimalNumber *divisor = [NSDecimalNumber decimalNumberWithString: @(count).stringValue];
	NSString *resultText = nil;
	if (!MADQLDecimalOperate(sum, sumScale, divisor, 0, 3, &resultText, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The exact decimal AVG is not representable.").UTF8String, -1);
		return;
	}
	sqlite3_result_text(context, resultText.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADQLDecimalBinaryFunction(sqlite3_context *context, int count, sqlite3_value **values, int operation) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSDecimalNumber *left = nil;
	NSDecimalNumber *right = nil;
	NSInteger leftScale = 0;
	NSInteger rightScale = 0;
	NSString *failure = nil;
	if (!MADQLDecimalSQLValue(values[0], &left, &leftScale, &failure) ||
		!MADQLDecimalSQLValue(values[1], &right, &rightScale, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not a representable exact decimal.").UTF8String, -1);
		return;
	}
	NSString *resultText = nil;
	if (!MADQLDecimalOperate(left, leftScale, right, rightScale, operation, &resultText, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The exact decimal operation is not representable.").UTF8String, -1);
		return;
	}
	sqlite3_result_text(context, resultText.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADQLDecimalAddFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalBinaryFunction(context, count, values, 0);
}

static void MADQLDecimalSubFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalBinaryFunction(context, count, values, 1);
}

static void MADQLDecimalMulFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalBinaryFunction(context, count, values, 2);
}

static void MADQLDecimalDivFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalBinaryFunction(context, count, values, 3);
}

static void MADQLDecimalNegFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSDecimalNumber *value = nil;
	NSInteger scale = 0;
	NSString *failure = nil;
	if (!MADQLDecimalSQLValue(values[0], &value, &scale, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not a representable exact decimal.").UTF8String, -1);
		return;
	}
	NSString *resultText = nil;
	if (!MADQLDecimalOperate(value, scale, nil, 0, 4, &resultText, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The exact decimal negation is not representable.").UTF8String, -1);
		return;
	}
	sqlite3_result_text(context, resultText.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADQLDecimalCompareFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSDecimalNumber *left = nil;
	NSDecimalNumber *right = nil;
	NSString *failure = nil;
	if (!MADQLDecimalSQLValue(values[0], &left, NULL, &failure) ||
		!MADQLDecimalSQLValue(values[1], &right, NULL, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not a representable exact decimal.").UTF8String, -1);
		return;
	}
	NSComparisonResult comparison = [left compare: right];
	sqlite3_result_int(context, comparison == NSOrderedAscending ? -1 : comparison == NSOrderedDescending ? 1 : 0);
}

static int MADQLDecimalCollation(void *context, int leftLength, const void *leftBytes,
								 int rightLength, const void *rightBytes) {
	(void)context;
	NSString *left = [[NSString alloc] initWithBytes: leftBytes length: (NSUInteger)leftLength encoding: NSUTF8StringEncoding];
	NSString *right = [[NSString alloc] initWithBytes: rightBytes length: (NSUInteger)rightLength encoding: NSUTF8StringEncoding];
	NSDecimalNumber *leftNumber = nil;
	NSDecimalNumber *rightNumber = nil;
	if (left.length > 0 && right.length > 0 &&
		MADQLDecimalParseString(left, &leftNumber, NULL, NULL, NULL) &&
		MADQLDecimalParseString(right, &rightNumber, NULL, NULL, NULL)) {
		NSComparisonResult result = [leftNumber compare: rightNumber];
		return result == NSOrderedAscending ? -1 : result == NSOrderedDescending ? 1 : 0;
	}
	NSUInteger minLength = MIN((NSUInteger)leftLength, (NSUInteger)rightLength);
	int byteComparison = minLength > 0 ? memcmp(leftBytes, rightBytes, minLength) : 0;
	if (byteComparison != 0) return byteComparison < 0 ? -1 : 1;
	if (leftLength == rightLength) return 0;
	return leftLength < rightLength ? -1 : 1;
}

static BOOL MADQLIntegerSQLValue(sqlite3_value *value, int64_t *outValue, NSString **outFailure) {
	int type = sqlite3_value_type(value);
	if (type == SQLITE_INTEGER) {
		*outValue = (int64_t)sqlite3_value_int64(value);
		return YES;
	}
	if (type == SQLITE_TEXT) {
		const unsigned char *bytes = sqlite3_value_text(value);
		int byteCount = sqlite3_value_bytes(value);
		if (bytes == NULL) {
			if (outFailure != NULL) *outFailure = @"The value is not an integer in the signed 64-bit range.";
			return NO;
		}
		NSString *text = [[NSString alloc] initWithBytes: (const void *)bytes
												  length: (NSUInteger)byteCount
												encoding: NSUTF8StringEncoding];
		long long parsed = 0;
		if (text == nil || !MADQLStrictInteger(text, &parsed)) {
			if (outFailure != NULL) *outFailure = @"The value is not an integer in the signed 64-bit range.";
			return NO;
		}
		*outValue = (int64_t)parsed;
		return YES;
	}
	if (outFailure != NULL) *outFailure = @"The value is not an integer in the signed 64-bit range.";
	return NO;
}

static void MADQLIntegerBinaryFunction(sqlite3_context *context, int count, sqlite3_value **values, int operation) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	int64_t left = 0;
	int64_t right = 0;
	NSString *failure = nil;
	if (!MADQLIntegerSQLValue(values[0], &left, &failure) ||
		!MADQLIntegerSQLValue(values[1], &right, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not an integer in the signed 64-bit range.").UTF8String, -1);
		return;
	}
	int64_t result = 0;
	BOOL ok = NO;
	switch (operation) {
		case 0: ok = MADQLInt64Add(left, right, &result); break;
		case 1: ok = MADQLInt64Sub(left, right, &result); break;
		case 2: ok = MADQLInt64Mul(left, right, &result); break;
	}
	if (!ok) {
		sqlite3_result_error(context, "Integer overflow in 64-bit integer arithmetic.", -1);
		return;
	}
	sqlite3_result_int64(context, (sqlite3_int64)result);
}

static void MADQLIntegerAddFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLIntegerBinaryFunction(context, count, values, 0);
}

static void MADQLIntegerSubFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLIntegerBinaryFunction(context, count, values, 1);
}

static void MADQLIntegerMulFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLIntegerBinaryFunction(context, count, values, 2);
}

static void MADQLIntegerNegFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	int64_t value = 0;
	NSString *failure = nil;
	if (!MADQLIntegerSQLValue(values[0], &value, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not an integer in the signed 64-bit range.").UTF8String, -1);
		return;
	}
	if (value == INT64_MIN) {
		sqlite3_result_error(context, "Integer overflow in 64-bit integer negation.", -1);
		return;
	}
	sqlite3_result_int64(context, (sqlite3_int64)(-value));
}

static NSArray<NSNumber *> *MADQLUnicodeScalars(NSString *text) {
	NSMutableArray<NSNumber *> *scalars = [NSMutableArray arrayWithCapacity: text.length];
	NSUInteger length = text.length;
	NSUInteger i = 0;
	while (i < length) {
		unichar unit = [text characterAtIndex: i];
		uint32_t scalar = unit;
		if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < length) {
			unichar low = [text characterAtIndex: i + 1];
			if (low >= 0xDC00 && low <= 0xDFFF) {
				scalar = 0x10000 + (((uint32_t)(unit - 0xD800)) << 10) + (uint32_t)(low - 0xDC00);
				i++;
			}
		}
		[scalars addObject: @(scalar)];
		i++;
	}
	return scalars;
}

static void MADQLLikeFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	if (sqlite3_value_type(values[0]) == SQLITE_BLOB || sqlite3_value_type(values[1]) == SQLITE_BLOB) {
		sqlite3_result_error(context, "LIKE requires text operands.", -1);
		return;
	}
	const unsigned char *valueBytes = sqlite3_value_text(values[0]);
	int valueLength = sqlite3_value_bytes(values[0]);
	const unsigned char *patternBytes = sqlite3_value_text(values[1]);
	int patternLength = sqlite3_value_bytes(values[1]);
	NSString *value = valueBytes ? [[NSString alloc] initWithBytes: (const void *)valueBytes
															 length: (NSUInteger)valueLength
														   encoding: NSUTF8StringEncoding] : nil;
	NSString *pattern = patternBytes ? [[NSString alloc] initWithBytes: (const void *)patternBytes
																length: (NSUInteger)patternLength
															  encoding: NSUTF8StringEncoding] : nil;
	if (value == nil || pattern == nil) {
		sqlite3_result_error(context, "LIKE requires valid UTF-8 text.", -1);
		return;
	}
	NSArray<NSNumber *> *valueScalars = MADQLUnicodeScalars(value);
	NSArray<NSNumber *> *patternScalars = MADQLUnicodeScalars(pattern);
	NSUInteger valueIndex = 0;
	NSUInteger patternIndex = 0;
	NSUInteger starPattern = NSNotFound;
	NSUInteger starValue = 0;
	while (valueIndex < valueScalars.count) {
		if (patternIndex < patternScalars.count) {
			uint32_t patternScalar = patternScalars[patternIndex].unsignedIntValue;
			if (patternScalar == '%') {
				starPattern = patternIndex++;
				starValue = valueIndex;
				continue;
			}
			if (patternScalar == '_' || patternScalar == valueScalars[valueIndex].unsignedIntValue) {
				valueIndex++;
				patternIndex++;
				continue;
			}
		}
		if (starPattern != NSNotFound) {
			patternIndex = starPattern + 1;
			valueIndex = ++starValue;
			continue;
		}
		sqlite3_result_int(context, 0);
		return;
	}
	while (patternIndex < patternScalars.count && patternScalars[patternIndex].unsignedIntValue == '%') patternIndex++;
	sqlite3_result_int(context, patternIndex == patternScalars.count ? 1 : 0);
}

#pragma mark - Sessions and compile context

@interface MADQLSourceSession : NSObject
@property (nonatomic, strong) MADQLSourceDescriptor *source;
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong, nullable) id connection;
@end

@implementation MADQLSourceSession
@end

@implementation MADQLExecutionRecord
@end

@interface MADQLCompileContext : NSObject
@property (nonatomic) BOOL local;
@property (nonatomic, strong) MADQLBoundStatement *boundStatement;
@property (nonatomic, strong) MADQLBoundNode *node;
@property (nonatomic, strong, nullable) MADDatabase *database;
@property (nonatomic, strong, nullable) id connection;
@property (nonatomic, copy) NSString *phase;
@property (nonatomic, copy) NSString *driverToken;
@property (nonatomic, copy) NSDictionary<NSString *, MADQLBoundInput *> *inputsByAlias;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *sqlAliasByInputAlias;
@property (nonatomic, copy) NSDictionary<NSString *, NSDictionary<NSString *, MADQueryColumn *> *> *columnsByInputAlias;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *localTableByInputAlias;
@property (nonatomic, copy) NSDictionary<NSValue *, MADQLBoundInput *> *leafInputByRelation;
@property (nonatomic, copy) NSDictionary<NSString *, MADQueryColumn *> *outputColumnsByKey;
@property (nonatomic, strong, nullable) NSError *error;
@end

@implementation MADQLCompileContext
@end

#pragma mark - Executor

/// Polls a cancellation check on its own thread and interrupts the local SQLite
/// handle.  The shipped SQLite is built with SQLITE_OMIT_PROGRESS_CALLBACK, so
/// sqlite3_interrupt is the available in-flight hook; stop joins the thread before
/// the workspace handle is closed.
@interface MADQLSQLiteInterruptMonitor : NSObject {
	NSCondition *_condition;
	sqlite3 *_handle;
	BOOL (^_check)(void);
	BOOL _started;
	BOOL _stop;
	BOOL _finished;
}
- (instancetype)initWithHandle:(sqlite3 *)handle check:(BOOL (^)(void))check;
- (BOOL)start;
- (void)stop;
@end

@implementation MADQLSQLiteInterruptMonitor

- (instancetype)initWithHandle:(sqlite3 *)handle check:(BOOL (^)(void))check {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
		_handle = handle;
		_check = [check copy];
	}
	return self;
}

- (BOOL)start {
	[_condition lock];
	if (_started) {
		[_condition unlock];
		return YES;
	}
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: self withObject: nil];
	// Confirm the monitor is running before any statement is prepared: a
	// detached thread is not guaranteed to be scheduled immediately, and the
	// earlier fire-and-forget start could leave a long local query without a
	// live interrupt hook until the query completed on its own.
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 5.0];
	while (!_started) {
		if (![_condition waitUntilDate: limit]) break;
	}
	BOOL started = _started;
	if (!started) {
		// The caller drops the monitor and may close its handle; make a thread
		// that starts after the timeout exit before it reads or interrupts it.
		_stop = YES;
		[_condition broadcast];
	}
	[_condition unlock];
	return started;
}

- (void)run:(id)__unused unused {
	@autoreleasepool {
		[_condition lock];
		_started = YES;
		[_condition broadcast];
		[_condition unlock];
	}
	for (;;) {
		@autoreleasepool {
			[_condition lock];
			if (_stop) {
				_finished = YES;
				[_condition broadcast];
				[_condition unlock];
				return;
			}
			[_condition waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.005]];
			BOOL stop = _stop;
			[_condition unlock];
			if (stop) continue;
			BOOL (^check)(void) = _check;
			if (check != nil && check()) {
				sqlite3_interrupt(_handle);
			}
		}
	}
}

- (void)stop {
	[_condition lock];
	_stop = YES;
	[_condition broadcast];
	if (_started) {
		while (!_finished) {
			[_condition waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
		}
	}
	[_condition unlock];
}

@end

@interface MADQLExecutor ()
@property (readwrite, strong, nonatomic, nullable) MADQLBoundStatement *boundStatement;
- (BOOL)operationWasCancelled;
- (NSError *)cancellationError;
@end

@implementation MADQLExecutor {
	MADQLStatement *_statement;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *_bindings;
	id<MADQLSourceCatalog> _boundCatalog;
	id<MADQLSourceConnectionProvider> _provider;
	MADQLExecutionOptions *_options;
	NSMutableDictionary<NSString *, MADQLSourceSession *> *_sessions;
	NSMutableDictionary<NSString *, NSArray<MADQueryColumn *> *> *_resolvedColumnsByNodeID;
	NSMutableDictionary<NSString *, NSString *> *_localTableByNodeID;
	NSArray<NSArray *> *_rootRows;
	NSMutableArray<MADQLExecutionRecord *> *_traceRecords;
	sqlite3 *_sqlite;
	MADQLSQLiteInterruptMonitor *_localInterruptMonitor;
	NSString *_temporaryDirectory;
	NSString *_temporaryDatabasePath;
	NSUInteger _sourceRowCount;
	unsigned long long _receivedBytes;
	unsigned long long _temporaryBytes;
	// Set once in the execution entry before the interrupt monitor thread starts,
	// and read only while the query runs; the thread start orders the value for
	// the monitor thread.
	volatile NSTimeInterval _deadline;
	NSUInteger _localTableCounter;
	NSUInteger _maximumRows;
	unsigned long long _maximumBytes;
	unsigned long long _maximumTemporaryBytes;
	NSTimeInterval _maximumTimeout;
	// Test-only fault injection and observation hooks.  They are never set by
	// production code; the tests use them to prove that a cancellation or a
	// timeout is delivered while the local SQLite statement is actually
	// executing, and that an ineffective interrupt is detected as a failure.
	volatile BOOL _testingSuppressLocalInterrupt;
	void (^_testingLocalSQLWillStepBlock)(void);
}

- (instancetype)initWithStatement:(MADQLStatement *)statement
						 bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
						  provider:(id<MADQLSourceConnectionProvider>)provider
						   options:(MADQLExecutionOptions *)options {
	MADQLBoundStatement *unbound = [[MADQLBoundStatement alloc] init];
	unbound.statement = statement;
	if (self = [self initWithBoundStatement: unbound bindings: bindings provider: provider options: options]) {
		self.boundStatement = nil;
		_statement = statement;
	}
	return self;
}

- (instancetype)initWithBoundStatement:(MADQLBoundStatement *)boundStatement
							  bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							  provider:(id<MADQLSourceConnectionProvider>)provider
							   options:(MADQLExecutionOptions *)options {
	if (self = [super init]) {
		_statement = boundStatement.statement;
		_boundStatement = boundStatement;
		_bindings = [bindings copy] ?: @{};
		_provider = provider;
		_options = options ?: [[MADQLExecutionOptions alloc] init];
		_sessions = [NSMutableDictionary dictionary];
		_resolvedColumnsByNodeID = [NSMutableDictionary dictionary];
		_localTableByNodeID = [NSMutableDictionary dictionary];
		_traceRecords = [NSMutableArray array];
	}
	return self;
}

- (NSArray<MADQLExecutionRecord *> *)executionTrace {
	return [_traceRecords copy] ?: @[];
}

- (void)setTestingSuppressLocalInterrupt:(BOOL)suppress {
	_testingSuppressLocalInterrupt = suppress ? YES : NO;
}

- (void)setTestingLocalSQLWillStepBlock:(void (^)(void))block {
	_testingLocalSQLWillStepBlock = [block copy];
}

- (NSUInteger)effectiveMaximumRows {
	return _options.maximumRows > 0 ? _options.maximumRows : 1000000;
}

- (unsigned long long)effectiveMaximumBytes {
	return _options.maximumBytes > 0 ? _options.maximumBytes : 128ull * 1024 * 1024;
}

- (unsigned long long)effectiveMaximumTemporaryBytes {
	return _options.maximumTemporaryBytes > 0 ? _options.maximumTemporaryBytes : 512ull * 1024 * 1024;
}

- (NSTimeInterval)effectiveTimeout {
	return _options.timeout > 0 ? _options.timeout : 60.0;
}

- (void)resetRunState {
	[_sessions removeAllObjects];
	[_resolvedColumnsByNodeID removeAllObjects];
	[_localTableByNodeID removeAllObjects];
	[_traceRecords removeAllObjects];
	_rootRows = nil;
	_sourceRowCount = 0;
	_receivedBytes = 0;
	_temporaryBytes = 0;
	_localTableCounter = 0;
	_deadline = 0;
}

- (MADQLBoundStatement *)checkWithCatalog:(id<MADQLSourceCatalog>)catalog {
	MADQLStatement *statement = _statement ?: self.boundStatement.statement;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: _bindings catalog: catalog];
	if (bound != nil) {
		self.boundStatement = bound;
		_boundCatalog = catalog;
		if (bound.statement != nil) _statement = bound.statement;
	}
	return bound;
}

#pragma mark - Plan

- (nullable MADQLSourceDescriptor *)descriptorForSourceName:(NSString *)sourceName {
	if (sourceName.length == 0) return nil;
	MADQLSourceDescriptor *direct = _bindings[sourceName];
	if (direct != nil) return direct;
	MADQLSourceDescriptor *match = nil;
	for (NSString *key in _bindings) {
		MADQLSourceDescriptor *candidate = _bindings[key];
		if (candidate == nil) continue;
		if ([candidate.logicalName isEqualToString: sourceName] ||
			(candidate.logicalName.length == 0 && [key isEqualToString: sourceName])) {
			if (match != nil && match != candidate) return nil;
			match = candidate;
		}
	}
	return match;
}

- (nullable NSString *)executionNameForDescriptor:(MADQLSourceDescriptor *)descriptor {
	if (descriptor == nil) return nil;
	if (descriptor.logicalName.length > 0) return descriptor.logicalName;
	for (NSString *key in _bindings) {
		if (_bindings[key] == descriptor) return key;
	}
	return nil;
}

- (MADDatabase *)planDatabaseForSourceName:(NSString *)sourceName
									 cache:(NSMutableDictionary<NSString *, id> *)cache {
	if (sourceName.length == 0) return nil;
	id cached = cache[sourceName];
	if (cached != nil) return cached == [NSNull null] ? nil : cached;
	MADQLSourceDescriptor *descriptor = [self descriptorForSourceName: sourceName];
	MADDatabase *database = nil;
	if (descriptor != nil) {
		MADDatabaseConnection *connection = nil;
		if (descriptor.isSQLite) {
			if (descriptor.filePath.length > 0 &&
				[MADDatabaseDriverRegistry driverClassForType: MADDatabaseTypeSqlite3] != Nil) {
				connection = [MADDatabaseConnection newDatabaseConnectionForUrl:
							  [NSURL fileURLWithPath: descriptor.filePath]];
			}
		} else {
			MADDatabaseType type = MADDatabaseTypeMySQL;
			if (descriptor.family == MADQLDriverFamilyPostgres) type = MADDatabaseTypePostgres;
			else if (descriptor.family == MADQLDriverFamilySQLServer) type = MADDatabaseTypeTDS;
			if ([MADDatabaseDriverRegistry driverClassForType: type] != Nil) {
				NSInteger port = descriptor.port;
				if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: descriptor.driverToken];
				connection = [MADDatabaseConnection newDatabaseConnectionWithType: type
																			host: descriptor.host ?: @""
																		database: descriptor.database ?: @""
																			port: port];
			}
		}
		if (connection != nil) {
			database = [MADDatabase newDatabaseWithConnection: connection];
		}
	}
	if (database != nil) cache[sourceName] = database;
	else cache[sourceName] = [NSNull null];
	return database;
}

- (MADQLBoundNode *)boundNodeForPlanStage:(MADQLPlanStage *)stage bound:(MADQLBoundStatement *)bound {
	if (stage.kind == MADQLPlanStageKindReturn) return nil;
	if (stage.nodeID.length > 0) {
		MADQLBoundNode *node = bound.nodesByID[stage.nodeID];
		if (node != nil) return node;
	}
	NSString *wanted = stage.nodeName.length > 0 ? stage.nodeName : stage.querySymbol;
	if (wanted.length == 0) return nil;
	for (MADQLBoundNode *node in bound.orderedNodes) {
		if ([node.name isEqualToString: wanted] || [node.nodeID isEqualToString: wanted]) return node;
	}
	return nil;
}

- (MADQLPlan *)fallbackPlanForBoundStatement:(MADQLBoundStatement *)bound
								descriptorFor:(MADQLSourceDescriptor *(^)(NSString *))descriptorFor
								 databaseFor:(MADDatabase *(^)(NSString *))databaseFor {
	MADQLPlan *plan = [[MADQLPlan alloc] init];
	NSMutableArray<MADQLPlanStage *> *stages = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSString *> *drivers = [NSMutableDictionary dictionary];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		if (!node.reachable) continue;
		MADQLPlanStage *stage = [[MADQLPlanStage alloc] init];
		stage.nodeID = node.nodeID;
		stage.nodeName = node.name;
		stage.querySymbol = node.name;
		stage.dependencies = node.dependencies ?: @[];
		stage.columns = bound.columnsByNodeID[node.nodeID] ?: @[];
		NSMutableArray<NSString *> *outputKeys = [NSMutableArray array];
		for (MADQLBoundOutput *output in node.outputs) [outputKeys addObject: output.key];
		stage.outputKeys = outputKeys;
		stage.localOperations = node.localOperations ?: @[];
		stage.risks = node.warnings ?: @[];
		if (node.span != nil) {
			stage.spanKnown = YES;
			stage.spanStartByte = node.span.startByte;
			stage.spanEndByte = node.span.endByte;
		}
		if (node.kind == MADQLBoundNodeKindSyntheticScan) {
			stage.kind = MADQLPlanStageKindSyntheticScan;
			stage.executionSite = @"source";
			NSString *name = [self sourceNameForNode: node];
			stage.sourceName = name;
			MADQLSourceDescriptor *descriptor = descriptorFor(name);
			stage.driverToken = descriptor.driverToken ?: node.driverToken;
			if (descriptor != nil) drivers[name] = descriptor.driverToken ?: @"unknown";
			stage.sourceTable = node.physicalTableName ?: [node.physicalPathComponents componentsJoinedByString: @"."];
			stage.reads = stage.sourceTable.length > 0 ? @[ stage.sourceTable ] : @[];
			MADDatabase *database = databaseFor(name);
			if (database != nil) {
				stage.sql = [self sourceSQLForNode: node descriptor: descriptor database: database
										connection: nil phase: @"plan" error: NULL];
			}
		} else if (node.kind == MADQLBoundNodeKindSourceLocal) {
			stage.kind = MADQLPlanStageKindSourceRead;
			stage.executionSite = @"source";
			NSString *name = [self sourceNameForNode: node];
			stage.sourceName = name;
			MADQLSourceDescriptor *descriptor = descriptorFor(name);
			stage.driverToken = descriptor.driverToken ?: node.driverToken;
			if (descriptor != nil) drivers[name] = descriptor.driverToken ?: @"unknown";
			NSMutableArray<NSString *> *reads = [NSMutableArray array];
			for (MADQLBoundInput *input in node.inputs) {
				NSString *table = input.physicalPathComponents.count > 0
					? [input.physicalPathComponents componentsJoinedByString: @"."]
					: (input.tablePath.count > 0 ? [input.tablePath componentsJoinedByString: @"."] : input.alias);
				if (table.length > 0) [reads addObject: table];
			}
			stage.reads = reads;
			MADDatabase *database = databaseFor(name);
			if (database != nil) {
				stage.sql = [self sourceSQLForNode: node descriptor: descriptor database: database
										connection: nil phase: @"plan" error: NULL];
			}
		} else {
			stage.executionSite = @"local";
			if (node.hasAggregates || node.hasGrouping) stage.kind = MADQLPlanStageKindLocalAggregate;
			else if (node.inputs.count > 1) stage.kind = MADQLPlanStageKindLocalJoin;
			else stage.kind = MADQLPlanStageKindLocalEvaluate;
			NSMutableArray<NSString *> *reads = [NSMutableArray array];
			for (MADQLBoundInput *input in node.inputs) {
				if (input.alias.length > 0) [reads addObject: input.alias];
			}
			stage.reads = reads;
		}
		[stages addObject: stage];
	}
	MADQLBoundNode *root = bound.nodesByID[bound.rootNodeID];
	if (root != nil) {
		MADQLPlanStage *returnStage = [[MADQLPlanStage alloc] init];
		returnStage.kind = MADQLPlanStageKindReturn;
		returnStage.nodeID = root.nodeID;
		returnStage.nodeName = root.name;
		returnStage.querySymbol = root.name;
		returnStage.reads = @[ root.name ?: root.nodeID ];
		returnStage.columns = bound.columnsByNodeID[root.nodeID] ?: @[];
		NSMutableArray<NSString *> *keys = [NSMutableArray array];
		for (MADQLBoundOutput *output in root.outputs) [keys addObject: output.key];
		returnStage.outputKeys = keys;
		[stages addObject: returnStage];
	}
	plan.stages = stages;
	plan.rootNodeID = bound.rootNodeID;
	NSMutableArray<NSString *> *warnings = [NSMutableArray array];
	for (NSString *warning in bound.warnings ?: @[]) {
		if (![warnings containsObject: warning]) [warnings addObject: warning];
	}
	for (MADQLBoundNode *node in bound.orderedNodes) {
		for (NSString *warning in node.warnings ?: @[]) {
			if (![warnings containsObject: warning]) [warnings addObject: warning];
		}
	}
	plan.warnings = warnings;
	plan.checksPerformed = bound.checksPerformed ?: @[];
	plan.checksPending = bound.checksPending ?: @[];
	plan.sourceDrivers = drivers;
	return plan;
}

- (MADQLPlan *)planWithCatalog:(id<MADQLSourceCatalog>)catalog error:(NSError **)error {
	MADQLStatement *statement = _statement ?: self.boundStatement.statement;
	MADQLBoundStatement *bound = self.boundStatement;
	BOOL catalogDiffers = (catalog != _boundCatalog);
	if (bound == nil || ((catalog != nil) != bound.catalogChecked) || catalogDiffers) {
		if (statement != nil) {
			bound = [MADQLBinder bindStatement: statement bindings: _bindings catalog: catalog];
			if (bound != nil) {
				self.boundStatement = bound;
				_boundCatalog = catalog;
				if (bound.statement != nil) _statement = bound.statement;
			}
		}
	}
	if (bound == nil) {
		if (error) *error = MADQLMakeError(MADQLErrorInput, @"E_INPUT",
										   @"No MADQL statement was supplied.", @"plan", nil, nil, nil);
		return nil;
	}
	if (!bound.succeeded || bound.diagnostics.count > 0) {
		if (bound.diagnostics.count > 0) {
			if (error) *error = MADQLErrorWithDiagnostics(bound.diagnostics, @"plan");
		} else if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The MADQL statement could not be bound.", @"plan", nil, nil, nil);
		}
		return nil;
	}

	NSMutableDictionary<NSString *, id> *databaseCache = [NSMutableDictionary dictionary];
	MADQLSourceDescriptor *(^descriptorFor)(NSString *) = ^MADQLSourceDescriptor *(NSString *sourceName) {
		return [self descriptorForSourceName: sourceName];
	};
	MADDatabase *(^databaseFor)(NSString *) = ^MADDatabase *(NSString *sourceName) {
		return [self planDatabaseForSourceName: sourceName cache: databaseCache];
	};
	NSError *planError = nil;
	MADQLPlan *plan = MADQLPlanForBoundStatement(bound, databaseFor, &planError);
	if (plan == nil) {
		if (planError != nil) {
			if (error) *error = planError;
			return nil;
		}
		plan = [self fallbackPlanForBoundStatement: bound descriptorFor: descriptorFor databaseFor: databaseFor];
	}

	NSMutableArray<NSString *> *warnings = [NSMutableArray arrayWithArray: plan.warnings ?: @[]];
	for (NSString *warning in bound.warnings ?: @[]) {
		if (![warnings containsObject: warning]) [warnings addObject: warning];
	}
	for (MADQLBoundNode *node in bound.orderedNodes) {
		for (NSString *warning in node.warnings ?: @[]) {
			if (![warnings containsObject: warning]) [warnings addObject: warning];
		}
	}
	plan.warnings = warnings;
	if (plan.checksPerformed.count == 0) plan.checksPerformed = bound.checksPerformed ?: @[];
	if (plan.checksPending.count == 0) plan.checksPending = bound.checksPending ?: @[];
	if (plan.rootNodeID.length == 0) plan.rootNodeID = bound.rootNodeID;
	NSMutableDictionary<NSString *, NSString *> *drivers = [plan.sourceDrivers mutableCopy] ?: [NSMutableDictionary dictionary];

	NSMutableArray<MADQLPlanStage *> *stages = [NSMutableArray array];
	for (MADQLPlanStage *stage in plan.stages ?: @[]) {
		MADQLBoundNode *node = [self boundNodeForPlanStage: stage bound: bound];
		if (node == nil) {
			[stages addObject: stage];
			continue;
		}
		if (stage.nodeID.length == 0) stage.nodeID = node.nodeID;
		if (stage.nodeName.length == 0) stage.nodeName = node.name;
		if (stage.querySymbol.length == 0) stage.querySymbol = node.name;
		if (stage.executionSite.length == 0) {
			stage.executionSite = node.kind == MADQLBoundNodeKindLocal ? @"local" : @"source";
		}
		if (stage.dependencies.count == 0) stage.dependencies = node.dependencies ?: @[];
		if (stage.outputKeys.count == 0) {
			NSMutableArray<NSString *> *keys = [NSMutableArray array];
			for (MADQLBoundOutput *output in node.outputs) [keys addObject: output.key];
			stage.outputKeys = keys;
		}
		if (stage.columns.count == 0 && bound.columnsByNodeID[node.nodeID] != nil) {
			stage.columns = bound.columnsByNodeID[node.nodeID];
		}
		if (stage.localOperations.count == 0 && node.localOperations.count > 0) {
			stage.localOperations = node.localOperations;
		}
		if (!stage.spanKnown && node.span != nil) {
			stage.spanKnown = YES;
			stage.spanStartByte = node.span.startByte;
			stage.spanEndByte = node.span.endByte;
		}
		if (node.kind != MADQLBoundNodeKindLocal) {
			NSString *sourceName = [self sourceNameForNode: node];
			MADQLSourceDescriptor *descriptor = descriptorFor(sourceName);
			if (stage.sourceName.length == 0) stage.sourceName = sourceName ?: stage.sourceName;
			if (stage.driverToken.length == 0) stage.driverToken = descriptor.driverToken ?: node.driverToken;
			if (sourceName.length > 0 && descriptor != nil) {
				drivers[sourceName] = descriptor.driverToken ?: @"unknown";
			}
			if (node.kind == MADQLBoundNodeKindSyntheticScan) {
				stage.kind = MADQLPlanStageKindSyntheticScan;
				if (stage.sourceTable.length == 0) {
					stage.sourceTable = node.physicalTableName ?: [node.physicalPathComponents componentsJoinedByString: @"."];
				}
				if (stage.reads.count == 0 && stage.sourceTable.length > 0) stage.reads = @[ stage.sourceTable ];
			} else if (stage.kind != MADQLPlanStageKindSourceRead) {
				if (stage.kind == 0) stage.kind = MADQLPlanStageKindSourceRead;
			}
			MADDatabase *database = databaseFor(sourceName);
			if (database != nil) {
				NSError *sqlError = nil;
				NSString *sql = [self sourceSQLForNode: node descriptor: descriptor database: database
											connection: nil phase: @"plan" error: &sqlError];
				if (sql == nil && sqlError != nil) {
					if (error) *error = sqlError;
					return nil;
				}
				if (sql.length > 0) stage.sql = sql;
			}
		}
		[stages addObject: stage];
	}
	plan.stages = stages;
	plan.sourceDrivers = drivers;
	return plan;
}

#pragma mark - Execution entry

- (BOOL)operationWasCancelled {
	if (_options.cancelled) return YES;
	if (_deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > _deadline) return YES;
	return NO;
}

- (NSError *)cancellationError {
	BOOL timedOut = _deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > _deadline && !_options.cancelled;
	return MADQLMakeError(timedOut ? MADQLErrorTimeout : MADQLErrorCancelled,
						  timedOut ? @"E_TIMEOUT" : @"E_CANCELLED",
						  timedOut ? @"The operation exceeded its time limit." : @"The operation was cancelled.",
						  @"execute", nil, nil, nil);
}

- (BOOL)sourceQueryContainsParameter:(MADQLSelectQuery *)query {
	if (query == nil) return NO;
	for (MADQLWithDefinition *definition in query.withDefinitions ?: @[]) {
		if ([self sourceQueryContainsParameter: definition.query]) return YES;
	}
	for (MADQLSelectItem *item in query.selectItems ?: @[]) {
		if ([self expressionContainsParameter: item.expression]) return YES;
	}
	if ([self relationContainsParameter: query.fromRelation]) return YES;
	if ([self expressionContainsParameter: query.whereExpression]) return YES;
	for (MADQLExpression *expression in query.groupByExpressions ?: @[]) {
		if ([self expressionContainsParameter: expression]) return YES;
	}
	if ([self expressionContainsParameter: query.havingExpression]) return YES;
	return NO;
}

- (BOOL)relationContainsParameter:(MADQLRelation *)relation {
	if (relation == nil) return NO;
	if (relation.kind == MADQLRelationKindJoin) {
		return [self relationContainsParameter: relation.left] ||
			   [self relationContainsParameter: relation.right] ||
			   [self expressionContainsParameter: relation.onExpression];
	}
	if (relation.kind == MADQLRelationKindDerived) {
		return [self sourceQueryContainsParameter: relation.query];
	}
	return NO;
}

- (BOOL)expressionContainsParameter:(MADQLExpression *)expression {
	if (expression == nil) return NO;
	if (expression.kind == MADQLExpressionKindParameter) return YES;
	if ([self expressionContainsParameter: expression.operand]) return YES;
	if ([self expressionContainsParameter: expression.left]) return YES;
	if ([self expressionContainsParameter: expression.right]) return YES;
	for (MADQLExpression *argument in expression.arguments ?: @[]) {
		if ([self expressionContainsParameter: argument]) return YES;
	}
	if ([self expressionContainsParameter: expression.elseExpression]) return YES;
	return NO;
}

- (BOOL)validateParametersForBoundStatement:(MADQLBoundStatement *)bound error:(NSError **)error {
	MADQLStatement *statement = bound.statement ?: _statement;
	BOOL usesParameters = statement.parameters.count > 0;
	if (!usesParameters) {
		usesParameters = [self sourceQueryContainsParameter: statement.rootQuery];
	}
	if (!usesParameters) {
		for (MADQLBoundNode *node in bound.nodesByID.allValues) {
			if ([self sourceQueryContainsParameter: node.query]) { usesParameters = YES; break; }
			for (MADQLBoundOutput *output in node.outputs) {
				if ([self expressionContainsParameter: output.expression]) { usesParameters = YES; break; }
			}
			if (usesParameters) break;
		}
	}
	if (!usesParameters) return YES;
	if (error) {
		*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
								@"The MADQL statement uses parameters, but parameter binding is unavailable in this build (parameter_unavailable; parameter_binding_unavailable).",
								@"execute", nil, nil, @"parameter_unavailable");
	}
	return NO;
}

- (MADQueryResult *)executeWithError:(NSError **)error {
	[self resetRunState];
	MADQLBoundStatement *bound = self.boundStatement;
	if (bound == nil) {
		MADQLStatement *statement = _statement;
		if (statement == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInput, @"E_INPUT", @"No MADQL statement was supplied.",
										@"execute", nil, nil, nil);
			}
			return nil;
		}
		bound = [MADQLBinder bindStatement: statement bindings: _bindings catalog: nil];
		if (bound != nil) {
			self.boundStatement = bound;
			_boundCatalog = nil;
			if (bound.statement != nil) _statement = bound.statement;
		}
	}
	if (bound == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL", @"The MADQL statement could not be bound.",
									@"execute", nil, nil, nil);
		}
		return nil;
	}
	if (!bound.succeeded || bound.diagnostics.count > 0) {
		if (error) {
			if (bound.diagnostics.count > 0) {
				*error = MADQLErrorWithDiagnostics(bound.diagnostics, @"execute");
			} else {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"The MADQL statement could not be bound.", @"execute", nil, nil, nil);
			}
		}
		return nil;
	}
	MADQLBoundNode *root = bound.nodesByID[bound.rootNodeID];
	if (root == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The bound MADQL statement has no root node.", @"execute", nil, bound.rootNodeID, nil);
		}
		return nil;
	}
	NSError *validationError = nil;
	if (![self validateParametersForBoundStatement: bound error: &validationError]) {
		if (error) *error = validationError;
		return nil;
	}

	_maximumRows = [self effectiveMaximumRows];
	_maximumBytes = [self effectiveMaximumBytes];
	_maximumTemporaryBytes = [self effectiveMaximumTemporaryBytes];
	_maximumTimeout = [self effectiveTimeout];
	_deadline = [NSDate timeIntervalSinceReferenceDate] + _maximumTimeout;
	if (_options.cancelled) {
		if (error) *error = [self cancellationError];
		return nil;
	}

	NSError *localError = nil;
	MADQueryResult *result = nil;
	@try {
		if (![self openLocalDatabaseWithError: &localError]) {
			result = nil;
		} else {
			for (MADQLBoundNode *node in bound.orderedNodes) {
				if (!node.reachable) continue;
				if ([self operationWasCancelled]) {
					localError = [self cancellationError];
					break;
				}
				if (![self executeNode: node error: &localError]) break;
			}
			if (localError == nil) {
				if ([self operationWasCancelled]) localError = [self cancellationError];
				else result = [self buildRootResultForNode: root error: &localError];
			}
		}
	} @catch (NSException *exception) {
		// Clean up after the catch rather than in @finally: Windows Clang
		// 20.1.8 + GNUstep-2.2 + ARC skips a method's @finally cleanup on the
		// normal return path (the same codegen area documented for empty
		// @finally blocks in Windows/Engine).  Re-raise after closing sessions.
		[self closeSessions];
		[self closeLocalDatabase];
		@throw;
	}
	[self closeSessions];
	[self closeLocalDatabase];
	if (result == nil) {
		if (error) {
			*error = MADQLEnsureDiagnostics(localError ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
																		 @"The MADQL execution did not complete.",
																		 @"execute", nil, root.nodeID, nil));
		}
	}
	return result;
}

#pragma mark - Local workspace

- (BOOL)openLocalDatabaseWithError:(NSError **)error {
	_temporaryDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [NSString stringWithFormat: @"mad-run-%@", NSUUID.UUID.UUIDString]];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *createError = nil;
	if (![fileManager createDirectoryAtPath: _temporaryDirectory
				withIntermediateDirectories: YES
								 attributes: @{ NSFilePosixPermissions: @(0700) }
									  error: &createError]) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"Could not create a temporary workspace: %@",
									 createError.localizedDescription ?: @"unknown error"],
									@"execute", nil, nil, nil);
		}
		return NO;
	}
	_temporaryDatabasePath = [_temporaryDirectory stringByAppendingPathComponent: @"rows.sqlite3"];
	int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
	if (sqlite3_open_v2(_temporaryDatabasePath.UTF8String, &_sqlite, flags, NULL) != SQLITE_OK) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not open the local workspace.", @"execute", nil, nil, nil);
		}
		return NO;
	}
	__weak MADQLExecutor *weakSelf = self;
	_localInterruptMonitor = [[MADQLSQLiteInterruptMonitor alloc] initWithHandle: _sqlite
																		   check: ^BOOL {
		MADQLExecutor *strongSelf = weakSelf;
		if (strongSelf == nil || ![strongSelf operationWasCancelled]) return NO;
		if (strongSelf->_testingSuppressLocalInterrupt) return NO;
		return YES;
	}];
	if (![_localInterruptMonitor start]) {
		_localInterruptMonitor = nil;
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The local query cancellation monitor could not be started.",
									@"execute", nil, nil, nil);
		}
		return NO;
	}
	sqlite3_exec(_sqlite, "PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA temp_store=FILE;", NULL, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_sum", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalSumStep, MADQLDecimalSumFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_sum_distinct", 1, SQLITE_UTF8, (void *)1,
							NULL, MADQLDecimalSumStep, MADQLDecimalSumFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_min", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalMinStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_min_distinct", 1, SQLITE_UTF8, (void *)1,
							NULL, MADQLDecimalMinStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_max", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalMaxStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_max_distinct", 1, SQLITE_UTF8, (void *)1,
							NULL, MADQLDecimalMaxStep, MADQLDecimalValueFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_avg", 1, SQLITE_UTF8, NULL,
							NULL, MADQLDecimalAverageStep, MADQLDecimalAverageFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_avg_distinct", 1, SQLITE_UTF8, (void *)1,
							NULL, MADQLDecimalAverageStep, MADQLDecimalAverageFinal);
	sqlite3_create_function(_sqlite, "mad_decimal_add", 2, SQLITE_UTF8, NULL,
							MADQLDecimalAddFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_sub", 2, SQLITE_UTF8, NULL,
							MADQLDecimalSubFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_mul", 2, SQLITE_UTF8, NULL,
							MADQLDecimalMulFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_div", 2, SQLITE_UTF8, NULL,
							MADQLDecimalDivFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_neg", 1, SQLITE_UTF8, NULL,
							MADQLDecimalNegFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_compare", 2, SQLITE_UTF8, NULL,
							MADQLDecimalCompareFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_add", 2, SQLITE_UTF8, NULL,
							MADQLIntegerAddFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_sub", 2, SQLITE_UTF8, NULL,
							MADQLIntegerSubFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_mul", 2, SQLITE_UTF8, NULL,
							MADQLIntegerMulFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_neg", 1, SQLITE_UTF8, NULL,
							MADQLIntegerNegFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_like", 2, SQLITE_UTF8, NULL,
							MADQLLikeFunc, NULL, NULL);
	sqlite3_create_collation(_sqlite, "mad_decimal", SQLITE_UTF8, NULL, MADQLDecimalCollation);
	[fileManager setAttributes: @{ NSFilePosixPermissions: @(0600) }
				  ofItemAtPath: _temporaryDatabasePath error: NULL];
	return YES;
}

- (void)closeLocalDatabase {
	if (_localInterruptMonitor != nil) {
		[_localInterruptMonitor stop];
		_localInterruptMonitor = nil;
	}
	if (_sqlite != NULL) {
		// Finalize any statement an interrupted path left behind: close_v2 keeps
		// the connection (and its file handle) alive for unfinalized statements,
		// which on Windows prevents the workspace directory from being removed.
		sqlite3_stmt *statement = sqlite3_next_stmt(_sqlite, NULL);
		while (statement != NULL) {
			sqlite3_finalize(statement);
			statement = sqlite3_next_stmt(_sqlite, NULL);
		}
		sqlite3_close(_sqlite);
		_sqlite = NULL;
	}
	if (_temporaryDatabasePath.length > 0) {
		// GNUstep's removeItemAtPath does not remove a non-empty directory on
		// Windows, so remove the database file before its workspace directory.
		[[NSFileManager defaultManager] removeItemAtPath: _temporaryDatabasePath error: NULL];
	}
	if (_temporaryDirectory.length > 0) {
		[[NSFileManager defaultManager] removeItemAtPath: _temporaryDirectory error: NULL];
		_temporaryDirectory = nil;
		_temporaryDatabasePath = nil;
	}
}

#pragma mark - Source sessions

- (MADQLSourceSession *)sessionForSource:(MADQLSourceDescriptor *)descriptor
								  nodeID:(NSString *)nodeID
								   error:(NSError **)error {
	NSString *sourceName = [self executionNameForDescriptor: descriptor] ?: descriptor.logicalName ?: @"";
	MADQLSourceSession *session = sourceName.length > 0 ? _sessions[sourceName] : nil;
	if (session != nil) return session;
	if (_provider == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
									[NSString stringWithFormat: @"The source '%@' has no connection provider.",
									 descriptor.logicalName],
									@"connect", descriptor.logicalName, nodeID, nil);
		}
		return nil;
	}
	MADCredential *credential = nil;
	if (descriptor.requiresCredentials) {
		NSError *credentialError = nil;
		credential = [_provider credentialForSource: descriptor error: &credentialError];
		if (credential == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorCredential, @"E_CREDENTIAL",
										[NSString stringWithFormat: @"The source '%@' needs credentials and none were supplied.",
										 descriptor.logicalName],
										@"credential", descriptor.logicalName, nodeID, nil);
			}
			return nil;
		}
	}
	NSError *connectionError = nil;
	MADDatabaseConnection *connection = [_provider connectionForSource: descriptor error: &connectionError];
	if (connection == nil) {
		if (connectionError != nil && [connectionError.domain isEqualToString: MADQLErrorDomain]) {
			if (error) *error = connectionError;
			return nil;
		}
		if (error) {
			*error = connectionError != nil
				? MADQLErrorWithConnectionFailure(connectionError, descriptor.logicalName)
				: MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
								 [NSString stringWithFormat: @"The source '%@' could not be opened.", descriptor.logicalName],
								 @"connect", descriptor.logicalName, nodeID, nil);
		}
		return nil;
	}
	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
									[NSString stringWithFormat: @"This build has no %@ driver.", descriptor.driverToken],
									@"connect", descriptor.logicalName, nodeID, nil);
		}
		return nil;
	}
	// The SQLite driver polls this check and interrupts the running statement;
	// drivers without an in-flight hook inherit MADDatabase's no-op and stop only
	// at statement boundaries in the executor.
	__weak MADQLExecutor *weakSelf = self;
	if ([database respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		[database setQueryCancellationCheck: ^BOOL {
			MADQLExecutor *strongSelf = weakSelf;
			return strongSelf != nil && [strongSelf operationWasCancelled];
		}];
	}
	NSError *connectFailure = nil;
	id dbconn = [database connectWithConnection: connection credentals: credential connectionError: &connectFailure];
	if (dbconn == nil) {
		if (error) *error = MADQLErrorWithConnectionFailure(connectFailure, descriptor.logicalName);
		return nil;
	}
	session = [[MADQLSourceSession alloc] init];
	session.source = descriptor;
	session.database = database;
	session.connection = dbconn;
	if (![descriptor.driverToken isEqualToString: @"sqlserver"] && sourceName.length > 0) {
		_sessions[sourceName] = session;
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

#pragma mark - Node execution

- (NSString *)sourceNameForNode:(MADQLBoundNode *)node {
	if (node.sourceName.length > 0) return node.sourceName;
	for (MADQLBoundInput *input in node.inputs) {
		if (input.sourceName.length > 0) return input.sourceName;
	}
	return nil;
}

- (MADQLSourceDescriptor *)descriptorForSourceNode:(MADQLBoundNode *)node error:(NSError **)error {
	NSString *sourceName = [self sourceNameForNode: node];
	if (sourceName.length == 0) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorBinding, @"E_BINDING",
									[NSString stringWithFormat: @"The node '%@' does not name a bound source.", node.name],
									@"execute", nil, node.nodeID, @"missing_source");
		}
		return nil;
	}
	MADQLSourceDescriptor *descriptor = [self descriptorForSourceName: sourceName];
	if (descriptor == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorBinding, @"E_BINDING",
									[NSString stringWithFormat: @"The source '%@' has no binding.", sourceName],
									@"execute", sourceName, node.nodeID, @"missing_source");
		}
		return nil;
	}
	return descriptor;
}

- (BOOL)relationTreeHasFullJoin:(MADQLRelation *)relation {
	if (relation == nil || relation.kind != MADQLRelationKindJoin) return NO;
	if (relation.joinType == MADQLJoinTypeFull) return YES;
	return [self relationTreeHasFullJoin: relation.left] || [self relationTreeHasFullJoin: relation.right];
}

- (NSArray<MADQLRelation *> *)leafRelationsForRelation:(MADQLRelation *)relation {
	NSMutableArray<MADQLRelation *> *leaves = [NSMutableArray array];
	NSMutableArray<MADQLRelation *> *stack = [NSMutableArray array];
	if (relation != nil) [stack addObject: relation];
	while (stack.count > 0) {
		MADQLRelation *current = stack.lastObject;
		[stack removeLastObject];
		if (current.kind == MADQLRelationKindJoin) {
			if (current.right != nil) [stack addObject: current.right];
			if (current.left != nil) [stack addObject: current.left];
		} else {
			[leaves addObject: current];
		}
	}
	return leaves;
}

- (BOOL)validateSourceNode:(MADQLBoundNode *)node error:(NSError **)error {
	MADQLSourceDescriptor *descriptor = [self descriptorForSourceNode: node error: error];
	if (descriptor == nil) return NO;
	if (node.kind == MADQLBoundNodeKindSyntheticScan) {
		if (node.physicalPathComponents.count == 0 && node.physicalTableName.length == 0) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"A synthetic scan does not name a physical table.", @"execute", descriptor.logicalName, node.nodeID, nil);
			}
			return NO;
		}
		return YES;
	}
	if (node.kind == MADQLBoundNodeKindSourceLocal) {
		if (node.query == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"A source-local node has no SELECT query.", @"execute", descriptor.logicalName, node.nodeID, nil);
			}
			return NO;
		}
		NSArray<MADQLRelation *> *leaves = [self leafRelationsForRelation: node.query.fromRelation];
		for (MADQLRelation *leaf in leaves) {
			if (leaf.kind != MADQLRelationKindTable) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											@"A source-local node contains a derived relation.", @"execute",
											descriptor.logicalName, node.nodeID, nil);
				}
				return NO;
			}
		}
		if (descriptor.family == MADQLDriverFamilyMySQL &&
			[self relationTreeHasFullJoin: node.query.fromRelation]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										@"MySQL has no FULL JOIN; use LEFT JOIN or a composing query.",
										@"execute", descriptor.logicalName, node.nodeID, @"unsupported_join");
			}
			return NO;
		}
		NSArray<MADQLBoundOrderKey *> *orderKeys = [self effectiveOrderKeysForNode: node];
		if (orderKeys.count > 0 &&
			![descriptor.driverToken isEqualToString: @"sqlite3"] &&
			![descriptor.driverToken isEqualToString: @"postgres"]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										@"A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
										@"execute", descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
			}
			return NO;
		}
	}
	return YES;
}

- (BOOL)executeNode:(MADQLBoundNode *)node error:(NSError **)error {
	if (node.kind == MADQLBoundNodeKindLocal) {
		return [self executeLocalNode: node error: error];
	}
	if (node.kind == MADQLBoundNodeKindSyntheticScan ||
		node.kind == MADQLBoundNodeKindSourceLocal) {
		return [self executeSourceNode: node error: error];
	}
	if (error) {
		*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
								[NSString stringWithFormat: @"The node '%@' has an unknown kind.", node.name],
								@"execute", nil, node.nodeID, nil);
	}
	return NO;
}

- (BOOL)executeSourceNode:(MADQLBoundNode *)node error:(NSError **)error {
	if (![self validateSourceNode: node error: error]) return NO;
	MADQLSourceDescriptor *descriptor = [self descriptorForSourceNode: node error: error];
	if (descriptor == nil) return NO;
	if ([self operationWasCancelled]) {
		if (error) *error = [self cancellationError];
		return NO;
	}
	MADQLSourceSession *session = [self sessionForSource: descriptor nodeID: node.nodeID error: error];
	if (session == nil) return NO;
	NSString *sql = [self sourceSQLForNode: node descriptor: descriptor database: session.database
								connection: session.connection phase: @"execute" error: error];
	if (sql == nil) return NO;
	if ([self operationWasCancelled]) {
		if (error) *error = [self cancellationError];
		return NO;
	}

	NSUInteger expectedSourceColumns = node.outputs.count;
	if (node.kind == MADQLBoundNodeKindSyntheticScan && expectedSourceColumns == 0) expectedSourceColumns = 1;
	NSMutableArray<NSString *> *fieldKeys = [NSMutableArray arrayWithCapacity: expectedSourceColumns];
	for (NSUInteger i = 0; i < expectedSourceColumns; i++) {
		[fieldKeys addObject: [NSString stringWithFormat: @"o%lu", (unsigned long)i]];
	}
	MADDataTableVirtual *table = [[MADDataTableVirtual alloc] initWithNumberOfColumns: expectedSourceColumns];
	NSError *executeError = nil;
	BOOL ok = [session.database executeSQL: sql
								 fieldKeys: fieldKeys
							  onConnection: session.connection
						   intoResultTable: table
								 withError: &executeError];
	if (!ok) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else if (error) {
			*error = MADQLSourceQueryError(executeError, descriptor.logicalName, node.nodeID);
		}
		return NO;
	}
	if ([self operationWasCancelled]) {
		if (error) *error = [self cancellationError];
		return NO;
	}
	if (table.numberOfRows > _maximumRows) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
									[NSString stringWithFormat: @"The source '%@' returned more than %lu rows.",
									 descriptor.logicalName, (unsigned long)_maximumRows],
									@"execute", descriptor.logicalName, node.nodeID, @"budget_exceeded");
		}
		return NO;
	}
	if (table.columnKeys.count != expectedSourceColumns) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
									[NSString stringWithFormat: @"The source '%@' returned %lu columns for %lu outputs.",
									 descriptor.logicalName,
									 (unsigned long)table.columnKeys.count, (unsigned long)expectedSourceColumns],
									@"execute", descriptor.logicalName, node.nodeID, nil);
		}
		return NO;
	}
	// Some drivers (notably MySQL with extended names) key the returned
	// columns and row dictionaries by the result's actual column names rather
	// than the requested fieldKeys.  Use the table's columnKeys consistently
	// for metadata and row lookup.
	NSArray<NSString *> *resultKeys = table.columnKeys;
	NSArray<MADQueryColumn *> *columns = [self resolvedColumnsForSourceTable: table
																		node: node
																  fieldKeys: resultKeys
																	  error: error];
	if (columns == nil) return NO;
	NSArray<NSArray *> *rows = [self normalizedSourceRowsForTable: table
															 node: node
														fieldKeys: resultKeys
														  columns: columns
													   sourceName: descriptor.logicalName
															error: error];
	if (rows == nil) return NO;
	_sourceRowCount += rows.count;
	if (_sourceRowCount > _maximumRows) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
									@"The sources returned more rows than the configured ceiling.",
									@"execute", descriptor.logicalName, node.nodeID, @"budget_exceeded");
		}
		return NO;
	}
	if (![self materializeRows: rows forNode: node columns: columns error: error]) return NO;
	[self registerResolvedColumns: columns forNode: node];
	if (node.isRoot || [node.nodeID isEqualToString: self.boundStatement.rootNodeID]) _rootRows = rows;
	[self appendTraceRecordForNode: node
						sourceName: descriptor.logicalName
						 sourceSQL: sql
					   sourceReads: 1
				  rowsMaterialized: rows.count];
	return YES;
}

#pragma mark - Source table result metadata and rows

- (NSArray<MADQueryColumn *> *)resolvedColumnsForSourceTable:(MADDataTable *)table
														node:(MADQLBoundNode *)node
												  fieldKeys:(NSArray<NSString *> *)fieldKeys
													  error:(NSError **)error {
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray arrayWithCapacity: node.outputs.count];
	for (NSUInteger index = 0; index < node.outputs.count; index++) {
		MADQLBoundOutput *output = node.outputs[index];
		NSString *fieldKey = fieldKeys[index];
		MADDataColumn *dataColumn = table.columns[fieldKey];
		MADQueryValueKind kind = output.kind;
		if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
			kind = dataColumn != nil ? MADQLKindForColumnType(dataColumn.type) : MADQueryValueKindUnknown;
			if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
				NSString *key = table.columnKeys.count > index ? table.columnKeys[index] : fieldKey;
				for (NSUInteger r = 0; r < table.numberOfRows; r++) {
					id rowObject = [table objectAtRow: r];
					if (![rowObject isKindOfClass: [NSDictionary class]]) continue;
					id raw = ((NSDictionary *)rowObject)[key];
					if (raw == nil || [raw isKindOfClass: [NSNull class]]) continue;
					kind = MADQLKindForValue(raw);
					break;
				}
			}
		}
		int16_t scale = output.scale;
		if (kind == MADQueryValueKindNumber) {
			if (scale <= 0 && dataColumn != nil && dataColumn.dataPercision > 0) {
				if (dataColumn.dataPercision > 38) {
					if (error) {
						*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												[NSString stringWithFormat: @"The decimal scale for output '%@' exceeds 38.", output.key],
												@"execute", node.sourceName, node.nodeID, @"numeric_loss");
					}
					return nil;
				}
				scale = (int16_t)dataColumn.dataPercision;
			}
			if (scale < 0) scale = 0;
		} else {
			scale = 0;
		}
		NSString *columnName = output.name.length > 0 ? output.name : output.key;
		[columns addObject: [[MADQueryColumn alloc] initWithKey: output.key
														 name: columnName
														 kind: kind
														scale: scale]];
	}
	return columns;
}

- (NSArray<NSArray *> *)normalizedSourceRowsForTable:(MADDataTable *)table
												node:(MADQLBoundNode *)node
											fieldKeys:(NSArray<NSString *> *)fieldKeys
											  columns:(NSArray<MADQueryColumn *> *)columns
										   sourceName:(NSString *)sourceName
												error:(NSError **)error {
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: table.numberOfRows];
	for (NSUInteger r = 0; r < table.numberOfRows; r++) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
			return nil;
		}
		id rowObject = [table objectAtRow: r];
		if (![rowObject isKindOfClass: [NSDictionary class]]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
										[NSString stringWithFormat: @"The source '%@' returned a malformed row.", sourceName],
										@"execute", sourceName, node.nodeID, nil);
			}
			return nil;
		}
		NSDictionary *row = rowObject;
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			id raw = row[fieldKeys[c]];
			NSString *normalizationFailure = nil;
			id value = MADQLNormalizedValue(raw, column.kind, column.scale, &normalizationFailure);
			if (value == nil) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
											[NSString stringWithFormat:
											 @"The source '%@' returned %@ for the output '%@'.",
											 sourceName, normalizationFailure ?: @"an unrepresentable value", column.key],
											@"execute", sourceName, node.nodeID, @"numeric_loss");
				}
				return nil;
			}
			[values addObject: value];
			_receivedBytes += MADQLApproximateBytesForValue(value);
			if (_maximumBytes > 0 && _receivedBytes > _maximumBytes) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
											@"The result exceeded the received-byte ceiling.",
											@"execute", sourceName, node.nodeID, @"budget_exceeded");
				}
				return nil;
			}
		}
		[rows addObject: values];
	}
	return rows;
}

#pragma mark - Source SQL generation

- (nullable NSString *)quotedTablePathForComponents:(NSArray<NSString *> *)components
											 database:(MADDatabase *)database {
	if (components.count == 0 || database == nil) return nil;
	NSMutableArray<NSString *> *quoted = [NSMutableArray arrayWithCapacity: components.count];
	for (NSString *component in components) {
		NSString *safe = [database newSafeFieldIdentifier: component];
		if (safe.length == 0) return nil;
		[quoted addObject: safe];
	}
	return [quoted componentsJoinedByString: @"."];
}

- (NSArray<NSString *> *)tablePathComponentsForInput:(MADQLBoundInput *)input
												relation:(MADQLRelation *)relation
											 nodeSourceName:(NSString *)sourceName {
	if (input.physicalPathComponents.count > 0) return input.physicalPathComponents;
	if (input.tablePath.count > 0) {
		if (input.tablePath.count > 1 && sourceName.length > 0 &&
			[input.tablePath.firstObject isEqualToString: sourceName]) {
			return [input.tablePath subarrayWithRange: NSMakeRange(1, input.tablePath.count - 1)];
		}
		return input.tablePath;
	}
	if (relation.path.components.count > 0) {
		NSMutableArray<NSString *> *components = [NSMutableArray array];
		NSUInteger start = 0;
		if (relation.path.components.count > 1 && sourceName.length > 0 &&
			[relation.path.components.firstObject.text isEqualToString: sourceName]) {
			start = 1;
		}
		for (NSUInteger i = start; i < relation.path.components.count; i++) {
			[components addObject: relation.path.components[i].text];
		}
		return components;
	}
	return @[];
}

- (MADQLCompileContext *)sourceContextForNode:(MADQLBoundNode *)node
								   descriptor:(MADQLSourceDescriptor *)descriptor
									 database:(MADDatabase *)database
								   connection:(id)connection
										phase:(NSString *)phase {
	MADQLCompileContext *context = [[MADQLCompileContext alloc] init];
	context.local = NO;
	context.boundStatement = self.boundStatement;
	context.node = node;
	context.database = database;
	context.connection = connection;
	context.phase = phase ?: @"execute";
	context.driverToken = descriptor.driverToken ?: node.driverToken ?: @"";
	NSMutableDictionary *inputs = [NSMutableDictionary dictionary];
	for (MADQLBoundInput *input in node.inputs) {
		if (input.alias.length > 0) inputs[input.alias] = input;
	}
	context.inputsByAlias = inputs;
	context.sqlAliasByInputAlias = @{};
	context.columnsByInputAlias = @{};
	context.localTableByInputAlias = @{};
	context.leafInputByRelation = @{};
	context.outputColumnsByKey = @{};
	return context;
}

- (BOOL)assignSourceAliasesForNode:(MADQLBoundNode *)node
						   context:(MADQLCompileContext *)context
						descriptor:(MADQLSourceDescriptor *)descriptor
							 error:(NSError **)error {
	NSArray<MADQLRelation *> *leaves = [self leafRelationsForRelation: node.query.fromRelation];
	if (leaves.count == 0) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"A source-local query has no FROM input.", @"execute",
									descriptor.logicalName, node.nodeID, nil);
		}
		return NO;
	}
	NSMutableDictionary<NSString *, NSString *> *sqlAliases = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSValue *, MADQLBoundInput *> *leafInputs = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *usedAliases = [NSMutableSet set];
	NSUInteger fallbackInputIndex = 0;
	for (NSUInteger i = 0; i < leaves.count; i++) {
		MADQLRelation *leaf = leaves[i];
		if (leaf.kind != MADQLRelationKindTable) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"A source-local node contains a derived relation.", @"execute",
										descriptor.logicalName, node.nodeID, nil);
			}
			return NO;
		}
		NSString *aliasKey = leaf.effectiveAlias;
		if (aliasKey.length == 0 && leaf.alias != nil) aliasKey = leaf.alias.text;
		MADQLBoundInput *input = nil;
		if (aliasKey.length > 0) input = MADQLLookupName(context.inputsByAlias, aliasKey, NULL);
		if (input == nil) {
			while (fallbackInputIndex < node.inputs.count &&
				   [usedAliases containsObject: node.inputs[fallbackInputIndex].alias]) {
				fallbackInputIndex++;
			}
			if (fallbackInputIndex < node.inputs.count) input = node.inputs[fallbackInputIndex++];
		}
		if (input == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorBinding, @"E_BINDING",
										[NSString stringWithFormat: @"The relation '%@' has no bound input.",
										 aliasKey ?: @"?"],
										@"execute", descriptor.logicalName, node.nodeID, @"missing_input");
			}
			return NO;
		}
		if ([usedAliases containsObject: input.alias]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"The input '%@' appears twice in a join tree.", input.alias],
										@"execute", descriptor.logicalName, node.nodeID, nil);
			}
			return NO;
		}
		[usedAliases addObject: input.alias];
		sqlAliases[input.alias] = [NSString stringWithFormat: @"t%lu", (unsigned long)i];
		leafInputs[[NSValue valueWithPointer: (__bridge const void *)leaf]] = input;
	}
	context.sqlAliasByInputAlias = sqlAliases;
	context.leafInputByRelation = leafInputs;
	return YES;
}

- (NSString *)sourceRelationSQLForRelation:(MADQLRelation *)current
								   context:(MADQLCompileContext *)context
								   failure:(NSString **)outFailure {
	if (current == nil) return nil;
	if (current.kind == MADQLRelationKindJoin) {
		NSString *leftSQL = [self sourceRelationSQLForRelation: current.left context: context failure: outFailure];
		if (leftSQL == nil) return nil;
		NSString *rightSQL = [self sourceRelationSQLForRelation: current.right context: context failure: outFailure];
		if (rightSQL == nil) return nil;
		if (current.right.kind == MADQLRelationKindJoin && !current.right.explicitParentheses) {
			rightSQL = [NSString stringWithFormat: @"(%@)", rightSQL];
		}
		NSString *onSQL = [self compileSourceExpression: current.onExpression context: context];
		if (onSQL == nil) {
			if (outFailure != NULL) *outFailure = @"Could not compile a source join condition.";
			return nil;
		}
		NSString *sql = [NSString stringWithFormat: @"%@ %@ %@ ON %@",
						 leftSQL, MADQLStringForJoinSQL(current.joinType), rightSQL, onSQL];
		if (current.explicitParentheses) sql = [NSString stringWithFormat: @"(%@)", sql];
		return sql;
	}
	MADQLBoundInput *input = context.leafInputByRelation[[NSValue valueWithPointer: (__bridge const void *)current]];
	if (input == nil) {
		if (outFailure != NULL) *outFailure = @"A relation leaf has no bound input.";
		return nil;
	}
	NSString *alias = context.sqlAliasByInputAlias[input.alias];
	if (alias.length == 0) {
		if (outFailure != NULL) *outFailure = @"A relation input has no SQL alias.";
		return nil;
	}
	NSArray<NSString *> *components = [self tablePathComponentsForInput: input
															   relation: current
														nodeSourceName: context.node.sourceName ?: [self sourceNameForNode: context.node]];
	NSString *tableSQL = [self quotedTablePathForComponents: components database: context.database];
	if (tableSQL.length == 0) {
		if (outFailure != NULL) *outFailure = @"A table input has no usable physical path.";
		return nil;
	}
	return [NSString stringWithFormat: @"%@ AS %@", tableSQL, [context.database newSafeIdentifier: alias]];
}

- (NSString *)sourceRelationSQLForContext:(MADQLCompileContext *)context
									error:(NSError **)error {
	MADQLRelation *relation = context.node.query.fromRelation;
	if (relation == nil) return nil;
	NSString *failureMessage = nil;
	NSString *sql = [self sourceRelationSQLForRelation: relation context: context failure: &failureMessage];
	if (sql == nil) {
		if (error) *error = context.error ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
															failureMessage ?: @"Could not build the source FROM clause.",
															context.phase, context.node.sourceName, context.node.nodeID, nil);
		return nil;
	}
	return sql;
}

- (NSString *)sourceLiteralSQLForLiteral:(MADQLLiteralKind)kind
									 text:(NSString *)text
								boolean:(BOOL)booleanValue
								context:(MADQLCompileContext *)context
								  error:(NSError **)error {
	switch (kind) {
		case MADQLLiteralKindNull:
			return @"NULL";
		case MADQLLiteralKindInteger:
			if (!MADQLNumericLiteralSyntaxIsValid(text ?: @"", YES)) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											@"An integer literal is malformed.", context.phase,
											context.node.sourceName, context.node.nodeID, nil);
				}
				return nil;
			}
			return text;
		case MADQLLiteralKindDecimal: {
			if (!MADQLNumericLiteralSyntaxIsValid(text ?: @"", NO)) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
											@"A decimal literal is malformed.", context.phase,
											context.node.sourceName, context.node.nodeID, @"numeric_loss");
				}
				return nil;
			}
			NSString *failure = nil;
			if (!MADQLDecimalParseString(text, NULL, NULL, NULL, &failure)) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
											failure ?: @"A decimal literal is not representable.", context.phase,
											context.node.sourceName, context.node.nodeID, @"numeric_loss");
				}
				return nil;
			}
			return text;
		}
		case MADQLLiteralKindBoolean:
			if ([context.driverToken isEqualToString: @"postgres"]) return booleanValue ? @"TRUE" : @"FALSE";
			return booleanValue ? @"1" : @"0";
		case MADQLLiteralKindString:
		case MADQLLiteralKindDate:
		case MADQLLiteralKindTime:
		case MADQLLiteralKindTimestamp:
		case MADQLLiteralKindTimestamptz:
			return [context.database newSafeLiteral: text ?: @"" onConnection: context.connection];
	}
	return @"NULL";
}

- (NSString *)localLiteralSQLForLiteral:(MADQLLiteralKind)kind
								   text:(NSString *)text
								boolean:(BOOL)booleanValue
								context:(MADQLCompileContext *)context {
	switch (kind) {
		case MADQLLiteralKindNull:
			return @"NULL";
		case MADQLLiteralKindInteger: {
			if (!MADQLNumericLiteralSyntaxIsValid(text ?: @"", YES)) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An integer literal is malformed." reason: nil];
				return nil;
			}
			NSString *unsignedText = text;
			if ([unsignedText hasPrefix: @"+"]) unsignedText = [unsignedText substringFromIndex: 1];
			long long parsed = 0;
			if (MADQLStrictInteger(unsignedText, &parsed)) return unsignedText;
			NSString *failure = nil;
			if (!MADQLDecimalParseString(unsignedText, NULL, NULL, NULL, &failure)) {
				[self context: context setErrorCode: MADQLErrorUnrepresentable diagnostic: @"E_UNREPRESENTABLE"
						 detail: failure ?: @"An integer literal is not representable." reason: @"numeric_loss"];
				return nil;
			}
			return MADQLSQLiteLiteral(unsignedText);
		}
		case MADQLLiteralKindDecimal: {
			if (!MADQLNumericLiteralSyntaxIsValid(text ?: @"", NO)) {
				[self context: context setErrorCode: MADQLErrorUnrepresentable diagnostic: @"E_UNREPRESENTABLE"
						 detail: @"A decimal literal is malformed." reason: @"numeric_loss"];
				return nil;
			}
			NSString *failure = nil;
			if (!MADQLDecimalParseString(text, NULL, NULL, NULL, &failure)) {
				[self context: context setErrorCode: MADQLErrorUnrepresentable diagnostic: @"E_UNREPRESENTABLE"
						 detail: failure ?: @"A decimal literal is not representable." reason: @"numeric_loss"];
				return nil;
			}
			return MADQLSQLiteLiteral(text);
		}
		case MADQLLiteralKindBoolean:
			return booleanValue ? @"1" : @"0";
		case MADQLLiteralKindString:
		case MADQLLiteralKindDate:
		case MADQLLiteralKindTime:
		case MADQLLiteralKindTimestamp:
		case MADQLLiteralKindTimestamptz:
			return MADQLSQLiteLiteral(text ?: @"");
	}
	return @"NULL";
}

- (NSString *)sourceSQLForNode:(MADQLBoundNode *)node
					descriptor:(MADQLSourceDescriptor *)descriptor
					  database:(MADDatabase *)database
					connection:(id)connection
						 phase:(NSString *)phase
						 error:(NSError **)error {
	if (database == nil) return nil;
	if (node.kind == MADQLBoundNodeKindSyntheticScan) {
		NSMutableArray<NSString *> *projections = [NSMutableArray array];
		for (NSUInteger i = 0; i < node.outputs.count; i++) {
			MADQLBoundOutput *output = node.outputs[i];
			NSString *fieldName = output.sourceFieldName ?: output.sourceField ?: output.key;
			NSString *fieldSQL = [database newSafeFieldIdentifier: fieldName];
			NSString *aliasSQL = [database newSafeIdentifier: [NSString stringWithFormat: @"o%lu", (unsigned long)i]];
			[projections addObject: [NSString stringWithFormat: @"%@ AS %@", fieldSQL, aliasSQL]];
		}
		if (projections.count == 0) {
			// COUNT(*) alone references no fields; keep one row per physical row.
			[projections addObject: [NSString stringWithFormat: @"1 AS %@",
									 [database newSafeIdentifier: @"o0"]]];
		}
		NSArray<NSString *> *components = node.physicalPathComponents;
		if (components.count == 0 && node.physicalTableName.length > 0) components = @[ node.physicalTableName ];
		NSString *tableSQL = [self quotedTablePathForComponents: components database: database];
		if (tableSQL.length == 0) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"Could not build a synthetic scan statement.", phase,
										node.sourceName, node.nodeID, nil);
			}
			return nil;
		}
		NSString *aliasSQL = [database newSafeIdentifier: @"t0"];
		NSString *selectPart = [database selectPart];
		NSString *limit = @"";
		if ([self effectiveMaximumRows] > 0) {
			NSUInteger maxRows = [self effectiveMaximumRows];
			NSUInteger cap = maxRows == NSUIntegerMax ? NSUIntegerMax : maxRows + 1;
			if ([descriptor.driverToken isEqualToString: @"sqlserver"]) {
				selectPart = [database selectPartWithLimitedResults: cap];
			} else {
				NSString *clause = [database sqlLimitClause: cap];
				if (clause.length > 0) limit = clause;
			}
		}
		return [NSString stringWithFormat: @"%@ %@\nFROM\n%@ AS %@%@;",
				selectPart, [projections componentsJoinedByString: @",\n"], tableSQL, aliasSQL, limit];
	}
	if (node.kind == MADQLBoundNodeKindSourceLocal) {
		MADQLCompileContext *context = [self sourceContextForNode: node descriptor: descriptor
														database: database connection: connection phase: phase];
		NSError *aliasError = nil;
		if (![self assignSourceAliasesForNode: node context: context descriptor: descriptor error: &aliasError]) {
			if (error) *error = aliasError;
			return nil;
		}
		NSMutableArray<NSString *> *projections = [NSMutableArray array];
		for (NSUInteger i = 0; i < node.outputs.count; i++) {
			MADQLBoundOutput *output = node.outputs[i];
			MADQLExpression *expression = output.expression;
			if (expression == nil && output.sourceAlias.length > 0) {
				MADQLExpression *synthetic = [[MADQLExpression alloc] init];
				synthetic.kind = MADQLExpressionKindReference;
				synthetic.referenceBindingKind = MADQLReferenceBindingKindInputField;
				synthetic.boundInputAlias = output.sourceAlias;
				synthetic.boundFieldName = output.sourceField ?: output.key;
				expression = synthetic;
			}
			if (expression == nil) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											[NSString stringWithFormat: @"The output '%@' has no expression.", output.key],
											phase, node.sourceName, node.nodeID, nil);
				}
				return nil;
			}
			NSString *expressionSQL = [self compileSourceExpression: expression context: context];
			if (expressionSQL == nil) {
				if (error) *error = context.error ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
																   @"Could not compile a source output expression.",
																   phase, node.sourceName, node.nodeID, nil);
				return nil;
			}
			NSString *aliasSQL = [database newSafeIdentifier: [NSString stringWithFormat: @"o%lu", (unsigned long)i]];
			[projections addObject: [NSString stringWithFormat: @"%@ AS %@", expressionSQL, aliasSQL]];
		}
		NSString *fromSQL = [self sourceRelationSQLForContext: context error: error];
		if (fromSQL == nil) return nil;
		NSMutableString *sql = [NSMutableString string];
		NSString *selectPart = [database selectPart];
		NSString *limit = @"";
		if ([self effectiveMaximumRows] > 0) {
			NSUInteger maxRows = [self effectiveMaximumRows];
			NSUInteger cap = maxRows == NSUIntegerMax ? NSUIntegerMax : maxRows + 1;
			if ([descriptor.driverToken isEqualToString: @"sqlserver"]) {
				selectPart = [database selectPartWithLimitedResults: cap];
			} else {
				NSString *clause = [database sqlLimitClause: cap];
				if (clause.length > 0) limit = clause;
			}
		}
		BOOL distinct = node.distinct || node.query.distinct;
		if (distinct) {
			NSRange selectRange = [selectPart rangeOfString: @"SELECT"];
			if (selectRange.location != NSNotFound) {
				selectPart = [selectPart stringByReplacingCharactersInRange: selectRange withString: @"SELECT DISTINCT"];
			}
		}
		[sql appendFormat: @"%@ %@\nFROM\n%@", selectPart, [projections componentsJoinedByString: @",\n"], fromSQL];
		if (node.query.whereExpression != nil) {
			NSString *whereSQL = [self compileSourceExpression: node.query.whereExpression context: context];
			if (whereSQL == nil) {
				if (error) *error = context.error ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
																   @"Could not compile the source WHERE clause.",
																   phase, node.sourceName, node.nodeID, nil);
				return nil;
			}
			[sql appendFormat: @"\nWHERE %@", whereSQL];
		}
		if (node.query.groupByExpressions.count > 0) {
			NSMutableArray<NSString *> *groups = [NSMutableArray array];
			for (MADQLExpression *expression in node.query.groupByExpressions) {
				NSString *groupSQL = [self compileSourceExpression: expression context: context];
				if (groupSQL == nil) {
					if (error) *error = context.error;
					return nil;
				}
				[groups addObject: groupSQL];
			}
			[sql appendFormat: @"\nGROUP BY %@", [groups componentsJoinedByString: @", "]];
		}
		if (node.query.havingExpression != nil) {
			NSString *havingSQL = [self compileSourceExpression: node.query.havingExpression context: context];
			if (havingSQL == nil) {
				if (error) *error = context.error;
				return nil;
			}
			[sql appendFormat: @"\nHAVING %@", havingSQL];
		}
		NSString *orderSQL = [self sourceOrderTermsForNode: node context: context descriptor: descriptor error: error];
		if (orderSQL == nil) return nil;
		if (orderSQL.length > 0) [sql appendFormat: @"\nORDER BY %@", orderSQL];
		[sql appendString: limit];
		[sql appendString: @";"];
		return sql;
	}
	return nil;
}

#pragma mark - Local SQL generation

- (MADQLCompileContext *)localContextForNode:(MADQLBoundNode *)node error:(NSError **)error {
	MADQLCompileContext *context = [[MADQLCompileContext alloc] init];
	context.local = YES;
	context.boundStatement = self.boundStatement;
	context.node = node;
	context.phase = @"execute";
	context.inputsByAlias = @{};
	context.sqlAliasByInputAlias = @{};
	context.columnsByInputAlias = @{};
	context.localTableByInputAlias = @{};
	context.leafInputByRelation = @{};
	context.outputColumnsByKey = @{};
	NSMutableDictionary *inputs = [NSMutableDictionary dictionary];
	for (MADQLBoundInput *input in node.inputs) {
		if (input.alias.length > 0) inputs[input.alias] = input;
	}
	context.inputsByAlias = inputs;
	return context;
}

- (BOOL)resolveInputsForLocalNode:(MADQLBoundNode *)node
						  context:(MADQLCompileContext *)context
							error:(NSError **)error {
	NSMutableDictionary *columnsByAlias = [NSMutableDictionary dictionary];
	NSMutableDictionary *localTables = [NSMutableDictionary dictionary];
	for (MADQLBoundInput *input in node.inputs) {
		NSString *upstreamID = input.upstreamNodeID;
		if (upstreamID.length == 0) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorReference, @"E_REFERENCE",
										[NSString stringWithFormat: @"The local input '%@' has no upstream node.", input.alias],
										context.phase, nil, node.nodeID, nil);
			}
			return NO;
		}
		NSString *tableName = _localTableByNodeID[upstreamID];
		NSArray<MADQueryColumn *> *upstreamColumns = _resolvedColumnsByNodeID[upstreamID];
		if (tableName.length == 0 || upstreamColumns == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorReference, @"E_REFERENCE",
										[NSString stringWithFormat: @"The local input '%@' has no materialized result.", input.alias],
										context.phase, nil, node.nodeID, nil);
			}
			return NO;
		}
		NSMutableDictionary<NSString *, MADQueryColumn *> *columnMap = [NSMutableDictionary dictionary];
		for (MADQueryColumn *column in upstreamColumns) {
			if (column.key != nil) columnMap[column.key] = column;
		}
		columnsByAlias[input.alias] = columnMap;
		localTables[input.alias] = tableName;
	}
	context.columnsByInputAlias = columnsByAlias;
	context.localTableByInputAlias = localTables;
	NSArray<MADQLRelation *> *leaves = [self leafRelationsForRelation: node.query.fromRelation];
	if (node.query.fromRelation != nil && leaves.count == 0) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"A local query has an empty FROM relation.", context.phase, nil, node.nodeID, nil);
		}
		return NO;
	}
	NSMutableDictionary *sqlAliases = [NSMutableDictionary dictionary];
	NSMutableDictionary *leafInputs = [NSMutableDictionary dictionary];
	NSMutableSet *usedAliases = [NSMutableSet set];
	NSUInteger fallbackInputIndex = 0;
	for (NSUInteger i = 0; i < leaves.count; i++) {
		MADQLRelation *leaf = leaves[i];
		NSString *aliasKey = leaf.effectiveAlias;
		if (aliasKey.length == 0 && leaf.alias != nil) aliasKey = leaf.alias.text;
		MADQLBoundInput *input = nil;
		if (aliasKey.length > 0) input = MADQLLookupName(context.inputsByAlias, aliasKey, NULL);
		if (input == nil) {
			while (fallbackInputIndex < node.inputs.count &&
				   [usedAliases containsObject: node.inputs[fallbackInputIndex].alias]) {
				fallbackInputIndex++;
			}
			if (fallbackInputIndex < node.inputs.count) input = node.inputs[fallbackInputIndex++];
		}
		if (input == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorBinding, @"E_BINDING",
										[NSString stringWithFormat: @"The relation '%@' has no bound input.",
										 aliasKey ?: @"?"],
										context.phase, nil, node.nodeID, @"missing_input");
			}
			return NO;
		}
		if ([usedAliases containsObject: input.alias]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"The input '%@' appears twice in a join tree.", input.alias],
										context.phase, nil, node.nodeID, nil);
			}
			return NO;
		}
		[usedAliases addObject: input.alias];
		sqlAliases[input.alias] = [NSString stringWithFormat: @"i%lu", (unsigned long)i];
		leafInputs[[NSValue valueWithPointer: (__bridge const void *)leaf]] = input;
	}
	context.sqlAliasByInputAlias = sqlAliases;
	context.leafInputByRelation = leafInputs;
	return YES;
}

- (NSString *)localRelationSQLForRelation:(MADQLRelation *)current
								  context:(MADQLCompileContext *)context
								  failure:(NSString **)outFailure {
	if (current == nil) return nil;
	if (current.kind == MADQLRelationKindJoin) {
		NSString *leftSQL = [self localRelationSQLForRelation: current.left context: context failure: outFailure];
		if (leftSQL == nil) return nil;
		NSString *rightSQL = [self localRelationSQLForRelation: current.right context: context failure: outFailure];
		if (rightSQL == nil) return nil;
		if (current.right.kind == MADQLRelationKindJoin && !current.right.explicitParentheses) {
			rightSQL = [NSString stringWithFormat: @"(%@)", rightSQL];
		}
		if (![self requireBooleanKindForExpression: current.onExpression context: context
											 detail: @"A JOIN ON condition"]) {
			if (outFailure != NULL) *outFailure = @"A JOIN ON condition must be boolean.";
			return nil;
		}
		NSString *onSQL = [self compileLocalExpression: current.onExpression context: context];
		if (onSQL == nil) {
			if (outFailure != NULL) *outFailure = @"Could not compile a local join condition.";
			return nil;
		}
		NSString *sql = [NSString stringWithFormat: @"%@ %@ %@ ON (%@)",
						 leftSQL, MADQLStringForJoinSQL(current.joinType), rightSQL, onSQL];
		if (current.explicitParentheses) sql = [NSString stringWithFormat: @"(%@)", sql];
		return sql;
	}
	MADQLBoundInput *input = context.leafInputByRelation[[NSValue valueWithPointer: (__bridge const void *)current]];
	if (input == nil) {
		if (outFailure != NULL) *outFailure = @"A relation leaf has no bound input.";
		return nil;
	}
	NSString *alias = context.sqlAliasByInputAlias[input.alias];
	NSString *tableName = context.localTableByInputAlias[input.alias];
	if (alias.length == 0 || tableName.length == 0) {
		if (outFailure != NULL) *outFailure = @"A local input has no materialized table.";
		return nil;
	}
	return [NSString stringWithFormat: @"%@ AS %@",
			MADQLSQLiteIdentifier(tableName), MADQLSQLiteIdentifier(alias)];
}

- (NSString *)localRelationSQLForContext:(MADQLCompileContext *)context error:(NSError **)error {
	MADQLRelation *relation = context.node.query.fromRelation;
	if (relation == nil) return nil;
	NSString *failureMessage = nil;
	NSString *sql = [self localRelationSQLForRelation: relation context: context failure: &failureMessage];
	if (sql == nil) {
		if (error) *error = context.error ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
															failureMessage ?: @"Could not build the local FROM clause.",
															context.phase, nil, context.node.nodeID, nil);
		return nil;
	}
	return sql;
}

- (void)context:(MADQLCompileContext *)context
   setErrorCode:(MADQLErrorCode)code
	  diagnostic:(NSString *)diagnostic
		 detail:(NSString *)message
		  reason:(NSString *)reason {
	if (context.error != nil) return;
	context.error = MADQLMakeError(code, diagnostic, message,
								   context.phase ?: @"execute",
								   context.node.sourceName, context.node.nodeID, reason);
}

- (BOOL)referenceForExpression:(MADQLExpression *)expression
					   context:(MADQLCompileContext *)context
				   isOutputKey:(BOOL *)outIsOutputKey
						 alias:(NSString * _Nullable * _Nullable)outAlias
						 field:(NSString * _Nullable * _Nullable)outField {
	NSString *alias = nil;
	NSString *field = nil;
	BOOL outputKey = NO;
	if (expression.referenceBindingKind == MADQLReferenceBindingKindOutputKey ||
		expression.boundOutputKey.length > 0) {
		outputKey = YES;
		field = expression.boundOutputKey;
		if (field.length == 0 && expression.name != nil && expression.name.componentCount == 1) {
			field = expression.name.components.firstObject.text;
		}
	} else {
		alias = expression.boundInputAlias;
		field = expression.boundFieldName;
		if ((alias.length == 0 || field.length == 0) && expression.name != nil) {
			NSArray<MADQLIdentifier *> *components = expression.name.components;
			if (components.count >= 2) {
				if (field.length == 0) field = components.lastObject.text;
				if (alias.length == 0) {
					NSString *foundAlias = nil;
					for (MADQLIdentifier *component in components) {
						if (component == components.lastObject) break;
						if (MADQLLookupName(context.inputsByAlias, component.text, NULL) != nil) {
							foundAlias = component.text;
							break;
						}
					}
					alias = foundAlias ?: components.firstObject.text;
				}
			} else if (components.count == 1) {
				if (field.length == 0) field = components.firstObject.text;
				if (alias.length == 0) {
					if (context.inputsByAlias.count == 1) {
						alias = context.inputsByAlias.allKeys.firstObject;
					} else {
						NSMutableArray<NSString *> *matches = [NSMutableArray array];
						for (NSString *inputAlias in context.columnsByInputAlias) {
							NSDictionary *columns = context.columnsByInputAlias[inputAlias];
							if (MADQLLookupName(columns, field, NULL) != nil) [matches addObject: inputAlias];
						}
						if (matches.count == 1) alias = matches.firstObject;
					}
				}
			}
		}
	}
	if (outIsOutputKey != NULL) *outIsOutputKey = outputKey;
	if (outAlias != NULL) *outAlias = alias;
	if (outField != NULL) *outField = field;
	return field.length > 0;
}

- (MADQueryColumn *)columnForInputAlias:(NSString *)alias
								  field:(NSString *)field
								context:(MADQLCompileContext *)context
							  actualKey:(NSString **)outActualKey {
	NSString *actualAlias = nil;
	MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, alias, &actualAlias);
	if (input == nil) return nil;
	NSDictionary *columns = context.columnsByInputAlias[input.alias];
	NSString *actualField = nil;
	MADQueryColumn *column = MADQLLookupName(columns, field, &actualField);
	if (outActualKey != NULL) *outActualKey = actualField ?: field;
	return column;
}

- (MADQueryColumn *)outputColumnForKey:(NSString *)key context:(MADQLCompileContext *)context {
	MADQueryColumn *column = context.outputColumnsByKey[key];
	if (column != nil) return column;
	for (MADQLBoundOutput *output in context.node.outputs) {
		if (MADQLASCIIFoldEqual(output.key, key)) {
			return context.outputColumnsByKey[output.key];
		}
	}
	return nil;
}

- (MADQueryValueKind)inferKindForExpression:(MADQLExpression *)expression
									  scale:(int16_t *)outScale
									context:(MADQLCompileContext *)context
									  depth:(NSUInteger)depth {
	if (outScale != NULL) *outScale = 0;
	if (expression == nil || depth > 64) return MADQueryValueKindUnknown;
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			BOOL outputKey = NO;
			NSString *alias = nil;
			NSString *field = nil;
			if (![self referenceForExpression: expression context: context isOutputKey: &outputKey
										alias: &alias field: &field]) {
				return MADQueryValueKindUnknown;
			}
			if (outputKey) {
				MADQueryColumn *column = [self outputColumnForKey: field context: context];
				if (column != nil) {
					if (outScale != NULL) *outScale = column.scale;
					return column.kind;
				}
				for (MADQLBoundOutput *output in context.node.outputs) {
					if (MADQLASCIIFoldEqual(output.key, field)) {
						if (outScale != NULL) *outScale = output.scale;
						return output.kind;
					}
				}
				return MADQueryValueKindUnknown;
			}
			MADQueryColumn *column = [self columnForInputAlias: alias field: field context: context actualKey: NULL];
			if (column != nil) {
				if (outScale != NULL) *outScale = column.scale;
				return column.kind;
			}
			return MADQueryValueKindUnknown;
		}
		case MADQLExpressionKindParameter: {
			MADQLStatement *statement = context.boundStatement.statement;
			for (MADQLParameterDeclaration *declaration in statement.parameters) {
				if (MADQLASCIIFoldEqual(declaration.name.text, expression.parameterName)) {
					int16_t scale = 0;
					MADQueryValueKind kind = MADQueryValueKindUnknown;
					switch (declaration.typeKind) {
						case MADQLParameterTypeKindInteger: kind = MADQueryValueKindInteger; break;
						case MADQLParameterTypeKindDecimal:
							kind = MADQueryValueKindNumber;
							scale = (int16_t)MIN(declaration.scale, (NSUInteger)38);
							break;
						case MADQLParameterTypeKindText: kind = MADQueryValueKindText; break;
						case MADQLParameterTypeKindBoolean: kind = MADQueryValueKindBoolean; break;
						case MADQLParameterTypeKindDate: kind = MADQueryValueKindDate; break;
						case MADQLParameterTypeKindTime: kind = MADQueryValueKindTime; break;
						case MADQLParameterTypeKindTimestamp:
						case MADQLParameterTypeKindTimestamptz: kind = MADQueryValueKindTimestamp; break;
					}
					if (outScale != NULL) *outScale = scale;
					return kind;
				}
			}
			return MADQueryValueKindUnknown;
		}
		case MADQLExpressionKindLiteral: {
			switch (expression.literalKind) {
				case MADQLLiteralKindNull: return MADQueryValueKindNull;
				case MADQLLiteralKindInteger: {
					NSString *text = expression.literalText ?: @"";
					NSString *unsignedText = [text hasPrefix: @"+"] ? [text substringFromIndex: 1] : text;
					long long parsed = 0;
					if (MADQLStrictInteger(unsignedText, &parsed)) return MADQueryValueKindInteger;
					return MADQueryValueKindNumber;
				}
				case MADQLLiteralKindDecimal: {
					NSInteger scale = 0;
					if (MADQLDecimalParseString(expression.literalText, NULL, &scale, NULL, NULL)) {
						if (outScale != NULL) *outScale = (int16_t)scale;
					}
					return MADQueryValueKindNumber;
				}
				case MADQLLiteralKindString: return MADQueryValueKindText;
				case MADQLLiteralKindBoolean: return MADQueryValueKindBoolean;
				case MADQLLiteralKindDate: return MADQueryValueKindDate;
				case MADQLLiteralKindTime: return MADQueryValueKindTime;
				case MADQLLiteralKindTimestamp:
				case MADQLLiteralKindTimestamptz: return MADQueryValueKindTimestamp;
			}
			return MADQueryValueKindUnknown;
		}
		case MADQLExpressionKindUnary: {
			if (expression.operation == MADQLExpressionOperatorUnaryMinus &&
				expression.operand.kind == MADQLExpressionKindLiteral &&
				expression.operand.literalKind == MADQLLiteralKindInteger) {
				NSString *text = expression.operand.literalText ?: @"";
				if ([text isEqualToString: @"9223372036854775808"]) return MADQueryValueKindInteger;
			}
			int16_t operandScale = 0;
			MADQueryValueKind operandKind = [self inferKindForExpression: expression.operand
																	scale: &operandScale context: context depth: depth + 1];
			if (outScale != NULL) *outScale = operandScale;
			return operandKind;
		}
		case MADQLExpressionKindBinary: {
			int16_t leftScale = 0;
			int16_t rightScale = 0;
			MADQueryValueKind leftKind = [self inferKindForExpression: expression.left
																scale: &leftScale context: context depth: depth + 1];
			MADQueryValueKind rightKind = [self inferKindForExpression: expression.right
																 scale: &rightScale context: context depth: depth + 1];
			if (leftKind == MADQueryValueKindNull) {
				leftKind = MADQueryValueKindUnknown;
				leftScale = 0;
			}
			if (rightKind == MADQueryValueKindNull) {
				rightKind = MADQueryValueKindUnknown;
				rightScale = 0;
			}
			if (leftKind == MADQueryValueKindUnknown && rightKind == MADQueryValueKindUnknown) {
				return MADQueryValueKindUnknown;
			}
			BOOL bothInteger = leftKind == MADQueryValueKindInteger && rightKind == MADQueryValueKindInteger;
			if (expression.operation == MADQLExpressionOperatorDivide) {
				if (outScale != NULL) *outScale = 6;
				return MADQueryValueKindNumber;
			}
			if (bothInteger) return MADQueryValueKindInteger;
			NSInteger scale = 0;
			if (expression.operation == MADQLExpressionOperatorMultiply) {
				scale = (NSInteger)leftScale + (NSInteger)rightScale;
			} else {
				scale = MAX((NSInteger)leftScale, (NSInteger)rightScale);
			}
			if (outScale != NULL) *outScale = (int16_t)MIN(scale, (NSInteger)38);
			return MADQueryValueKindNumber;
		}
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindLogical:
		case MADQLExpressionKindNot:
		case MADQLExpressionKindIsNull:
		case MADQLExpressionKindInList:
		case MADQLExpressionKindBetween:
		case MADQLExpressionKindLike:
			return MADQueryValueKindBoolean;
		case MADQLExpressionKindAggregate: {
			if (expression.aggregateKind == MADQLAggregateKindCount) return MADQueryValueKindInteger;
			int16_t operandScale = 0;
			MADQueryValueKind operandKind = [self inferKindForExpression: expression.operand
																	scale: &operandScale context: context depth: depth + 1];
			switch (expression.aggregateKind) {
				case MADQLAggregateKindCount:
					return MADQueryValueKindInteger;
				case MADQLAggregateKindSum:
					if (outScale != NULL) *outScale = operandKind == MADQueryValueKindNumber ? operandScale : 0;
					return MADQueryValueKindNumber;
				case MADQLAggregateKindAverage:
					if (outScale != NULL) *outScale = 6;
					return MADQueryValueKindNumber;
				case MADQLAggregateKindMin:
				case MADQLAggregateKindMax:
					if (outScale != NULL) *outScale = operandScale;
					return operandKind;
			}
			return MADQueryValueKindUnknown;
		}
		case MADQLExpressionKindCoalesce: {
			MADQueryValueKind combined = MADQueryValueKindUnknown;
			BOOL sawNumeric = NO;
			BOOL sawNumber = NO;
			BOOL allInteger = YES;
			int16_t maxScale = 0;
			for (MADQLExpression *argument in expression.arguments) {
				int16_t argumentScale = 0;
				MADQueryValueKind kind = [self inferKindForExpression: argument scale: &argumentScale
																context: context depth: depth + 1];
				if (kind == MADQueryValueKindNull || kind == MADQueryValueKindUnknown) continue;
				if (kind == MADQueryValueKindInteger || kind == MADQueryValueKindNumber) {
					sawNumeric = YES;
					if (kind == MADQueryValueKindNumber) { sawNumber = YES; maxScale = MAX(maxScale, argumentScale); }
					else { if (combined == MADQueryValueKindUnknown) combined = MADQueryValueKindInteger; }
				} else {
					if (combined == MADQueryValueKindUnknown) combined = kind;
					allInteger = NO;
				}
			}
			if (sawNumeric) {
				if (sawNumber) {
					if (outScale != NULL) *outScale = maxScale;
					return MADQueryValueKindNumber;
				}
				if (allInteger || combined == MADQueryValueKindUnknown) return MADQueryValueKindInteger;
				if (combined != MADQueryValueKindUnknown) {
					if (outScale != NULL) *outScale = maxScale;
					return combined;
				}
			}
			if (outScale != NULL) *outScale = maxScale;
			return combined;
		}
		case MADQLExpressionKindCase: {
			MADQueryValueKind combined = MADQueryValueKindUnknown;
			BOOL sawNumber = NO;
			int16_t maxScale = 0;
			NSMutableArray<MADQLExpression *> *results = [NSMutableArray array];
			for (NSUInteger i = 1; i < expression.arguments.count; i += 2) {
				[results addObject: expression.arguments[i]];
			}
			if (expression.elseExpression != nil) [results addObject: expression.elseExpression];
			for (MADQLExpression *resultExpression in results) {
				int16_t resultScale = 0;
				MADQueryValueKind kind = [self inferKindForExpression: resultExpression scale: &resultScale
																context: context depth: depth + 1];
				if (kind == MADQueryValueKindNull || kind == MADQueryValueKindUnknown) continue;
				if (kind == MADQueryValueKindNumber) { sawNumber = YES; maxScale = MAX(maxScale, resultScale); }
				if (combined == MADQueryValueKindUnknown) combined = kind;
				else if (combined == MADQueryValueKindInteger && kind == MADQueryValueKindNumber) combined = kind;
			}
			if (sawNumber) {
				if (outScale != NULL) *outScale = maxScale;
				return MADQueryValueKindNumber;
			}
			return combined;
		}
	}
	return MADQueryValueKindUnknown;
}

- (MADQueryValueKind)inferKindForExpression:(MADQLExpression *)expression
									  scale:(int16_t *)outScale
									context:(MADQLCompileContext *)context {
	return [self inferKindForExpression: expression scale: outScale context: context depth: 0];
}

static BOOL MADQLValueKindsShareType(MADQueryValueKind left, MADQueryValueKind right) {
	if (left == MADQueryValueKindUnknown || left == MADQueryValueKindNull ||
		right == MADQueryValueKindUnknown || right == MADQueryValueKindNull) return YES;
	BOOL leftNumeric = left == MADQueryValueKindInteger || left == MADQueryValueKindNumber;
	BOOL rightNumeric = right == MADQueryValueKindInteger || right == MADQueryValueKindNumber;
	if (leftNumeric && rightNumeric) return YES;
	return left == right;
}

- (BOOL)requireBooleanKindForExpression:(MADQLExpression *)expression
								context:(MADQLCompileContext *)context
								 detail:(NSString *)detail {
	MADQueryValueKind kind = [self inferKindForExpression: expression scale: NULL context: context];
	if (kind == MADQueryValueKindBoolean || kind == MADQueryValueKindUnknown ||
		kind == MADQueryValueKindNull) return YES;
	[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
			 detail: [NSString stringWithFormat: @"%@ must be boolean, not %@.", detail,
					  MADQueryValueTypeName(kind)] reason: nil];
	return NO;
}

- (BOOL)validateCommonResultKindForExpressions:(NSArray<MADQLExpression *> *)expressions
									   context:(MADQLCompileContext *)context
									 construct:(NSString *)construct {
	MADQueryValueKind common = MADQueryValueKindNull;
	for (MADQLExpression *expression in expressions) {
		MADQueryValueKind kind = [self inferKindForExpression: expression scale: NULL context: context];
		if (kind == MADQueryValueKindNull || kind == MADQueryValueKindUnknown) continue;
		if (common == MADQueryValueKindNull) {
			common = kind;
			continue;
		}
		if (!MADQLValueKindsShareType(common, kind)) {
			[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
					 detail: [NSString stringWithFormat: @"%@ branches must have a common type; %@ and %@ differ.",
							  construct, MADQueryValueTypeName(common), MADQueryValueTypeName(kind)]
					 reason: nil];
			return NO;
		}
		if (kind == MADQueryValueKindNumber || common == MADQueryValueKindNumber) {
			if (common == MADQueryValueKindInteger || kind == MADQueryValueKindNumber) {
				common = MADQueryValueKindNumber;
			}
		}
	}
	return YES;
}

- (BOOL)isLiteralNull:(MADQLExpression *)expression {
	return expression != nil && expression.kind == MADQLExpressionKindLiteral &&
		   expression.literalKind == MADQLLiteralKindNull;
}

- (BOOL)isLiteralString:(MADQLExpression *)expression {
	return expression != nil && expression.kind == MADQLExpressionKindLiteral &&
		   (expression.literalKind == MADQLLiteralKindString ||
			expression.literalKind == MADQLLiteralKindDate ||
			expression.literalKind == MADQLLiteralKindTime ||
			expression.literalKind == MADQLLiteralKindTimestamp ||
			expression.literalKind == MADQLLiteralKindTimestamptz);
}

static BOOL MADQLExpressionContainsTimestamptzLiteral(MADQLExpression *expression) {
	if (expression == nil) return NO;
	if (expression.kind == MADQLExpressionKindLiteral) {
		return expression.literalKind == MADQLLiteralKindTimestamptz;
	}
	if (expression.kind == MADQLExpressionKindParameter) return NO;
	if (expression.kind == MADQLExpressionKindReference) return NO;
	if (MADQLExpressionContainsTimestamptzLiteral(expression.operand)) return YES;
	if (MADQLExpressionContainsTimestamptzLiteral(expression.left)) return YES;
	if (MADQLExpressionContainsTimestamptzLiteral(expression.right)) return YES;
	if (MADQLExpressionContainsTimestamptzLiteral(expression.elseExpression)) return YES;
	for (MADQLExpression *argument in expression.arguments) {
		if (MADQLExpressionContainsTimestamptzLiteral(argument)) return YES;
	}
	return NO;
}

- (MADQueryValueKind)categoryCompatibleComparisonLeft:(MADQueryValueKind)left
												right:(MADQueryValueKind)right {
	if (left == MADQueryValueKindUnknown || right == MADQueryValueKindUnknown ||
		left == MADQueryValueKindNull || right == MADQueryValueKindNull) {
		return MADQueryValueKindUnknown; // no static mismatch; caller uses runtime behavior
	}
	if (left == MADQueryValueKindBinary || right == MADQueryValueKindBinary) {
		return MADQueryValueKindBinary; // unsupported
	}
	BOOL leftNumeric = left == MADQueryValueKindInteger || left == MADQueryValueKindNumber;
	BOOL rightNumeric = right == MADQueryValueKindInteger || right == MADQueryValueKindNumber;
	if (leftNumeric && rightNumeric) return MADQueryValueKindNumber;
	if (left == MADQueryValueKindBoolean && right == MADQueryValueKindBoolean) return MADQueryValueKindBoolean;
	if (rightNumeric && left == MADQueryValueKindText) return MADQueryValueKindNumber;
	if (leftNumeric && right == MADQueryValueKindText) return MADQueryValueKindNumber;
	if (left == MADQueryValueKindText && right == MADQueryValueKindText) return MADQueryValueKindText;
	BOOL leftTemporal = left == MADQueryValueKindDate || left == MADQueryValueKindTime || left == MADQueryValueKindTimestamp;
	BOOL rightTemporal = right == MADQueryValueKindDate || right == MADQueryValueKindTime || right == MADQueryValueKindTimestamp;
	if (leftTemporal && rightTemporal) return left == right ? left : MADQueryValueKindUnknown;
	return MADQueryValueKindUnknown; // let SQL handle unknown mixes
}

- (NSString *)localComparisonLeft:(MADQLExpression *)leftExpression
							  op:(MADQLExpressionOperator)operation
						   right:(MADQLExpression *)rightExpression
						 context:(MADQLCompileContext *)context {
	NSString *leftSQL = [self compileLocalExpression: leftExpression context: context];
	if (leftSQL == nil) return nil;
	NSString *rightSQL = [self compileLocalExpression: rightExpression context: context];
	if (rightSQL == nil) return nil;
	if (MADQLExpressionContainsTimestamptzLiteral(leftExpression) ||
		MADQLExpressionContainsTimestamptzLiteral(rightExpression)) {
		[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
				 detail: @"Comparing offset-aware TIMESTAMPTZ values by instant is not available in this build."
				 reason: @"temporal_offset_comparison"];
		return nil;
	}
	MADQueryValueKind leftKind = [self inferKindForExpression: leftExpression scale: NULL context: context];
	MADQueryValueKind rightKind = [self inferKindForExpression: rightExpression scale: NULL context: context];
	if (leftKind == MADQueryValueKindBinary || rightKind == MADQueryValueKindBinary) {
		[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
				 detail: @"Binary values cannot be compared in MADQL." reason: nil];
		return nil;
	}
	NSString *sqlOperator = MADQLStringForComparisonSQL(operation);
	BOOL numericComparison = leftKind == MADQueryValueKindNumber ||
							 rightKind == MADQueryValueKindNumber ||
							 (leftKind == MADQueryValueKindText && rightKind == MADQueryValueKindInteger) ||
							 (rightKind == MADQueryValueKindText && leftKind == MADQueryValueKindInteger);
	// String literals are not implicitly converted to numbers.
	if (numericComparison &&
		(([self isLiteralString: leftExpression] &&
		  (rightKind == MADQueryValueKindInteger || rightKind == MADQueryValueKindNumber)) ||
		 ([self isLiteralString: rightExpression] &&
		  (leftKind == MADQueryValueKindInteger || leftKind == MADQueryValueKindNumber)))) {
		[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
				 detail: @"A text literal cannot be compared with an exact numeric value." reason: nil];
		return nil;
	}
	if (leftKind == MADQueryValueKindBoolean && rightKind == MADQueryValueKindBoolean &&
		operation != MADQLExpressionOperatorEqual && operation != MADQLExpressionOperatorNotEqual) {
		// Booleans order FALSE before TRUE through SQLite's 0/1; allowed.
	}
	if (numericComparison) {
		if (operation == MADQLExpressionOperatorEqual)
			return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) = 0)", leftSQL, rightSQL];
		if (operation == MADQLExpressionOperatorNotEqual)
			return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) <> 0)", leftSQL, rightSQL];
		if (operation == MADQLExpressionOperatorLessThan)
			return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) < 0)", leftSQL, rightSQL];
		if (operation == MADQLExpressionOperatorLessThanOrEqual)
			return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) <= 0)", leftSQL, rightSQL];
		if (operation == MADQLExpressionOperatorGreaterThan)
			return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) > 0)", leftSQL, rightSQL];
		return [NSString stringWithFormat: @"(mad_decimal_compare(%@, %@) >= 0)", leftSQL, rightSQL];
	}
	return [NSString stringWithFormat: @"((%@) %@ (%@))", leftSQL, sqlOperator, rightSQL];
}

- (NSString *)compileLocalExpression:(MADQLExpression *)expression context:(MADQLCompileContext *)context {
	if (expression == nil) {
		[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
				 detail: @"An expression is missing." reason: nil];
		return nil;
	}
	if (context.error != nil) return nil;
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			BOOL outputKey = NO;
			NSString *alias = nil;
			NSString *field = nil;
			if (![self referenceForExpression: expression context: context isOutputKey: &outputKey
										alias: &alias field: &field]) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: @"A field reference is unresolved." reason: nil];
				return nil;
			}
			if (outputKey) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: @"An output alias cannot be used in a value expression." reason: nil];
				return nil;
			}
			MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, alias, NULL);
			if (input == nil) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: [NSString stringWithFormat: @"The input '%@' is not available.", alias ?: @""] reason: nil];
				return nil;
			}
			NSString *sqlAlias = context.sqlAliasByInputAlias[input.alias];
			if (sqlAlias.length == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An input has no SQL alias." reason: nil];
				return nil;
			}
			NSString *actualKey = field;
			NSDictionary *columns = context.columnsByInputAlias[input.alias];
			NSString *storedField = nil;
			if (MADQLLookupName(columns, field, &storedField) != nil) actualKey = storedField;
			return [NSString stringWithFormat: @"%@.%@",
					MADQLSQLiteIdentifier(sqlAlias), MADQLSQLiteIdentifier(actualKey)];
		}
		case MADQLExpressionKindParameter:
			[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
					 detail: @"Parameter binding is unavailable in this build (parameter_unavailable; parameter_binding_unavailable)."
					 reason: @"parameter_unavailable"];
			return nil;
		case MADQLExpressionKindLiteral:
			return [self localLiteralSQLForLiteral: expression.literalKind
											   text: expression.literalText
										boolean: expression.literalBoolean
										context: context];
		case MADQLExpressionKindUnary: {
			if (expression.operation == MADQLExpressionOperatorUnaryPlus) {
				NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
				if (operandSQL == nil) return nil;
				MADQueryValueKind kind = [self inferKindForExpression: expression.operand scale: NULL context: context];
				if (kind != MADQueryValueKindInteger && kind != MADQueryValueKindNumber &&
					kind != MADQueryValueKindUnknown && kind != MADQueryValueKindNull &&
					kind != MADQueryValueKindText) {
					[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
							 detail: @"Unary plus requires a numeric operand." reason: nil];
					return nil;
				}
				return [NSString stringWithFormat: @"(%@)", operandSQL];
			}
			if (expression.operation == MADQLExpressionOperatorUnaryMinus &&
				expression.operand.kind == MADQLExpressionKindLiteral &&
				expression.operand.literalKind == MADQLLiteralKindInteger) {
				NSString *text = expression.operand.literalText ?: @"";
				if (!MADQLNumericLiteralSyntaxIsValid(text, YES)) {
					[self context: context setErrorCode: MADQLErrorUnrepresentable diagnostic: @"E_UNREPRESENTABLE"
							 detail: @"An integer literal is malformed." reason: @"numeric_loss"];
					return nil;
				}
				NSString *unsignedText = [text hasPrefix: @"+"] ? [text substringFromIndex: 1] : text;
				if ([unsignedText isEqualToString: @"9223372036854775808"]) {
					return @"-9223372036854775808";
				}
				long long parsed = 0;
				if (MADQLStrictInteger(unsignedText, &parsed)) {
					return [NSString stringWithFormat: @"(-%@)", unsignedText];
				}
				MADQueryValueKind decimalKind = [self inferKindForExpression: expression.operand scale: NULL context: context];
				NSString *operandSQL = [self localLiteralSQLForLiteral: expression.operand.literalKind
																  text: text
															   boolean: expression.operand.literalBoolean
															   context: context];
				if (operandSQL == nil) return nil;
				if (decimalKind == MADQueryValueKindNumber) {
					return [NSString stringWithFormat: @"mad_decimal_neg(%@)", operandSQL];
				}
				return [NSString stringWithFormat: @"(-(%@))", operandSQL];
			}
			NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			MADQueryValueKind kind = [self inferKindForExpression: expression.operand scale: NULL context: context];
			if (kind == MADQueryValueKindInteger) {
				return [NSString stringWithFormat: @"mad_int_neg(%@)", operandSQL];
			}
			if (kind == MADQueryValueKindNumber || kind == MADQueryValueKindText ||
				kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
				if ([self isLiteralString: expression.operand]) {
					[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
							 detail: @"Unary minus requires a numeric operand." reason: nil];
					return nil;
				}
				return [NSString stringWithFormat: @"mad_decimal_neg(%@)", operandSQL];
			}
			[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
					 detail: @"Unary minus requires a numeric operand." reason: nil];
			return nil;
		}
		case MADQLExpressionKindBinary: {
			MADQLExpressionOperator operation = expression.operation;
			if (operation != MADQLExpressionOperatorAdd &&
				operation != MADQLExpressionOperatorSubtract &&
				operation != MADQLExpressionOperatorMultiply &&
				operation != MADQLExpressionOperatorDivide) {
				[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
						 detail: @"The binary operator is not supported." reason: nil];
				return nil;
			}
			if ([self isLiteralNull: expression.left] && [self isLiteralNull: expression.right]) return @"NULL";
			NSString *leftSQL = [self compileLocalExpression: expression.left context: context];
			if (leftSQL == nil) return nil;
			NSString *rightSQL = [self compileLocalExpression: expression.right context: context];
			if (rightSQL == nil) return nil;
			MADQueryValueKind leftKind = [self inferKindForExpression: expression.left scale: NULL context: context];
			MADQueryValueKind rightKind = [self inferKindForExpression: expression.right scale: NULL context: context];
			if ((leftKind == MADQueryValueKindBinary || leftKind == MADQueryValueKindBoolean ||
				 leftKind == MADQueryValueKindDate || leftKind == MADQueryValueKindTime ||
				 leftKind == MADQueryValueKindTimestamp) ||
				(rightKind == MADQueryValueKindBinary || rightKind == MADQueryValueKindBoolean ||
				 rightKind == MADQueryValueKindDate || rightKind == MADQueryValueKindTime ||
				 rightKind == MADQueryValueKindTimestamp)) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"The arithmetic operand has an incompatible type." reason: nil];
				return nil;
			}
			if ((leftKind == MADQueryValueKindText && [self isLiteralString: expression.left]) ||
				(rightKind == MADQueryValueKindText && [self isLiteralString: expression.right])) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"A text literal cannot be used in exact arithmetic." reason: nil];
				return nil;
			}
			if ([self isLiteralNull: expression.left] || [self isLiteralNull: expression.right]) {
				if (operation == MADQLExpressionOperatorDivide) {
					return [NSString stringWithFormat: @"mad_decimal_div(%@, %@)", leftSQL, rightSQL];
				}
				if (leftKind == MADQueryValueKindInteger && rightKind == MADQueryValueKindInteger) {
					return [NSString stringWithFormat: @"mad_int_%@(%@, %@)",
							operation == MADQLExpressionOperatorAdd ? @"add" :
							operation == MADQLExpressionOperatorSubtract ? @"sub" : @"mul",
							leftSQL, rightSQL];
				}
				return [NSString stringWithFormat: @"mad_decimal_%@(%@, %@)",
						operation == MADQLExpressionOperatorAdd ? @"add" :
						operation == MADQLExpressionOperatorSubtract ? @"sub" :
						operation == MADQLExpressionOperatorMultiply ? @"mul" : @"div",
						leftSQL, rightSQL];
			}
			if (operation != MADQLExpressionOperatorDivide &&
				leftKind == MADQueryValueKindInteger && rightKind == MADQueryValueKindInteger) {
				NSString *function = operation == MADQLExpressionOperatorAdd ? @"mad_int_add" :
									 operation == MADQLExpressionOperatorSubtract ? @"mad_int_sub" : @"mad_int_mul";
				return [NSString stringWithFormat: @"%@(%@, %@)", function, leftSQL, rightSQL];
			}
			NSString *function = operation == MADQLExpressionOperatorAdd ? @"mad_decimal_add" :
								 operation == MADQLExpressionOperatorSubtract ? @"mad_decimal_sub" :
								 operation == MADQLExpressionOperatorMultiply ? @"mad_decimal_mul" : @"mad_decimal_div";
			return [NSString stringWithFormat: @"%@(%@, %@)", function, leftSQL, rightSQL];
		}
		case MADQLExpressionKindComparison: {
			MADQLExpressionOperator operation = expression.operation;
			if (operation == MADQLExpressionOperatorEqual ||
				operation == MADQLExpressionOperatorNotEqual ||
				operation == MADQLExpressionOperatorLessThan ||
				operation == MADQLExpressionOperatorLessThanOrEqual ||
				operation == MADQLExpressionOperatorGreaterThan ||
				operation == MADQLExpressionOperatorGreaterThanOrEqual) {
				return [self localComparisonLeft: expression.left op: operation right: expression.right context: context];
			}
			[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
					 detail: @"The comparison operator is not supported." reason: nil];
			return nil;
		}
		case MADQLExpressionKindLogical: {
			if (expression.operation != MADQLExpressionOperatorAnd &&
				expression.operation != MADQLExpressionOperatorOr) {
				[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
						 detail: @"The logical operator is not supported." reason: nil];
				return nil;
			}
			if (![self requireBooleanKindForExpression: expression.left context: context
												 detail: @"A logical operand"] ||
				![self requireBooleanKindForExpression: expression.right context: context
												 detail: @"A logical operand"]) return nil;
			NSString *leftSQL = [self compileLocalExpression: expression.left context: context];
			if (leftSQL == nil) return nil;
			NSString *rightSQL = [self compileLocalExpression: expression.right context: context];
			if (rightSQL == nil) return nil;
			NSString *operation = expression.operation == MADQLExpressionOperatorAnd ? @"AND" : @"OR";
			return [NSString stringWithFormat: @"((%@) %@ (%@))", leftSQL, operation, rightSQL];
		}
		case MADQLExpressionKindNot: {
			if (![self requireBooleanKindForExpression: expression.operand context: context
												 detail: @"The NOT operand"]) return nil;
			NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			return [NSString stringWithFormat: @"(NOT (%@))", operandSQL];
		}
		case MADQLExpressionKindIsNull: {
			MADQLExpression *operand = expression.operand ?: expression.left;
			NSString *operandSQL = [self compileLocalExpression: operand context: context];
			if (operandSQL == nil) return nil;
			BOOL isNotNull = expression.operation == MADQLExpressionOperatorIsNotNull;
			return [NSString stringWithFormat: @"((%@) %@)", operandSQL, isNotNull ? @"IS NOT NULL" : @"IS NULL"];
		}
		case MADQLExpressionKindInList: {
			MADQLExpression *valueExpression = expression.left ?: expression.operand;
			if (valueExpression == nil || expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An IN list expression is incomplete." reason: nil];
				return nil;
			}
			NSMutableArray<NSString *> *terms = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				NSString *term = [self localComparisonLeft: valueExpression
													   op: MADQLExpressionOperatorEqual
													right: argument
												  context: context];
				if (term == nil) return nil;
				[terms addObject: term];
			}
			NSString *disjunction = terms.count == 1 ? terms.firstObject
				: [NSString stringWithFormat: @"(%@)", [terms componentsJoinedByString: @" OR "]];
			if (expression.operation == MADQLExpressionOperatorNotIn) {
				return [NSString stringWithFormat: @"(NOT (%@))", disjunction];
			}
			return disjunction;
		}
		case MADQLExpressionKindBetween: {
			MADQLExpression *valueExpression = expression.operand;
			if (valueExpression == nil || expression.left == nil || expression.right == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A BETWEEN expression is incomplete." reason: nil];
				return nil;
			}
			NSString *lowerComparison = [self localComparisonLeft: valueExpression
															  op: MADQLExpressionOperatorGreaterThanOrEqual
														   right: expression.left context: context];
			if (lowerComparison == nil) return nil;
			NSString *upperComparison = [self localComparisonLeft: valueExpression
															  op: MADQLExpressionOperatorLessThanOrEqual
														   right: expression.right context: context];
			if (upperComparison == nil) return nil;
			NSString *combined = [NSString stringWithFormat: @"((%@) AND (%@))", lowerComparison, upperComparison];
			if (expression.operation == MADQLExpressionOperatorNotBetween) {
				return [NSString stringWithFormat: @"(NOT (%@))", combined];
			}
			return combined;
		}
		case MADQLExpressionKindLike: {
			MADQLExpression *valueExpression = expression.left;
			MADQLExpression *patternExpression = expression.right;
			if (valueExpression == nil || patternExpression == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A LIKE expression is incomplete." reason: nil];
				return nil;
			}
			MADQueryValueKind valueKind = [self inferKindForExpression: valueExpression scale: NULL context: context];
			MADQueryValueKind patternKind = [self inferKindForExpression: patternExpression scale: NULL context: context];
			if ((valueKind != MADQueryValueKindUnknown && valueKind != MADQueryValueKindNull &&
				 valueKind != MADQueryValueKindText) ||
				(patternKind != MADQueryValueKindUnknown && patternKind != MADQueryValueKindNull &&
				 patternKind != MADQueryValueKindText)) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"LIKE requires text operands." reason: nil];
				return nil;
			}
			NSString *valueSQL = [self compileLocalExpression: valueExpression context: context];
			if (valueSQL == nil) return nil;
			NSString *patternSQL = [self compileLocalExpression: patternExpression context: context];
			if (patternSQL == nil) return nil;
			NSString *sql = [NSString stringWithFormat: @"mad_like(%@, %@)", valueSQL, patternSQL];
			if (expression.operation == MADQLExpressionOperatorNotLike) {
				return [NSString stringWithFormat: @"(NOT (%@))", sql];
			}
			return sql;
		}
		case MADQLExpressionKindAggregate: {
			if (expression.aggregateKind == MADQLAggregateKindCount) {
				if (expression.aggregateStar || expression.operand == nil) return @"COUNT(*)";
				MADQueryValueKind countKind = [self inferKindForExpression: expression.operand scale: NULL context: context];
				NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
				if (operandSQL == nil) return nil;
				if (expression.aggregateDistinct) {
					if (countKind == MADQueryValueKindNumber) {
						operandSQL = [NSString stringWithFormat: @"(%@) COLLATE mad_decimal", operandSQL];
					}
					return [NSString stringWithFormat: @"COUNT(DISTINCT %@)", operandSQL];
				}
				return [NSString stringWithFormat: @"COUNT(%@)", operandSQL];
			}
			if (expression.operand == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An aggregate has no operand." reason: nil];
				return nil;
			}
			MADQueryValueKind operandKind = [self inferKindForExpression: expression.operand scale: NULL context: context];
			if ((expression.aggregateKind == MADQLAggregateKindSum ||
				 expression.aggregateKind == MADQLAggregateKindAverage) &&
				(operandKind == MADQueryValueKindBinary || operandKind == MADQueryValueKindBoolean ||
				 operandKind == MADQueryValueKindDate || operandKind == MADQueryValueKindTime ||
				 operandKind == MADQueryValueKindTimestamp ||
				 (operandKind == MADQueryValueKindText && [self isLiteralString: expression.operand]))) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"The aggregate operand is not an exact numeric value." reason: nil];
				return nil;
			}
			if ((expression.aggregateKind == MADQLAggregateKindMin ||
				 expression.aggregateKind == MADQLAggregateKindMax) &&
				operandKind == MADQueryValueKindBinary) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"MIN and MAX cannot order binary values." reason: nil];
				return nil;
			}
			NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			NSString *distinctSuffix = expression.aggregateDistinct ? @"_distinct" : @"";
			switch (expression.aggregateKind) {
				case MADQLAggregateKindSum:
					return [NSString stringWithFormat: @"mad_decimal_sum%@(%@)", distinctSuffix, operandSQL];
				case MADQLAggregateKindAverage:
					return [NSString stringWithFormat: @"mad_decimal_avg%@(%@)", distinctSuffix, operandSQL];
				case MADQLAggregateKindMin:
					if (operandKind == MADQueryValueKindNumber) {
						return [NSString stringWithFormat: @"mad_decimal_min%@(%@)", distinctSuffix, operandSQL];
					}
					return expression.aggregateDistinct
						? [NSString stringWithFormat: @"MIN(DISTINCT %@)", operandSQL]
						: [NSString stringWithFormat: @"MIN(%@)", operandSQL];
				case MADQLAggregateKindMax:
					if (operandKind == MADQueryValueKindNumber) {
						return [NSString stringWithFormat: @"mad_decimal_max%@(%@)", distinctSuffix, operandSQL];
					}
					return expression.aggregateDistinct
						? [NSString stringWithFormat: @"MAX(DISTINCT %@)", operandSQL]
						: [NSString stringWithFormat: @"MAX(%@)", operandSQL];
				case MADQLAggregateKindCount:
					return @"COUNT(*)";
			}
			return nil;
		}
		case MADQLExpressionKindCoalesce: {
			if (expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"COALESCE has no arguments." reason: nil];
				return nil;
			}
			if (![self validateCommonResultKindForExpressions: expression.arguments
													  context: context construct: @"COALESCE"]) return nil;
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				NSString *argumentSQL = [self compileLocalExpression: argument context: context];
				if (argumentSQL == nil) return nil;
				[arguments addObject: argumentSQL];
			}
			return [NSString stringWithFormat: @"COALESCE(%@)", [arguments componentsJoinedByString: @", "]];
		}
		case MADQLExpressionKindCase: {
			if (expression.arguments.count % 2 != 0 || expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A CASE expression has malformed WHEN/THEN pairs." reason: nil];
				return nil;
			}
			NSMutableArray<MADQLExpression *> *resultExpressions = [NSMutableArray array];
			for (NSUInteger i = 0; i + 1 < expression.arguments.count; i += 2) {
				[resultExpressions addObject: expression.arguments[i + 1]];
				if (![self requireBooleanKindForExpression: expression.arguments[i] context: context
													 detail: @"A CASE WHEN condition"]) return nil;
			}
			if (expression.elseExpression != nil) [resultExpressions addObject: expression.elseExpression];
			if (![self validateCommonResultKindForExpressions: resultExpressions
													  context: context construct: @"CASE"]) return nil;
			NSMutableString *sql = [NSMutableString stringWithString: @"CASE"];
			for (NSUInteger i = 0; i + 1 < expression.arguments.count; i += 2) {
				NSString *conditionSQL = [self compileLocalExpression: expression.arguments[i] context: context];
				if (conditionSQL == nil) return nil;
				NSString *resultSQL = [self compileLocalExpression: expression.arguments[i + 1] context: context];
				if (resultSQL == nil) return nil;
				[sql appendFormat: @" WHEN %@ THEN %@", conditionSQL, resultSQL];
			}
			NSString *elseSQL = [self compileLocalExpression: expression.elseExpression context: context];
			if (elseSQL == nil) return nil;
			[sql appendFormat: @" ELSE %@ END", elseSQL];
			return sql;
		}
	}
	[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
			 detail: @"The expression kind is not supported." reason: nil];
	return nil;
}

- (NSString *)sourceBytewiseSQL:(NSString *)sql context:(MADQLCompileContext *)context {
	if (sql.length == 0) return sql;
	if ([context.driverToken isEqualToString: @"sqlite3"]) {
		return [NSString stringWithFormat: @"((%@) COLLATE BINARY)", sql];
	}
	return sql;
}

- (NSString *)compileSourceExpression:(MADQLExpression *)expression context:(MADQLCompileContext *)context {
	if (expression == nil) {
		[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
				 detail: @"An expression is missing." reason: nil];
		return nil;
	}
	if (context.error != nil) return nil;
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			BOOL outputKey = NO;
			NSString *alias = nil;
			NSString *field = nil;
			if (![self referenceForExpression: expression context: context isOutputKey: &outputKey
										alias: &alias field: &field]) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: @"A field reference is unresolved." reason: nil];
				return nil;
			}
			if (outputKey) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: @"An output alias cannot be used in a value expression." reason: nil];
				return nil;
			}
			MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, alias, NULL);
			if (input == nil) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: [NSString stringWithFormat: @"The input '%@' is not available.", alias ?: @""] reason: nil];
				return nil;
			}
			NSString *sqlAlias = context.sqlAliasByInputAlias[input.alias];
			if (sqlAlias.length == 0 || context.database == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A source input has no SQL alias." reason: nil];
				return nil;
			}
			NSString *aliasSQL = [context.database newSafeIdentifier: sqlAlias];
			NSString *fieldSQL = [context.database newSafeFieldIdentifier: field];
			return [NSString stringWithFormat: @"%@.%@", aliasSQL, fieldSQL];
		}
		case MADQLExpressionKindParameter:
			if ([context.phase isEqualToString: @"plan"]) return @"?";
			[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
					 detail: @"Parameter binding is unavailable in this build (parameter_unavailable; parameter_binding_unavailable)."
					 reason: @"parameter_unavailable"];
			return nil;
		case MADQLExpressionKindLiteral: {
			NSError *literalError = nil;
			NSString *sql = [self sourceLiteralSQLForLiteral: expression.literalKind
														text: expression.literalText
													 boolean: expression.literalBoolean
													 context: context error: &literalError];
			if (sql == nil && literalError != nil) context.error = literalError;
			return sql;
		}
		case MADQLExpressionKindUnary: {
			NSString *operandSQL = [self compileSourceExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			if (expression.operation == MADQLExpressionOperatorUnaryPlus) {
				return [NSString stringWithFormat: @"(+%@)", operandSQL];
			}
			return [NSString stringWithFormat: @"(-%@)", operandSQL];
		}
		case MADQLExpressionKindBinary: {
			NSString *leftSQL = [self compileSourceExpression: expression.left context: context];
			if (leftSQL == nil) return nil;
			NSString *rightSQL = [self compileSourceExpression: expression.right context: context];
			if (rightSQL == nil) return nil;
			return [NSString stringWithFormat: @"((%@) %@ (%@))",
					leftSQL, MADQLStringForArithmeticSQL(expression.operation), rightSQL];
		}
		case MADQLExpressionKindComparison: {
			NSString *leftSQL = [self compileSourceExpression: expression.left context: context];
			if (leftSQL == nil) return nil;
			NSString *rightSQL = [self compileSourceExpression: expression.right context: context];
			if (rightSQL == nil) return nil;
			leftSQL = [self sourceBytewiseSQL: leftSQL context: context];
			rightSQL = [self sourceBytewiseSQL: rightSQL context: context];
			return [NSString stringWithFormat: @"((%@) %@ (%@))",
					leftSQL, MADQLStringForComparisonSQL(expression.operation), rightSQL];
		}
		case MADQLExpressionKindLogical: {
			NSString *leftSQL = [self compileSourceExpression: expression.left context: context];
			if (leftSQL == nil) return nil;
			NSString *rightSQL = [self compileSourceExpression: expression.right context: context];
			if (rightSQL == nil) return nil;
			NSString *operation = expression.operation == MADQLExpressionOperatorAnd ? @"AND" : @"OR";
			return [NSString stringWithFormat: @"((%@) %@ (%@))", leftSQL, operation, rightSQL];
		}
		case MADQLExpressionKindNot: {
			NSString *operandSQL = [self compileSourceExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			return [NSString stringWithFormat: @"(NOT (%@))", operandSQL];
		}
		case MADQLExpressionKindIsNull: {
			MADQLExpression *operand = expression.operand ?: expression.left;
			NSString *operandSQL = [self compileSourceExpression: operand context: context];
			if (operandSQL == nil) return nil;
			BOOL isNotNull = expression.operation == MADQLExpressionOperatorIsNotNull;
			return [NSString stringWithFormat: @"((%@) %@)", operandSQL, isNotNull ? @"IS NOT NULL" : @"IS NULL"];
		}
		case MADQLExpressionKindInList: {
			MADQLExpression *valueExpression = expression.left ?: expression.operand;
			if (valueExpression == nil || expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An IN list expression is incomplete." reason: nil];
				return nil;
			}
			NSString *valueSQL = [self compileSourceExpression: valueExpression context: context];
			if (valueSQL == nil) return nil;
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				NSString *argumentSQL = [self compileSourceExpression: argument context: context];
				if (argumentSQL == nil) return nil;
				[arguments addObject: [self sourceBytewiseSQL: argumentSQL context: context]];
			}
			valueSQL = [self sourceBytewiseSQL: valueSQL context: context];
			NSString *sql = [NSString stringWithFormat: @"(%@ IN (%@))",
							 valueSQL, [arguments componentsJoinedByString: @", "]];
			if (expression.operation == MADQLExpressionOperatorNotIn) {
				return [NSString stringWithFormat: @"(NOT (%@))", sql];
			}
			return sql;
		}
		case MADQLExpressionKindBetween: {
			MADQLExpression *valueExpression = expression.operand;
			if (valueExpression == nil || expression.left == nil || expression.right == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A BETWEEN expression is incomplete." reason: nil];
				return nil;
			}
			NSString *valueSQL = [self compileSourceExpression: valueExpression context: context];
			NSString *lowerSQL = [self compileSourceExpression: expression.left context: context];
			NSString *upperSQL = [self compileSourceExpression: expression.right context: context];
			if (valueSQL == nil || lowerSQL == nil || upperSQL == nil) return nil;
			valueSQL = [self sourceBytewiseSQL: valueSQL context: context];
			lowerSQL = [self sourceBytewiseSQL: lowerSQL context: context];
			upperSQL = [self sourceBytewiseSQL: upperSQL context: context];
			NSString *sql = [NSString stringWithFormat: @"((%@) BETWEEN (%@) AND (%@))",
							 valueSQL, lowerSQL, upperSQL];
			if (expression.operation == MADQLExpressionOperatorNotBetween) {
				return [NSString stringWithFormat: @"(NOT (%@))", sql];
			}
			return sql;
		}
		case MADQLExpressionKindLike: {
			NSString *valueSQL = [self compileSourceExpression: expression.left context: context];
			if (valueSQL == nil) return nil;
			NSString *patternSQL = [self compileSourceExpression: expression.right context: context];
			if (patternSQL == nil) return nil;
			NSString *sql = [NSString stringWithFormat: @"((%@) LIKE (%@))", valueSQL, patternSQL];
			if (expression.operation == MADQLExpressionOperatorNotLike) {
				return [NSString stringWithFormat: @"(NOT (%@))", sql];
			}
			return sql;
		}
		case MADQLExpressionKindAggregate: {
			NSString *functionName = nil;
			switch (expression.aggregateKind) {
				case MADQLAggregateKindCount: functionName = @"COUNT"; break;
				case MADQLAggregateKindSum: functionName = @"SUM"; break;
				case MADQLAggregateKindAverage: functionName = @"AVG"; break;
				case MADQLAggregateKindMin: functionName = @"MIN"; break;
				case MADQLAggregateKindMax: functionName = @"MAX"; break;
			}
			if (functionName == nil) return nil;
			if (expression.aggregateKind == MADQLAggregateKindCount &&
				(expression.aggregateStar || expression.operand == nil)) {
				return @"COUNT(*)";
			}
			if (expression.operand == nil) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"An aggregate has no operand." reason: nil];
				return nil;
			}
			NSString *operandSQL = [self compileSourceExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			return [NSString stringWithFormat: @"%@(%@%@)", functionName,
					expression.aggregateDistinct ? @"DISTINCT " : @"", operandSQL];
		}
		case MADQLExpressionKindCoalesce: {
			if (expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"COALESCE has no arguments." reason: nil];
				return nil;
			}
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				NSString *argumentSQL = [self compileSourceExpression: argument context: context];
				if (argumentSQL == nil) return nil;
				[arguments addObject: argumentSQL];
			}
			return [NSString stringWithFormat: @"COALESCE(%@)", [arguments componentsJoinedByString: @", "]];
		}
		case MADQLExpressionKindCase: {
			if (expression.arguments.count % 2 != 0 || expression.arguments.count == 0) {
				[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
						 detail: @"A CASE expression has malformed WHEN/THEN pairs." reason: nil];
				return nil;
			}
			NSMutableString *sql = [NSMutableString stringWithString: @"CASE"];
			for (NSUInteger i = 0; i + 1 < expression.arguments.count; i += 2) {
				NSString *conditionSQL = [self compileSourceExpression: expression.arguments[i] context: context];
				if (conditionSQL == nil) return nil;
				NSString *resultSQL = [self compileSourceExpression: expression.arguments[i + 1] context: context];
				if (resultSQL == nil) return nil;
				[sql appendFormat: @" WHEN %@ THEN %@", conditionSQL, resultSQL];
			}
			NSString *elseSQL = [self compileSourceExpression: expression.elseExpression context: context];
			if (elseSQL == nil) return nil;
			[sql appendFormat: @" ELSE %@ END", elseSQL];
			return sql;
		}
	}
	[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
			 detail: @"The expression kind is not supported." reason: nil];
	return nil;
}

#pragma mark - Order keys

- (NSArray<MADQLBoundOrderKey *> *)effectiveOrderKeysForNode:(MADQLBoundNode *)node {
	if (node.orderKeys.count > 0) return node.orderKeys;
	MADQLSelectQuery *query = node.query;
	if (query.orderByKeys.count == 0) return @[];
	NSMutableArray<MADQLBoundOrderKey *> *keys = [NSMutableArray arrayWithCapacity: query.orderByKeys.count];
	for (MADQLOrderKey *sourceKey in query.orderByKeys) {
		MADQLBoundOrderKey *key = [[MADQLBoundOrderKey alloc] init];
		key.sourceKey = sourceKey;
		key.referenceBindingKind = sourceKey.referenceBindingKind;
		key.inputAlias = sourceKey.boundInputAlias;
		key.fieldName = sourceKey.boundFieldName;
		key.outputKey = sourceKey.boundOutputKey;
		key.ownerNodeID = sourceKey.boundOwnerNodeID;
		key.direction = sourceKey.direction;
		key.nullsPlacement = sourceKey.nullsPlacement;
		key.kind = MADQueryValueKindUnknown;
		key.scale = 0;
		key.span = sourceKey.span;
		[keys addObject: key];
	}
	return keys;
}

- (BOOL)resolveOrderKey:(MADQLBoundOrderKey *)key
				 forNode:(MADQLBoundNode *)node
				 context:(MADQLCompileContext *)context
			 isOutputKey:(BOOL *)outIsOutputKey
			 outputIndex:(NSUInteger *)outOutputIndex
			 inputAlias:(NSString * _Nullable * _Nullable)outInputAlias
			  fieldName:(NSString * _Nullable * _Nullable)outFieldName
					kind:(MADQueryValueKind *)outKind
				   scale:(int16_t *)outScale
				   error:(NSError **)error {
	BOOL isOutputKey = key.referenceBindingKind == MADQLReferenceBindingKindOutputKey;
	NSString *outputKey = key.outputKey;
	NSString *inputAlias = key.inputAlias;
	NSString *fieldName = key.fieldName;
	if (key.referenceBindingKind == MADQLReferenceBindingKindNone) {
		if (outputKey.length == 0 && inputAlias.length == 0 && fieldName.length == 0 && key.sourceKey != nil) {
			MADQLName *name = key.sourceKey.name;
			if (name.componentCount == 1) {
				NSString *single = name.components.firstObject.text;
				NSUInteger foundIndex = NSNotFound;
				for (NSUInteger i = 0; i < node.outputs.count; i++) {
					if (MADQLASCIIFoldEqual(node.outputs[i].key, single)) {
						foundIndex = i;
						outputKey = node.outputs[i].key;
						isOutputKey = YES;
						break;
					}
				}
				if (foundIndex == NSNotFound) {
					fieldName = single;
					NSMutableArray *matches = [NSMutableArray array];
					for (MADQLBoundInput *input in node.inputs) {
						NSDictionary *columns = context.columnsByInputAlias[input.alias];
						NSString *actual = nil;
						if (MADQLLookupName(columns, single, &actual) != nil) {
							[matches addObject: @[ input.alias, actual ]];
						} else if (context.local == NO) {
							[matches addObject: @[ input.alias, single ]];
						}
					}
					if (matches.count == 1) {
						inputAlias = matches[0][0];
						fieldName = matches[0][1];
					} else if (node.inputs.count == 1) {
						inputAlias = node.inputs.firstObject.alias;
					}
				}
			} else if (name.componentCount >= 2) {
				fieldName = name.components.lastObject.text;
				NSString *foundAlias = nil;
				for (MADQLIdentifier *component in name.components) {
					if (component == name.components.lastObject) break;
					if (MADQLLookupName(context.inputsByAlias, component.text, NULL) != nil) {
						foundAlias = component.text;
						break;
					}
				}
				inputAlias = foundAlias ?: name.components.firstObject.text;
			}
		} else if (outputKey.length > 0) {
			isOutputKey = YES;
		}
	}
	if (isOutputKey || (outputKey.length > 0 && inputAlias.length == 0 && fieldName.length == 0)) {
		NSUInteger index = NSNotFound;
		for (NSUInteger i = 0; i < node.outputs.count; i++) {
			if ([node.outputs[i].key isEqualToString: outputKey] ||
				MADQLASCIIFoldEqual(node.outputs[i].key, outputKey)) {
				index = i;
				outputKey = node.outputs[i].key;
				break;
			}
		}
		if (index == NSNotFound) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorReference, @"E_REFERENCE",
										[NSString stringWithFormat: @"The output '%@' is not available for ordering.", outputKey ?: @""],
										context.phase, nil, node.nodeID, nil);
			}
			return NO;
		}
		if (outIsOutputKey != NULL) *outIsOutputKey = YES;
		if (outOutputIndex != NULL) *outOutputIndex = index;
		if (outFieldName != NULL) *outFieldName = outputKey;
		MADQueryColumn *column = [self outputColumnForKey: outputKey context: context];
		if (column == nil && index < node.outputs.count) {
			MADQLBoundOutput *output = node.outputs[index];
			if (outKind != NULL) *outKind = output.kind;
			if (outScale != NULL) *outScale = output.scale;
		} else {
			if (outKind != NULL) *outKind = column.kind;
			if (outScale != NULL) *outScale = column.scale;
		}
		return YES;
	}
	MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, inputAlias, NULL);
	if (input == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorReference, @"E_REFERENCE",
									[NSString stringWithFormat: @"The input '%@' is not available for ordering.", inputAlias ?: @""],
									context.phase, nil, node.nodeID, nil);
		}
		return NO;
	}
	NSString *actualField = nil;
	MADQueryColumn *column = [self columnForInputAlias: input.alias field: fieldName context: context actualKey: &actualField];
	if (column == nil && context.local) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorField, @"E_FIELD",
									[NSString stringWithFormat: @"The field '%@' is not available in input '%@'.",
									 fieldName ?: @"", input.alias],
									context.phase, nil, node.nodeID, nil);
		}
		return NO;
	}
	if (outIsOutputKey != NULL) *outIsOutputKey = NO;
	if (outInputAlias != NULL) *outInputAlias = input.alias;
	if (outFieldName != NULL) *outFieldName = actualField ?: fieldName;
	if (column != nil) {
		if (outKind != NULL) *outKind = column.kind;
		if (outScale != NULL) *outScale = column.scale;
	} else {
		if (outKind != NULL) *outKind = key.kind;
		if (outScale != NULL) *outScale = key.scale;
	}
	return YES;
}

- (NSString *)localOrderTermsForNode:(MADQLBoundNode *)node
							 context:(MADQLCompileContext *)context
							 columns:(NSArray<MADQueryColumn *> *)columns
							   error:(NSError **)error {
	NSArray<MADQLBoundOrderKey *> *keys = [self effectiveOrderKeysForNode: node];
	if (keys.count == 0) return @"";
	NSMutableArray<NSString *> *terms = [NSMutableArray arrayWithCapacity: keys.count];
	for (MADQLBoundOrderKey *key in keys) {
		BOOL isOutputKey = NO;
		NSUInteger outputIndex = 0;
		NSString *inputAlias = nil;
		NSString *fieldName = nil;
		MADQueryValueKind kind = MADQueryValueKindUnknown;
		int16_t scale = 0;
		NSError *keyError = nil;
		if (![self resolveOrderKey: key forNode: node context: context isOutputKey: &isOutputKey
						outputIndex: &outputIndex inputAlias: &inputAlias fieldName: &fieldName
							   kind: &kind scale: &scale error: &keyError]) {
			if (error) *error = keyError;
			return nil;
		}
		if (kind == MADQueryValueKindBinary) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorType, @"E_TYPE",
										@"Binary values cannot be ordered in MADQL.", @"execute", nil, node.nodeID, nil);
			}
			return nil;
		}
		NSString *expressionSQL = nil;
		if (isOutputKey) {
			expressionSQL = MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)outputIndex]);
		} else {
			MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, inputAlias, NULL);
			NSString *sqlAlias = input != nil ? context.sqlAliasByInputAlias[input.alias] : nil;
			if (sqlAlias.length == 0) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											@"An order input has no SQL alias.", @"execute", nil, node.nodeID, nil);
				}
				return nil;
			}
			expressionSQL = [NSString stringWithFormat: @"%@.%@",
							 MADQLSQLiteIdentifier(sqlAlias), MADQLSQLiteIdentifier(fieldName)];
		}
		if (kind == MADQueryValueKindNumber) {
			expressionSQL = [expressionSQL stringByAppendingString: @" COLLATE mad_decimal"];
		}
		NSString *direction = key.direction == MADQLOrderDirectionDescending ? @"DESC" : @"ASC";
		NSString *nulls = key.nullsPlacement == MADQLNullsPlacementFirst ? @"NULLS FIRST" : @"NULLS LAST";
		[terms addObject: [NSString stringWithFormat: @"%@ %@ %@", expressionSQL, direction, nulls]];
	}
	return [terms componentsJoinedByString: @", "];
}

- (NSString *)sourceOrderTermsForNode:(MADQLBoundNode *)node
							  context:(MADQLCompileContext *)context
						   descriptor:(MADQLSourceDescriptor *)descriptor
								error:(NSError **)error {
	NSArray<MADQLBoundOrderKey *> *keys = [self effectiveOrderKeysForNode: node];
	if (keys.count == 0) return @"";
	NSString *driverToken = descriptor.driverToken ?: context.driverToken;
	BOOL supportsNullsPlacement = [driverToken isEqualToString: @"sqlite3"] ||
								  [driverToken isEqualToString: @"postgres"];
	if (!supportsNullsPlacement) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
									@"A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
									context.phase, descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
		}
		return nil;
	}
	NSMutableArray<NSString *> *terms = [NSMutableArray arrayWithCapacity: keys.count];
	for (MADQLBoundOrderKey *key in keys) {
		BOOL isOutputKey = NO;
		NSUInteger outputIndex = 0;
		NSString *inputAlias = nil;
		NSString *fieldName = nil;
		MADQueryValueKind kind = MADQueryValueKindUnknown;
		int16_t scale = 0;
		NSError *keyError = nil;
		if (![self resolveOrderKey: key forNode: node context: context isOutputKey: &isOutputKey
						outputIndex: &outputIndex inputAlias: &inputAlias fieldName: &fieldName
							   kind: &kind scale: &scale error: &keyError]) {
			if (error) *error = keyError;
			return nil;
		}
		NSString *expressionSQL = nil;
		if (isOutputKey) {
			expressionSQL = [context.database newSafeIdentifier:
							 [NSString stringWithFormat: @"o%lu", (unsigned long)outputIndex]];
		} else {
			MADQLBoundInput *input = MADQLLookupName(context.inputsByAlias, inputAlias, NULL);
			NSString *sqlAlias = input != nil ? context.sqlAliasByInputAlias[input.alias] : nil;
			if (sqlAlias.length == 0) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											@"An order input has no SQL alias.", context.phase,
											descriptor.logicalName, node.nodeID, nil);
				}
				return nil;
			}
			expressionSQL = [NSString stringWithFormat: @"%@.%@",
							 [context.database newSafeIdentifier: sqlAlias],
							 [context.database newSafeFieldIdentifier: fieldName]];
		}
		if ([driverToken isEqualToString: @"sqlite3"]) {
			expressionSQL = [NSString stringWithFormat: @"((%@) COLLATE BINARY)", expressionSQL];
		}
		NSString *direction = key.direction == MADQLOrderDirectionDescending ? @"DESC" : @"ASC";
		NSString *nulls = key.nullsPlacement == MADQLNullsPlacementFirst ? @"NULLS FIRST" : @"NULLS LAST";
		[terms addObject: [NSString stringWithFormat: @"%@ %@ %@", expressionSQL, direction, nulls]];
	}
	return [terms componentsJoinedByString: @", "];
}

#pragma mark - Local SQL and execution

- (NSArray<MADQueryColumn *> *)resolveLocalOutputColumnsForNode:(MADQLBoundNode *)node
														context:(MADQLCompileContext *)context
														  error:(NSError **)error {
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray arrayWithCapacity: node.outputs.count];
	NSMutableDictionary<NSString *, MADQueryColumn *> *outputColumnsByKey = [NSMutableDictionary dictionary];
	for (MADQLBoundOutput *output in node.outputs) {
		MADQueryValueKind kind = output.kind;
		int16_t scale = output.scale;
		int16_t inferredScale = 0;
		MADQueryValueKind inferredKind = MADQueryValueKindUnknown;
		MADQLExpression *outputExpression = output.expression;
		BOOL signedMinimum = outputExpression != nil &&
			outputExpression.kind == MADQLExpressionKindUnary &&
			outputExpression.operation == MADQLExpressionOperatorUnaryMinus &&
			outputExpression.operand != nil &&
			outputExpression.operand.kind == MADQLExpressionKindLiteral &&
			outputExpression.operand.literalKind == MADQLLiteralKindInteger &&
			[outputExpression.operand.literalText isEqualToString: @"9223372036854775808"];
		if (signedMinimum) {
			kind = MADQueryValueKindInteger;
			scale = 0;
		} else if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
			inferredKind = [self inferKindForExpression: outputExpression scale: &inferredScale context: context];
			if (inferredKind != MADQueryValueKindUnknown && inferredKind != MADQueryValueKindNull) {
				kind = inferredKind;
				scale = inferredScale;
			}
		} else if (kind == MADQueryValueKindNumber && scale == 0) {
			inferredKind = [self inferKindForExpression: outputExpression scale: &inferredScale context: context];
			if (inferredKind == MADQueryValueKindNumber) scale = inferredScale;
		}
		NSString *columnName = output.name.length > 0 ? output.name : output.key;
		MADQueryColumn *column = [[MADQueryColumn alloc] initWithKey: output.key
															   name: columnName
															   kind: kind
															  scale: scale];
		if (context.error != nil) {
			if (error) *error = context.error;
			return nil;
		}
		[columns addObject: column];
		outputColumnsByKey[output.key] = column;
	}
	context.outputColumnsByKey = outputColumnsByKey;
	return columns;
}

- (NSString *)localSQLForNode:(MADQLBoundNode *)node
					  context:(MADQLCompileContext *)context
					  columns:(NSArray<MADQueryColumn *> *)columns
						error:(NSError **)error {
	MADQLSelectQuery *query = node.query;
	BOOL distinct = node.distinct || query.distinct;
	if (distinct) {
		for (MADQueryColumn *column in columns) {
			if (column.kind == MADQueryValueKindBinary) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorType, @"E_TYPE",
											@"DISTINCT cannot be applied to binary values in MADQL.",
											context.phase, nil, node.nodeID, nil);
				}
				return nil;
			}
		}
	}
	NSMutableArray<NSString *> *projections = [NSMutableArray arrayWithCapacity: node.outputs.count];
	for (NSUInteger i = 0; i < node.outputs.count; i++) {
		MADQLBoundOutput *output = node.outputs[i];
		MADQueryColumn *column = columns[i];
		MADQLExpression *expression = output.expression;
		if (expression == nil && output.isSimpleField && output.sourceAlias.length > 0) {
			MADQLExpression *synthetic = [[MADQLExpression alloc] init];
			synthetic.kind = MADQLExpressionKindReference;
			synthetic.referenceBindingKind = MADQLReferenceBindingKindInputField;
			synthetic.boundInputAlias = output.sourceAlias;
			synthetic.boundFieldName = output.sourceField ?: output.key;
			expression = synthetic;
		}
		if (expression == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"The output '%@' has no expression.", output.key],
										context.phase, nil, node.nodeID, nil);
			}
			return nil;
		}
		NSString *expressionSQL = [self compileLocalExpression: expression context: context];
		if (expressionSQL == nil) {
			if (error) *error = context.error ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
															   @"Could not compile a local output expression.",
															   context.phase, nil, node.nodeID, nil);
			return nil;
		}
		if (column.kind == MADQueryValueKindNumber) {
			expressionSQL = [NSString stringWithFormat: @"(%@) COLLATE mad_decimal", expressionSQL];
		}
		NSString *aliasSQL = MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)i]);
		[projections addObject: [NSString stringWithFormat: @"%@ AS %@", expressionSQL, aliasSQL]];
	}
	NSString *fromSQL = [self localRelationSQLForContext: context error: error];
	if (fromSQL == nil && query.fromRelation != nil) return nil;

	NSMutableString *sql = [NSMutableString string];
	[sql appendFormat: @"%@\n%@", distinct ? @"SELECT DISTINCT" : @"SELECT",
	 [projections componentsJoinedByString: @",\n"]];
	if (fromSQL.length > 0) [sql appendFormat: @"\nFROM\n%@", fromSQL];
	if (query.whereExpression != nil) {
		if (![self requireBooleanKindForExpression: query.whereExpression context: context
											 detail: @"A WHERE condition"]) {
			if (error) *error = context.error;
			return nil;
		}
		NSString *whereSQL = [self compileLocalExpression: query.whereExpression context: context];
		if (whereSQL == nil) {
			if (error) *error = context.error;
			return nil;
		}
		[sql appendFormat: @"\nWHERE %@", whereSQL];
	}
	if (query.groupByExpressions.count > 0) {
		NSMutableArray<NSString *> *groups = [NSMutableArray array];
		for (MADQLExpression *expression in query.groupByExpressions) {
			MADQueryValueKind kind = [self inferKindForExpression: expression scale: NULL context: context];
			if (kind == MADQueryValueKindBinary) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorType, @"E_TYPE",
											@"Binary values cannot be grouped in MADQL.",
											context.phase, nil, node.nodeID, nil);
				}
				return nil;
			}
			NSString *groupSQL = [self compileLocalExpression: expression context: context];
			if (groupSQL == nil) {
				if (error) *error = context.error;
				return nil;
			}
			if (kind == MADQueryValueKindNumber) {
				groupSQL = [NSString stringWithFormat: @"(%@) COLLATE mad_decimal", groupSQL];
			}
			[groups addObject: groupSQL];
		}
		[sql appendFormat: @"\nGROUP BY %@", [groups componentsJoinedByString: @", "]];
	}
	if (query.havingExpression != nil) {
		if (![self requireBooleanKindForExpression: query.havingExpression context: context
											 detail: @"A HAVING condition"]) {
			if (error) *error = context.error;
			return nil;
		}
		NSString *havingSQL = [self compileLocalExpression: query.havingExpression context: context];
		if (havingSQL == nil) {
			if (error) *error = context.error;
			return nil;
		}
		[sql appendFormat: @"\nHAVING %@", havingSQL];
	}
	NSError *orderError = nil;
	NSString *orderSQL = [self localOrderTermsForNode: node context: context columns: columns error: &orderError];
	if (orderSQL == nil) {
		if (error) *error = orderError;
		return nil;
	}
	if (orderSQL.length > 0) [sql appendFormat: @"\nORDER BY %@", orderSQL];
	[sql appendString: @";"];
	return sql;
}

- (NSString *)nextLocalTableName {
	_localTableCounter++;
	return [NSString stringWithFormat: @"l%lu", (unsigned long)_localTableCounter];
}

- (BOOL)createLocalTable:(NSString *)tableName
				 columns:(NSArray<MADQueryColumn *> *)columns
				   error:(NSError **)error {
	NSMutableArray<NSString *> *definitions = [NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		NSString *definition = nil;
		switch (column.kind) {
			case MADQueryValueKindInteger:
			case MADQueryValueKindBoolean:
				definition = @"INTEGER";
				break;
			case MADQueryValueKindBinary:
				definition = @"BLOB";
				break;
			case MADQueryValueKindNumber:
				definition = @"TEXT COLLATE mad_decimal";
				break;
			default:
				definition = @"TEXT";
				break;
		}
		[definitions addObject: [NSString stringWithFormat: @"%@ %@",
								 MADQLSQLiteIdentifier(column.key), definition]];
	}
	if (definitions.count == 0) {
		[definitions addObject: [NSString stringWithFormat: @"%@ INTEGER",
								 MADQLSQLiteIdentifier(MADQLDummyRowColumn)]];
	}
	NSString *sql = [NSString stringWithFormat: @"CREATE TABLE %@ (%@);",
					 MADQLSQLiteIdentifier(tableName), [definitions componentsJoinedByString: @", "]];
	char *message = NULL;
	int execResult = sqlite3_exec(_sqlite, sql.UTF8String, NULL, NULL, &message);
	if (execResult != SQLITE_OK) {
		if (MADQLSQLiteResultIsInterrupt(execResult) && [self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else if (error) {
			NSString *detail = message != NULL ? [NSString stringWithUTF8String: message] : @"unknown error";
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"Could not create the local table: %@", detail],
									@"execute", nil, nil, nil);
		}
		if (message != NULL) sqlite3_free(message);
		return NO;
	}
	return YES;
}

- (BOOL)insertRows:(NSArray<NSArray *> *)rows
		  intoTable:(NSString *)tableName
			columns:(NSArray<MADQueryColumn *> *)columns
			  error:(NSError **)error {
	if (rows.count == 0) return YES;
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: MAX(columns.count, (NSUInteger)1)];
	NSMutableArray<NSString *> *placeholders = [NSMutableArray arrayWithCapacity: MAX(columns.count, (NSUInteger)1)];
	if (columns.count == 0) {
		[keys addObject: MADQLSQLiteIdentifier(MADQLDummyRowColumn)];
		[placeholders addObject: @"NULL"];
	}
	for (MADQueryColumn *column in columns) {
		[keys addObject: MADQLSQLiteIdentifier(column.key)];
		[placeholders addObject: @"?"];
	}
	NSString *sql = [NSString stringWithFormat: @"INSERT INTO %@ (%@) VALUES (%@);",
					 MADQLSQLiteIdentifier(tableName),
					 [keys componentsJoinedByString: @", "],
					 [placeholders componentsJoinedByString: @", "]];
	sqlite3_stmt *statement = NULL;
	int prepareResult = sqlite3_prepare_v2(_sqlite, sql.UTF8String, -1, &statement, NULL);
	if (prepareResult != SQLITE_OK) {
		if (MADQLSQLiteResultIsInterrupt(prepareResult) && [self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not prepare the local insert.", @"execute", nil, nil, nil);
		}
		return NO;
	}
	sqlite3_exec(_sqlite, "BEGIN;", NULL, NULL, NULL);
	BOOL success = YES;
	for (NSArray *row in rows) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
			success = NO;
			break;
		}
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
					if (data.length == 0) sqlite3_bind_zeroblob(statement, index, 0);
					else sqlite3_bind_blob(statement, index, data.bytes, (int)data.length, SQLITE_TRANSIENT);
				} break;
				default: {
					NSString *text = [value isKindOfClass: [NSString class]] ? value : [value description];
					NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
					const char *bytes = byteLength > 0 ? text.UTF8String : "";
					sqlite3_bind_text(statement, index, bytes ?: "", (int)byteLength, SQLITE_TRANSIENT);
				} break;
			}
		}
		int stepResult = sqlite3_step(statement);
		if (stepResult != SQLITE_DONE) {
			if (MADQLSQLiteResultIsInterrupt(stepResult) && [self operationWasCancelled]) {
				if (error) *error = [self cancellationError];
			} else if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"Could not store a local row: %s",
										 sqlite3_errmsg(_sqlite)],
										@"execute", nil, nil, nil);
			}
			success = NO;
			break;
		}
		sqlite3_reset(statement);
	}
	sqlite3_finalize(statement);
	if (success) {
		int commitResult = sqlite3_exec(_sqlite, "COMMIT;", NULL, NULL, NULL);
		if (commitResult != SQLITE_OK) {
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
			if (MADQLSQLiteResultIsInterrupt(commitResult) && [self operationWasCancelled]) {
				if (error) *error = [self cancellationError];
			} else if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"Could not commit the local rows: %s",
										 sqlite3_errmsg(_sqlite)],
										@"execute", nil, nil, nil);
			}
			success = NO;
		}
	} else {
		sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
	}
	return success;
}

- (BOOL)materializeRows:(NSArray<NSArray *> *)rows
				forNode:(MADQLBoundNode *)node
				columns:(NSArray<MADQueryColumn *> *)columns
				  error:(NSError **)error {
	NSString *tableName = [self nextLocalTableName];
	if (![self createLocalTable: tableName columns: columns error: error]) return NO;
	if (![self insertRows: rows intoTable: tableName columns: columns error: error]) return NO;
	_localTableByNodeID[node.nodeID] = tableName;
	return YES;
}

- (void)registerResolvedColumns:(NSArray<MADQueryColumn *> *)columns forNode:(MADQLBoundNode *)node {
	_resolvedColumnsByNodeID[node.nodeID] = [columns copy];
	for (NSUInteger i = 0; i < node.outputs.count && i < columns.count; i++) {
		MADQLBoundOutput *output = node.outputs[i];
		MADQueryColumn *column = columns[i];
		output.kind = column.kind;
		output.scale = column.scale;
	}
	MADQLBoundStatement *bound = self.boundStatement;
	if (bound != nil) {
		NSMutableDictionary *map = [bound.columnsByNodeID mutableCopy] ?: [NSMutableDictionary dictionary];
		map[node.nodeID] = [columns copy];
		bound.columnsByNodeID = map;
	}
}

- (void)appendTraceRecordForNode:(MADQLBoundNode *)node
					  sourceName:(NSString *)sourceName
					   sourceSQL:(NSString *)sourceSQL
					 sourceReads:(NSUInteger)sourceReads
				rowsMaterialized:(NSUInteger)rowsMaterialized {
	MADQLExecutionRecord *record = [[MADQLExecutionRecord alloc] init];
	record.nodeID = node.nodeID;
	record.nodeName = node.name;
	record.nodeKind = node.kind;
	record.sourceName = sourceName;
	record.sourceSQL = sourceSQL;
	record.sourceReads = sourceReads;
	record.rowsMaterialized = rowsMaterialized;
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: node.outputs.count];
	for (MADQLBoundOutput *output in node.outputs) [keys addObject: output.key];
	record.outputKeys = keys;
	record.executed = YES;
	[_traceRecords addObject: record];
}

- (id)rawSQLiteValueFromStatement:(sqlite3_stmt *)statement
						   column:(int)column
						  failure:(NSString **)outFailure {
	int type = sqlite3_column_type(statement, column);
	switch (type) {
		case SQLITE_NULL:
			return [NSNull null];
		case SQLITE_INTEGER:
			return @(sqlite3_column_int64(statement, column));
		case SQLITE_FLOAT: {
			double value = sqlite3_column_double(statement, column);
			if (!isfinite(value)) {
				if (outFailure != NULL) *outFailure = @"the non-finite floating value";
				return nil;
			}
			return @(value);
		}
		case SQLITE_TEXT: {
			const unsigned char *text = sqlite3_column_text(statement, column);
			int length = sqlite3_column_bytes(statement, column);
			if (text == NULL) return @"";
			NSString *string = [[NSString alloc] initWithBytes: (const void *)text
													   length: (NSUInteger)length
													 encoding: NSUTF8StringEncoding];
			if (string == nil) {
				if (outFailure != NULL) *outFailure = @"text that is not valid UTF-8";
				return nil;
			}
			return string;
		}
		case SQLITE_BLOB: {
			const void *bytes = sqlite3_column_blob(statement, column);
			int length = sqlite3_column_bytes(statement, column);
			if (bytes == NULL || length <= 0) return [NSData data];
			return [NSData dataWithBytes: bytes length: (NSUInteger)length] ?: [NSData data];
		}
	}
	return [NSNull null];
}

- (NSError *)localStepErrorForMessage:(NSString *)message node:(MADQLBoundNode *)node {
	NSString *lower = message.lowercaseString ?: @"";
	BOOL unrepresentable =
		[lower rangeOfString: @"decimal"].location != NSNotFound ||
		[lower rangeOfString: @"integer overflow"].location != NSNotFound ||
		[lower rangeOfString: @"not an integer"].location != NSNotFound ||
		[lower rangeOfString: @"division by zero"].location != NSNotFound ||
		[lower rangeOfString: @"representable"].location != NSNotFound;
	if (unrepresentable) {
		return MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
							  [NSString stringWithFormat: @"The local query for '%@' failed: %@", node.name, message ?: @""],
							  @"execute", nil, node.nodeID, @"numeric_loss");
	}
	return MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
						  [NSString stringWithFormat: @"The local query for '%@' failed: %@", node.name, message ?: @""],
						  @"execute", nil, node.nodeID, nil);
}

- (NSArray<NSArray *> *)runLocalSQL:(NSString *)sql
							   node:(MADQLBoundNode *)node
							columns:(NSArray<MADQueryColumn *> *)columns
					resolvedColumns:(NSArray<MADQueryColumn *> * _Nullable * _Nullable)outColumns
							  error:(NSError **)error {
	sqlite3_stmt *statement = NULL;
	int prepareResult = sqlite3_prepare_v2(_sqlite, sql.UTF8String, -1, &statement, NULL);
	if (prepareResult != SQLITE_OK) {
		if (statement != NULL) sqlite3_finalize(statement);
		if (MADQLSQLiteResultIsInterrupt(prepareResult) && [self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else {
			NSString *message = [NSString stringWithUTF8String: sqlite3_errmsg(_sqlite)] ?: @"";
			if (error) *error = [self localStepErrorForMessage: message node: node];
		}
		return nil;
	}
	int columnCount = sqlite3_column_count(statement);
	if ((NSUInteger)columnCount != columns.count) {
		sqlite3_finalize(statement);
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"The local query for '%@' returned %d columns for %lu outputs.",
									 node.name, columnCount, (unsigned long)columns.count],
									@"execute", nil, node.nodeID, nil);
		}
		return nil;
	}
	if (_testingLocalSQLWillStepBlock != nil) {
		void (^block)(void) = _testingLocalSQLWillStepBlock;
		_testingLocalSQLWillStepBlock = nil;
		block();
	}
	NSMutableArray<NSArray *> *rows = [NSMutableArray array];
	NSError *localError = nil;
	int stepResult = SQLITE_ROW;
	while ((stepResult = sqlite3_step(statement)) == SQLITE_ROW) {
		if ([self operationWasCancelled]) {
			localError = [self cancellationError];
			break;
		}
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			NSString *rawFailure = nil;
			id raw = [self rawSQLiteValueFromStatement: statement column: (int)c failure: &rawFailure];
			if (raw == nil) {
				localError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
											[NSString stringWithFormat: @"The output '%@' produced %@.",
											 column.key, rawFailure ?: @"an unrepresentable value"],
											@"execute", nil, node.nodeID, @"numeric_loss");
				break;
			}
			if (column.kind == MADQueryValueKindUnknown || column.kind == MADQueryValueKindNull) {
				[values addObject: raw];
			} else {
				NSString *normalizationFailure = nil;
				id value = MADQLNormalizedValue(raw, column.kind, column.scale, &normalizationFailure);
				if (value == nil) {
					localError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												[NSString stringWithFormat: @"The output '%@' produced %@.",
												 column.key, normalizationFailure ?: @"an unrepresentable value"],
												@"execute", nil, node.nodeID, @"numeric_loss");
					break;
				}
				[values addObject: value];
				_temporaryBytes += MADQLApproximateBytesForValue(value);
				if (_maximumTemporaryBytes > 0 && _temporaryBytes > _maximumTemporaryBytes) {
					localError = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
												@"The result exceeded the temporary-storage ceiling.",
												@"execute", nil, node.nodeID, @"budget_exceeded");
					break;
				}
			}
		}
		if (localError != nil) break;
		[rows addObject: values];
	}
	if (localError == nil && stepResult != SQLITE_DONE) {
		if (MADQLSQLiteResultIsInterrupt(stepResult) && [self operationWasCancelled]) {
			localError = [self cancellationError];
		} else {
			NSString *message = [NSString stringWithUTF8String: sqlite3_errmsg(_sqlite)] ?: @"";
			localError = [self localStepErrorForMessage: message node: node];
		}
	}
	sqlite3_finalize(statement);
	if (localError != nil) {
		if (error) *error = localError;
		return nil;
	}

	BOOL hasUnknown = NO;
	for (MADQueryColumn *column in columns) {
		if (column.kind == MADQueryValueKindUnknown || column.kind == MADQueryValueKindNull) {
			hasUnknown = YES;
			break;
		}
	}
	NSArray<MADQueryColumn *> *finalColumns = columns;
	if (hasUnknown) {
		finalColumns = MADQLInferredColumns(columns, rows);
		NSMutableArray *normalizedRows = [NSMutableArray arrayWithCapacity: rows.count];
		for (NSArray *row in rows) {
			NSMutableArray *values = [NSMutableArray arrayWithCapacity: finalColumns.count];
			for (NSUInteger c = 0; c < finalColumns.count; c++) {
				MADQueryColumn *original = columns[c];
				MADQueryColumn *resolved = finalColumns[c];
				id raw = row[c];
				if ((original.kind == MADQueryValueKindUnknown || original.kind == MADQueryValueKindNull) &&
					resolved.kind != MADQueryValueKindUnknown && resolved.kind != MADQueryValueKindNull) {
					NSString *normalizationFailure = nil;
					id value = MADQLNormalizedValue(raw, resolved.kind, resolved.scale, &normalizationFailure);
					if (value == nil) {
						if (error) {
							*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
													[NSString stringWithFormat: @"The output '%@' produced %@.",
													 resolved.key, normalizationFailure ?: @"an unrepresentable value"],
													@"execute", nil, node.nodeID, @"numeric_loss");
						}
						return nil;
					}
					[values addObject: value];
					_temporaryBytes += MADQLApproximateBytesForValue(value);
				} else {
					[values addObject: raw];
				}
			}
			[normalizedRows addObject: values];
		}
		rows = normalizedRows;
		if (_maximumTemporaryBytes > 0 && _temporaryBytes > _maximumTemporaryBytes) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
										@"The result exceeded the temporary-storage ceiling.",
										@"execute", nil, node.nodeID, @"budget_exceeded");
			}
			return nil;
		}
	}
	if (outColumns != NULL) *outColumns = finalColumns;
	return rows;
}

- (BOOL)executeLocalNode:(MADQLBoundNode *)node error:(NSError **)error {
	MADQLCompileContext *context = [self localContextForNode: node error: error];
	NSError *inputError = nil;
	if (![self resolveInputsForLocalNode: node context: context error: &inputError]) {
		if (error) *error = inputError;
		return NO;
	}
	NSArray<MADQueryColumn *> *columns = [self resolveLocalOutputColumnsForNode: node context: context error: error];
	if (columns == nil) return NO;
	NSString *sql = [self localSQLForNode: node context: context columns: columns error: error];
	if (sql == nil) return NO;
	NSArray<MADQueryColumn *> *resolvedColumns = columns;
	NSArray<NSArray *> *rows = [self runLocalSQL: sql node: node columns: columns
								 resolvedColumns: &resolvedColumns error: error];
	if (rows == nil) return NO;
	if (![self materializeRows: rows forNode: node columns: resolvedColumns error: error]) return NO;
	[self registerResolvedColumns: resolvedColumns forNode: node];
	if (node.isRoot || [node.nodeID isEqualToString: self.boundStatement.rootNodeID]) _rootRows = rows;
	[self appendTraceRecordForNode: node
						sourceName: nil
						 sourceSQL: nil
					   sourceReads: 0
				  rowsMaterialized: rows.count];
	return YES;
}

#pragma mark - Root result and paging

- (MADQueryResult *)buildRootResultForNode:(MADQLBoundNode *)root error:(NSError **)error {
	NSArray<MADQueryColumn *> *allColumns = _resolvedColumnsByNodeID[root.nodeID];
	NSArray<NSArray *> *allRows = _rootRows ?: @[];
	if (allColumns == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The root node produced no typed result.", @"execute", nil, root.nodeID, nil);
		}
		return nil;
	}
	NSMutableArray<NSNumber *> *publicIndexes = [NSMutableArray array];
	for (NSUInteger i = 0; i < root.outputs.count && i < allColumns.count; i++) {
		MADQLBoundOutput *output = root.outputs[i];
		if (root.kind == MADQLBoundNodeKindSyntheticScan || !output.isPrivate) {
			[publicIndexes addObject: @(i)];
		}
	}
	if (publicIndexes.count == 0) {
		for (NSUInteger i = 0; i < allColumns.count; i++) [publicIndexes addObject: @(i)];
	}
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray arrayWithCapacity: publicIndexes.count];
	for (NSNumber *index in publicIndexes) [columns addObject: allColumns[index.unsignedIntegerValue]];
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: allRows.count];
	if (publicIndexes.count == allColumns.count) {
		for (NSUInteger i = 0; i < allColumns.count; i++) {
			if (publicIndexes[i].unsignedIntegerValue != i) {
				rows = nil;
				break;
			}
		}
	}
	if (rows == nil) {
		rows = [NSMutableArray arrayWithCapacity: allRows.count];
		for (NSArray *row in allRows) {
			NSMutableArray *selected = [NSMutableArray arrayWithCapacity: publicIndexes.count];
			for (NSNumber *index in publicIndexes) {
				NSUInteger i = index.unsignedIntegerValue;
				[selected addObject: i < row.count ? row[i] : [NSNull null]];
			}
			[rows addObject: selected];
		}
	} else {
		rows = [allRows mutableCopy];
	}
	MADQueryResult *table = [[MADQueryResult alloc] initWithColumns: columns
															   rows: rows
														   rowCount: rows.count
														  truncated: NO];
	return [self pageResult: table];
}

- (MADQueryResult *)pageResult:(MADQueryResult *)result {
	NSArray<MADQueryColumn *> *columns = result.columns;
	NSMutableArray<NSNumber *> *selectedIndexes = [NSMutableArray array];
	if (_options.selectedColumnKeys.count > 0) {
		for (NSString *key in _options.selectedColumnKeys) {
			NSUInteger index = [result indexOfColumnWithKey: key];
			if (index != NSNotFound) [selectedIndexes addObject: @(index)];
		}
	} else {
		for (NSUInteger i = 0; i < columns.count; i++) [selectedIndexes addObject: @(i)];
	}
	NSMutableArray<MADQueryColumn *> *selectedColumns = [NSMutableArray array];
	for (NSNumber *number in selectedIndexes) [selectedColumns addObject: columns[number.unsignedIntegerValue]];

	NSUInteger offset = _options.pageOffset;
	NSUInteger limit = _options.pageLimit;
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
	return [[MADQueryResult alloc] initWithColumns: selectedColumns
											   rows: page
										   rowCount: total
										  truncated: (offset > 0 || end < total)];
}

@end
