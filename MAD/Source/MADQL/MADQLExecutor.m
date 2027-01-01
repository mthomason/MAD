//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLExecutor.m
//  MAD
//

#import "MADQLExecutor.h"
#import "MADQLBindingPrivate.h"
#import "MADQLError.h"

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseSQLProtocol.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <sqlite3.h>
#if defined(__APPLE__)
#import <CoreFoundation/CoreFoundation.h>
#endif

#pragma mark - Small helpers

static NSString *MADQLSQLiteIdentifier(NSString *identifier) {
	NSString *escaped = [identifier stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
}

static NSString * const MADQLDummyRowColumn = @"__madql_row";

static BOOL MADQLSQLiteResultIsInterrupt(int result) {
	return (result & 0xFF) == SQLITE_INTERRUPT;
}

static void MADQLRemoveWorkspacePath(NSString *path) {
	if (path.length == 0) return;
	NSError *removeError = nil;
	if (![[NSFileManager defaultManager] removeItemAtPath: path error: &removeError] &&
		[[NSFileManager defaultManager] fileExistsAtPath: path]) {
		NSLog(@"MADQL workspace cleanup could not remove a temporary item: %@",
			  removeError.localizedDescription ?: @"unknown error");
	}
}

static void MADQLCloseWorkspaceHandle(sqlite3 **handlePointer) {
	if (handlePointer == NULL || *handlePointer == NULL) return;
	sqlite3 *handle = *handlePointer;
	*handlePointer = NULL;
	sqlite3_stmt *statement = sqlite3_next_stmt(handle, NULL);
	while (statement != NULL) {
		sqlite3_finalize(statement);
		statement = sqlite3_next_stmt(handle, NULL);
	}
	int closeResult = sqlite3_close(handle);
	if (closeResult != SQLITE_OK) {
		const char *message = sqlite3_errmsg(handle);
		NSLog(@"MADQL workspace handle could not be closed cleanly (%d): %s",
			  closeResult, message != NULL ? message : "");
	}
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
			if (MADDecimalCanonicalString(text) == nil) {
				if (failure != NULL) *failure = @"a value that is not a representable decimal";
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
			MADQueryValueKind originalKind = kind;
			BOOL sawValue = NO;
			kind = MADQueryValueKindUnknown;
			for (NSArray *row in rows) {
				id value = c < row.count ? row[c] : nil;
				if (value == nil || [value isKindOfClass: [NSNull class]]) continue;
				kind = MADQLKindForValue(value);
				sawValue = YES;
				break;
			}
			// An untyped NULL-literal column stays Null when every row is NULL so a
			// compound operand can adopt its sibling's known type instead of becoming
			// an unresolvable Unknown column at runtime.
			if (!sawValue && originalKind == MADQueryValueKindNull) kind = MADQueryValueKindNull;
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

static NSString *MADQLSourceErrorDetail(NSError *underlying) {
	if (underlying == nil) return @"unknown error";
	NSString *description = underlying.localizedDescription ?: @"";
	NSString *reason = underlying.localizedFailureReason ?: @"";
	BOOL descriptionIsGeneric = description.length == 0 || [description isEqualToString: @"Error"];
	if (descriptionIsGeneric) {
		if (reason.length > 0 && ![reason isEqualToString: @"Error"]) return reason;
		return description.length > 0 ? description : @"unknown error";
	}
	if (reason.length > 0 && ![reason isEqualToString: @"Error"] &&
		![reason isEqualToString: description] && ![description containsString: reason]) {
		return [NSString stringWithFormat: @"%@ — %@", description, reason];
	}
	return description;
}

static NSError *MADQLSourceQueryError(NSError *underlying, NSString *sourceName, NSString *querySymbol) {
	NSError *wrapped = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
									  [NSString stringWithFormat: @"The source '%@' could not run the query: %@",
									   sourceName ?: @"", MADQLSourceErrorDetail(underlying)],
									  @"execute", sourceName, querySymbol, nil);
	if (underlying == nil) return wrapped;
	NSMutableDictionary *userInfo = [wrapped.userInfo mutableCopy];
	userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: wrapped.domain code: wrapped.code userInfo: userInfo];
}

static NSString *MADQLRedactedText(NSString *text, NSArray<NSString *> *secrets) {
	if (text.length == 0 || secrets.count == 0) return text;
	NSMutableString *redacted = [text mutableCopy];
	for (NSString *secret in secrets) {
		if (secret.length == 0) continue;
		[redacted replaceOccurrencesOfString: secret
								  withString: @"?"
									 options: NSLiteralSearch
									   range: NSMakeRange(0, redacted.length)];
	}
	return [redacted copy];
}

static NSError *MADQLSanitizedError(NSError *error, NSArray<NSString *> *secrets, NSUInteger depth) {
	if (error == nil || secrets.count == 0 || depth > 4) return error;
	NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	for (id key in [info copy]) {
		id value = info[key];
		if ([value isKindOfClass: [NSString class]]) {
			info[key] = MADQLRedactedText(value, secrets);
		} else if ([value isKindOfClass: [NSError class]]) {
			info[key] = MADQLSanitizedError(value, secrets, depth + 1);
		}
	}
	return [NSError errorWithDomain: error.domain code: error.code userInfo: info];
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
	// Zero is exactly representable at every scale. Normalize unconditionally:
	// GNUstep's stringValue for zero can carry a high exponent scale, which
	// would otherwise be rejected as non-representable at the requested scale.
	if ([number compare: [NSDecimalNumber zero]] == NSOrderedSame) {
		if (outText != NULL) {
			*outText = scale == 0 ? @"0" : MADQueryStringAtScale(@"0", (int16_t)scale);
		}
		return YES;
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
	@autoreleasepool {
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
	@autoreleasepool {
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
	@autoreleasepool {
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
	@autoreleasepool {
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
	@autoreleasepool {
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
}

static void MADQLDecimalCompareFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	@autoreleasepool {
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
}

static int MADQLDecimalCollation(void *context, int leftLength, const void *leftBytes,
								 int rightLength, const void *rightBytes) {
	(void)context;
	@autoreleasepool {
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
	@autoreleasepool {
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
}

#pragma mark - Stage 3D scalar and cast functions

static void MADQLResultError(sqlite3_context *context, NSString *message) {
	sqlite3_result_error(context, (message ?: @"MADQL function failed.").UTF8String, -1);
}

static BOOL MADQLParameterValidateDateText(NSString *text);
static BOOL MADQLParameterValidateTimeText(NSString *text);
static BOOL MADQLParameterValidateTimestampText(NSString *text, BOOL offsetAware);
static NSString *MADQLCanonicalTemporalText(MADQLParameterTypeKind typeKind, NSString *text);

static BOOL MADQLUTF8ScalarAt(const unsigned char *bytes, int length, int offset, int *outWidth) {
	if (offset >= length) return NO;
	unsigned char first = bytes[offset];
	if (first < 0x80) { *outWidth = 1; return YES; }
	if (first >= 0xC2 && first <= 0xDF) {
		if (offset + 1 > length - 1) return NO;
		unsigned char b1 = bytes[offset + 1];
		if ((b1 & 0xC0) != 0x80) return NO;
		*outWidth = 2; return YES;
	}
	if (first >= 0xE0 && first <= 0xEF) {
		if (offset + 2 > length - 1) return NO;
		unsigned char b1 = bytes[offset + 1], b2 = bytes[offset + 2];
		if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return NO;
		if (first == 0xE0 && b1 < 0xA0) return NO;
		if (first == 0xED && b1 >= 0xA0) return NO;
		*outWidth = 3; return YES;
	}
	if (first >= 0xF0 && first <= 0xF4) {
		if (offset + 3 > length - 1) return NO;
		unsigned char b1 = bytes[offset + 1], b2 = bytes[offset + 2], b3 = bytes[offset + 3];
		if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return NO;
		if (first == 0xF0 && b1 < 0x90) return NO;
		if (first == 0xF4 && b1 >= 0x90) return NO;
		*outWidth = 4; return YES;
	}
	return NO;
}

static BOOL MADQLTextBytesFromValue(sqlite3_value *value, const unsigned char **outBytes, int *outLength, BOOL *outIsNull) {
	*outBytes = NULL; *outLength = 0; *outIsNull = NO;
	int type = sqlite3_value_type(value);
	if (type == SQLITE_NULL) { *outIsNull = YES; return YES; }
	if (type != SQLITE_TEXT) return NO;
	const unsigned char *bytes = sqlite3_value_text(value);
	int length = sqlite3_value_bytes(value);
	if (bytes == NULL && length > 0) return NO;
	*outBytes = bytes != NULL ? bytes : (const unsigned char *)"";
	*outLength = length;
	return YES;
}

static void MADQLASCIIUpperFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	const unsigned char *bytes = NULL; int length = 0; BOOL isNull = NO;
	if (!MADQLTextBytesFromValue(values[0], &bytes, &length, &isNull)) {
		MADQLResultError(context, @"MADQL argument: UPPER requires a text value.");
		return;
	}
	if (isNull) { sqlite3_result_null(context); return; }
	unsigned char *copy = malloc((size_t)(length > 0 ? length : 1));
	if (copy == NULL) { MADQLResultError(context, @"MADQL argument: out of memory."); return; }
	for (int index = 0; index < length; index++) {
		unsigned char byte = bytes[index];
		if (byte >= 'a' && byte <= 'z') byte = (unsigned char)(byte - ('a' - 'A'));
		copy[index] = byte;
	}
	sqlite3_result_text(context, (const char *)copy, length, free);
}

static void MADQLASCIILowerFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	const unsigned char *bytes = NULL; int length = 0; BOOL isNull = NO;
	if (!MADQLTextBytesFromValue(values[0], &bytes, &length, &isNull)) {
		MADQLResultError(context, @"MADQL argument: LOWER requires a text value.");
		return;
	}
	if (isNull) { sqlite3_result_null(context); return; }
	unsigned char *copy = malloc((size_t)(length > 0 ? length : 1));
	if (copy == NULL) { MADQLResultError(context, @"MADQL argument: out of memory."); return; }
	for (int index = 0; index < length; index++) {
		unsigned char byte = bytes[index];
		if (byte >= 'A' && byte <= 'Z') byte = (unsigned char)(byte + ('a' - 'A'));
		copy[index] = byte;
	}
	sqlite3_result_text(context, (const char *)copy, length, free);
}

static void MADQLTrimFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	const unsigned char *bytes = NULL; int length = 0; BOOL isNull = NO;
	if (!MADQLTextBytesFromValue(values[0], &bytes, &length, &isNull)) {
		MADQLResultError(context, @"MADQL argument: TRIM requires a text value.");
		return;
	}
	if (isNull) { sqlite3_result_null(context); return; }
	int start = 0, end = length;
	while (start < end && bytes[start] == 0x20) start++;
	while (end > start && bytes[end - 1] == 0x20) end--;
	sqlite3_result_text(context, (const char *)(bytes + start), end - start, SQLITE_TRANSIENT);
}

static void MADQLLengthFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	const unsigned char *bytes = NULL; int length = 0; BOOL isNull = NO;
	if (!MADQLTextBytesFromValue(values[0], &bytes, &length, &isNull)) {
		MADQLResultError(context, @"MADQL argument: LENGTH requires a text value.");
		return;
	}
	if (isNull) { sqlite3_result_null(context); return; }
	int offset = 0; int scalarCount = 0;
	while (offset < length) {
		int width = 0;
		if (!MADQLUTF8ScalarAt(bytes, length, offset, &width)) {
			MADQLResultError(context, @"MADQL argument: LENGTH requires valid UTF-8 text.");
			return;
		}
		offset += width;
		scalarCount++;
	}
	sqlite3_result_int64(context, (sqlite3_int64)scalarCount);
}

static void MADQLSubstringFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 2 || count > 3) { sqlite3_result_null(context); return; }
	const unsigned char *bytes = NULL; int length = 0; BOOL isNull = NO;
	if (!MADQLTextBytesFromValue(values[0], &bytes, &length, &isNull)) {
		MADQLResultError(context, @"MADQL argument: SUBSTRING requires a text value.");
		return;
	}
	BOOL anyNull = isNull;
	int64_t start = 0;
	BOOL startNull = NO;
	if (sqlite3_value_type(values[1]) == SQLITE_NULL) {
		startNull = YES; anyNull = YES;
	} else {
		NSString *failure = nil;
		if (!MADQLIntegerSQLValue(values[1], &start, &failure)) {
			MADQLResultError(context, @"MADQL argument: SUBSTRING start must be an integer.");
			return;
		}
	}
	int64_t requestedLength = 0;
	BOOL haveLength = count == 3;
	BOOL lengthNull = NO;
	if (haveLength) {
		if (sqlite3_value_type(values[2]) == SQLITE_NULL) {
			lengthNull = YES; anyNull = YES;
		} else {
			NSString *failure = nil;
			if (!MADQLIntegerSQLValue(values[2], &requestedLength, &failure)) {
				MADQLResultError(context, @"MADQL argument: SUBSTRING length must be an integer.");
				return;
			}
		}
	}
	(void)startNull; (void)lengthNull;
	if (anyNull) { sqlite3_result_null(context); return; }
	if (start < 1) {
		MADQLResultError(context, @"MADQL argument: SUBSTRING start must be at least 1.");
		return;
	}
	if (haveLength && requestedLength < 0) {
		MADQLResultError(context, @"MADQL argument: SUBSTRING length must not be negative.");
		return;
	}
	// Validate the whole value and locate the requested scalar range in one pass
	// without allocating a per-scalar offset array.
	uint64_t startIndex = (uint64_t)start;
	uint64_t endTarget = 0;
	BOOL overflowEnd = NO;
	if (haveLength) {
		uint64_t span = (uint64_t)requestedLength;
		if (span > UINT64_MAX - startIndex) overflowEnd = YES;
		else endTarget = startIndex + span;
	}
	int offset = 0;
	uint64_t scalarCount = 0;
	NSUInteger beginByte = NSNotFound;
	NSUInteger endByte = NSNotFound;
	while (offset < length) {
		uint64_t position = scalarCount + 1;
		if (position == startIndex) beginByte = (NSUInteger)offset;
		if (haveLength && !overflowEnd && endTarget != 0 && position == endTarget) endByte = (NSUInteger)offset;
		int width = 0;
		if (!MADQLUTF8ScalarAt(bytes, length, offset, &width)) {
			MADQLResultError(context, @"MADQL argument: SUBSTRING requires valid UTF-8 text.");
			return;
		}
		offset += width;
		scalarCount++;
	}
	if (startIndex > scalarCount) {
		sqlite3_result_text(context, "", 0, SQLITE_STATIC);
		return;
	}
	if (haveLength && requestedLength == 0) {
		sqlite3_result_text(context, "", 0, SQLITE_STATIC);
		return;
	}
	if (beginByte == NSNotFound) beginByte = (NSUInteger)length;
	if (!haveLength || overflowEnd || endTarget > scalarCount) {
		endByte = (NSUInteger)length;
	}
	if (endByte == NSNotFound) endByte = (NSUInteger)length;
	if (endByte < beginByte) endByte = beginByte;
	sqlite3_result_text(context, (const char *)(bytes + beginByte), (int)(endByte - beginByte), SQLITE_TRANSIENT);
}

static BOOL MADQLCastStrictDecimalText(NSString *text, NSString **outFixed, NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	if (text.length == 0) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not a valid exact decimal.";
		return NO;
	}
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding allowLossyConversion: NO];
	if (data == nil) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not valid UTF-8.";
		return NO;
	}
	const unsigned char *bytes = data.bytes;
	NSUInteger length = data.length;
	NSUInteger index = 0;
	if (index < length && (bytes[index] == '+' || bytes[index] == '-')) index++;
	NSUInteger intStart = index;
	while (index < length && bytes[index] >= '0' && bytes[index] <= '9') index++;
	NSUInteger intDigits = index - intStart;
	NSUInteger fracDigits = 0;
	if (index < length && bytes[index] == '.') {
		index++;
		NSUInteger fracStart = index;
		while (index < length && bytes[index] >= '0' && bytes[index] <= '9') index++;
		fracDigits = index - fracStart;
		if (fracDigits == 0) {
			if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not a valid exact decimal.";
			return NO;
		}
	}
	if (index != length || (intDigits == 0 && fracDigits == 0)) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not a valid exact decimal.";
		return NO;
	}
	return MADQLDecimalParseString(text, NULL, NULL, outFixed, outFailure);
}

static BOOL MADQLCastSplitFixed(NSString *fixed, BOOL *outNegative, NSString **outInteger, NSString **outFraction) {
	NSString *body = fixed ?: @"";
	BOOL negative = NO;
	if ([body hasPrefix: @"-"]) { negative = YES; body = [body substringFromIndex: 1]; }
	NSRange dot = [body rangeOfString: @"."];
	NSString *integerPart = dot.location == NSNotFound ? body : [body substringToIndex: dot.location];
	NSString *fractionPart = dot.location == NSNotFound ? @"" : [body substringFromIndex: dot.location + 1];
	NSUInteger leading = 0;
	while (leading + 1 < integerPart.length && [integerPart characterAtIndex: leading] == '0') leading++;
	if (leading > 0) integerPart = [integerPart substringFromIndex: leading];
	if (integerPart.length == 0) integerPart = @"0";
	*outNegative = negative;
	*outInteger = integerPart;
	*outFraction = fractionPart;
	return YES;
}

static BOOL MADQLCastIsAllZero(NSString *text) {
	for (NSUInteger index = 0; index < text.length; index++) {
		if ([text characterAtIndex: index] != '0') return NO;
	}
	return YES;
}

static BOOL MADQLCastFormatDecimalAtScale(NSString *fixed, NSInteger targetScale, NSInteger precision,
										  NSString **outText, NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	if (targetScale < 0 || targetScale > 38 || precision < 1 || precision > 38 || targetScale > precision) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the DECIMAL target is outside the supported range.";
		return NO;
	}
	BOOL negative = NO; NSString *integerPart = nil; NSString *fractionPart = nil;
	MADQLCastSplitFixed(fixed, &negative, &integerPart, &fractionPart);
	if ((NSInteger)fractionPart.length > targetScale) {
		NSString *extra = [fractionPart substringFromIndex: (NSUInteger)targetScale];
		if (!MADQLCastIsAllZero(extra)) {
			if (outFailure != NULL)
				*outFailure = [NSString stringWithFormat: @"MADQL cast: the value is not exactly representable at DECIMAL scale %ld.", (long)targetScale];
			return NO;
		}
		fractionPart = [fractionPart substringToIndex: (NSUInteger)targetScale];
	}
	NSMutableString *fraction = [fractionPart mutableCopy];
	while ((NSInteger)fraction.length < targetScale) [fraction appendString: @"0"];
	NSInteger integerDigits = ([integerPart isEqualToString: @"0"] ? 0 : (NSInteger)integerPart.length);
	if (integerDigits > precision - targetScale) {
		if (outFailure != NULL)
			*outFailure = [NSString stringWithFormat: @"MADQL cast: the value does not fit DECIMAL(%ld, %ld).", (long)precision, (long)targetScale];
		return NO;
	}
	BOOL zero = [integerPart isEqualToString: @"0"] && MADQLCastIsAllZero(fraction);
	if (zero) negative = NO;
	NSString *text = nil;
	if (targetScale == 0) text = [NSString stringWithFormat: @"%@%@", negative ? @"-" : @"", integerPart];
	else text = [NSString stringWithFormat: @"%@%@.%@", negative ? @"-" : @"", integerPart, fraction];
	if (outText != NULL) *outText = text;
	return YES;
}

static BOOL MADQLCastIntegerValue(sqlite3_value *value, NSString *fixedOrText, BOOL fromText,
								   int64_t *outValue, NSString **outFailure) {
	(void)value;
	NSString *fixed = fixedOrText;
	if (fromText) {
		if (!MADQLCastStrictDecimalText(fixedOrText, &fixed, outFailure)) return NO;
	}
	BOOL negative = NO; NSString *integerPart = nil; NSString *fractionPart = nil;
	MADQLCastSplitFixed(fixed, &negative, &integerPart, &fractionPart);
	if (!MADQLCastIsAllZero(fractionPart)) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the value is not an exact integer.";
		return NO;
	}
	NSString *signedText = [NSString stringWithFormat: @"%@%@", negative && ![integerPart isEqualToString: @"0"] ? @"-" : @"", integerPart];
	const char *bytes = signedText.UTF8String;
	long long parsed = 0;
	if (bytes == NULL || !MADQLStrictIntegerText(bytes, strlen(bytes), &parsed)) {
		if (outFailure != NULL) *outFailure = @"MADQL numeric: the value is outside the signed 64-bit integer range.";
		return NO;
	}
	*outValue = (int64_t)parsed;
	return YES;
}

static BOOL MADQLFloorCeilingFixed(NSString *fixed, BOOL ceiling, NSString **outText, NSString **outFailure) {
	BOOL negative = NO; NSString *integerPart = nil; NSString *fractionPart = nil;
	MADQLCastSplitFixed(fixed, &negative, &integerPart, &fractionPart);
	if (MADQLCastIsAllZero(fractionPart)) {
		*outText = [NSString stringWithFormat: @"%@%@", negative && ![integerPart isEqualToString: @"0"] ? @"-" : @"", integerPart];
		return YES;
	}
	// Increment the magnitude's integer part when moving away from zero.
	NSMutableString *magnitude = [integerPart mutableCopy];
	BOOL increment = (!negative && ceiling) || (negative && !ceiling);
	if (increment) {
		for (NSInteger index = (NSInteger)magnitude.length - 1; index >= 0; index--) {
			unichar c = [magnitude characterAtIndex: (NSUInteger)index];
			if (c < '9') {
				[magnitude replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1)
										 withString: [NSString stringWithFormat: @"%C", (unichar)(c + 1)]];
				break;
			}
			[magnitude replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1) withString: @"0"];
			if (index == 0) [magnitude insertString: @"1" atIndex: 0];
		}
	}
	BOOL zero = MADQLCastIsAllZero(magnitude);
	BOOL resultNegative = negative && !zero && (increment || ![integerPart isEqualToString: @"0"]);
	*outText = [NSString stringWithFormat: @"%@%@", resultNegative ? @"-" : @"", magnitude];
	// Validate representability and precision.
	NSString *canonical = nil;
	NSString *failure = nil;
	if (!MADQLDecimalParseString(*outText, NULL, NULL, &canonical, &failure)) {
		if (outFailure != NULL) *outFailure = failure ?: @"MADQL numeric: the result is not representable.";
		return NO;
	}
	*outText = canonical;
	return YES;
}

static BOOL MADQLRoundDecimalFixed(NSString *fixed, int64_t digits, NSString **outText, NSString **outFailure) {
	if (digits < -38 || digits > 38) {
		if (outFailure != NULL) *outFailure = @"MADQL argument: ROUND digit count is outside the supported range.";
		return NO;
	}
	BOOL negative = NO; NSString *integerPart = nil; NSString *fractionPart = nil;
	MADQLCastSplitFixed(fixed, &negative, &integerPart, &fractionPart);
	NSString *resultBody = nil;
	if (digits >= 0) {
		NSInteger d = (NSInteger)digits;
		if (d >= (NSInteger)fractionPart.length) {
			resultBody = fixed;
		} else {
			NSString *keptFraction = [fractionPart substringToIndex: (NSUInteger)d];
			unichar next = [fractionPart characterAtIndex: (NSUInteger)d];
			NSMutableString *digitsText = [NSMutableString stringWithFormat: @"%@%@", integerPart, keptFraction];
			if (next >= '5') {
				BOOL carried = NO;
				for (NSInteger index = (NSInteger)digitsText.length - 1; index >= 0; index--) {
					unichar c = [digitsText characterAtIndex: (NSUInteger)index];
					if (c < '9') {
						[digitsText replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1)
												  withString: [NSString stringWithFormat: @"%C", (unichar)(c + 1)]];
						carried = YES;
						break;
					}
					[digitsText replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1) withString: @"0"];
				}
				if (!carried) [digitsText insertString: @"1" atIndex: 0];
			}
			NSInteger fracDigits = d;
			NSInteger cut = (NSInteger)digitsText.length - fracDigits;
			if (cut <= 0) {
				NSMutableString *padded = [NSMutableString stringWithString: @"0"];
				for (NSInteger j = 0; j < -cut; j++) [padded appendString: @"0"];
				[padded appendString: digitsText];
				digitsText = padded;
				cut = 0;
			}
			NSString *newInt = [digitsText substringToIndex: (NSUInteger)cut];
			NSString *newFrac = [digitsText substringFromIndex: (NSUInteger)cut];
			BOOL zero = MADQLCastIsAllZero(newInt) && MADQLCastIsAllZero(newFrac);
			if (zero) {
				resultBody = @"0";
			} else if (fracDigits == 0) {
				resultBody = [NSString stringWithFormat: @"%@%@", negative ? @"-" : @"", newInt];
			} else {
				resultBody = [NSString stringWithFormat: @"%@%@.%@", negative ? @"-" : @"", newInt, newFrac];
			}
		}
	} else {
		NSInteger k = (NSInteger)(-digits);
		NSInteger len = (NSInteger)integerPart.length;
		if (len < k) {
			resultBody = @"0";
		} else {
			NSInteger keepLen = len - k;
			NSMutableString *kept = [NSMutableString stringWithString: [integerPart substringToIndex: (NSUInteger)keepLen]];
			unichar next = [integerPart characterAtIndex: (NSUInteger)keepLen];
			if (next >= '5') {
				if (kept.length == 0) {
					[kept appendString: @"1"];
				} else {
					BOOL carried = NO;
					for (NSInteger index = (NSInteger)kept.length - 1; index >= 0; index--) {
						unichar c = [kept characterAtIndex: (NSUInteger)index];
						if (c < '9') {
							[kept replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1)
												withString: [NSString stringWithFormat: @"%C", (unichar)(c + 1)]];
							carried = YES;
							break;
						}
						[kept replaceCharactersInRange: NSMakeRange((NSUInteger)index, 1) withString: @"0"];
					}
					if (!carried) [kept insertString: @"1" atIndex: 0];
				}
			}
			if ([kept isEqualToString: @""]) kept = [NSMutableString stringWithString: @"0"];
			for (NSInteger j = 0; j < k; j++) [kept appendString: @"0"];
			BOOL zero = MADQLCastIsAllZero(kept);
			resultBody = [NSString stringWithFormat: @"%@%@", negative && !zero ? @"-" : @"", kept];
		}
	}
	NSString *canonical = nil;
	NSString *failure = nil;
	if (!MADQLDecimalParseString(resultBody, NULL, NULL, &canonical, &failure)) {
		if (outFailure != NULL) *outFailure = failure ?: @"MADQL numeric: the rounded result is not representable.";
		return NO;
	}
	if (outText != NULL) *outText = canonical;
	return YES;
}

static void MADQLDecimalAbsFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) { sqlite3_result_null(context); return; }
	@autoreleasepool {
		NSString *fixed = nil; NSString *failure = nil;
		if (!MADQLDecimalSQLValueFixed(values[0], NULL, NULL, &fixed, &failure)) {
			MADQLResultError(context, failure ?: @"MADQL numeric: the value is not an exact decimal.");
			return;
		}
		if ([fixed hasPrefix: @"-"]) fixed = [fixed substringFromIndex: 1];
		if ([fixed isEqualToString: @"-0"]) fixed = @"0";
		sqlite3_result_text(context, fixed.UTF8String, -1, SQLITE_TRANSIENT);
	}
}

static void MADQLDecimalFloorFunc(sqlite3_context *context, int count, sqlite3_value **values, BOOL ceiling) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) { sqlite3_result_null(context); return; }
	@autoreleasepool {
		NSString *fixed = nil; NSString *failure = nil;
		if (!MADQLDecimalSQLValueFixed(values[0], NULL, NULL, &fixed, &failure)) {
			MADQLResultError(context, failure ?: @"MADQL numeric: the value is not an exact decimal.");
			return;
		}
		NSString *result = nil;
		if (!MADQLFloorCeilingFixed(fixed, ceiling, &result, &failure)) {
			MADQLResultError(context, failure ?: @"MADQL numeric: the result is not representable.");
			return;
		}
		sqlite3_result_text(context, result.UTF8String, -1, SQLITE_TRANSIENT);
	}
}

static void MADQLDecimalFloorWrapper(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalFloorFunc(context, count, values, NO);
}

static void MADQLDecimalCeilingWrapper(sqlite3_context *context, int count, sqlite3_value **values) {
	MADQLDecimalFloorFunc(context, count, values, YES);
}

static void MADQLDecimalRoundFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || count > 2 || sqlite3_value_type(values[0]) == SQLITE_NULL ||
		(count == 2 && sqlite3_value_type(values[1]) == SQLITE_NULL)) {
		sqlite3_result_null(context);
		return;
	}
	@autoreleasepool {
		NSString *fixed = nil; NSString *failure = nil;
		if (!MADQLDecimalSQLValueFixed(values[0], NULL, NULL, &fixed, &failure)) {
			MADQLResultError(context, failure ?: @"MADQL numeric: the value is not an exact decimal.");
			return;
		}
		int64_t digits = 0;
		if (count == 2 && !MADQLIntegerSQLValue(values[1], &digits, &failure)) {
			MADQLResultError(context, @"MADQL argument: ROUND digit count must be an integer.");
			return;
		}
		NSString *result = nil;
		if (!MADQLRoundDecimalFixed(fixed, digits, &result, &failure)) {
			MADQLResultError(context, failure ?: @"MADQL numeric: the rounded value is not representable.");
			return;
		}
		sqlite3_result_text(context, result.UTF8String, -1, SQLITE_TRANSIENT);
	}
}

static BOOL MADQLInt64AbsChecked(int64_t value, int64_t *result) {
	if (value == INT64_MIN) return NO;
	*result = value < 0 ? -value : value;
	return YES;
}

static void MADQLIntAbsFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || sqlite3_value_type(values[0]) == SQLITE_NULL) { sqlite3_result_null(context); return; }
	int64_t value = 0; NSString *failure = nil;
	if (!MADQLIntegerSQLValue(values[0], &value, &failure)) {
		MADQLResultError(context, @"MADQL argument: ABS requires an integer value.");
		return;
	}
	int64_t result = 0;
	if (!MADQLInt64AbsChecked(value, &result)) {
		MADQLResultError(context, @"MADQL numeric: integer overflow in 64-bit ABS.");
		return;
	}
	sqlite3_result_int64(context, (sqlite3_int64)result);
}

static void MADQLIntRemFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL || sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	int64_t left = 0, right = 0; NSString *failure = nil;
	if (!MADQLIntegerSQLValue(values[0], &left, &failure) || !MADQLIntegerSQLValue(values[1], &right, &failure)) {
		MADQLResultError(context, @"MADQL argument: remainder requires integer operands.");
		return;
	}
	if (right == 0) {
		MADQLResultError(context, @"MADQL numeric: remainder by zero is not allowed.");
		return;
	}
	if (left == INT64_MIN && right == -1) {
		sqlite3_result_int64(context, 0);
		return;
	}
	sqlite3_result_int64(context, (sqlite3_int64)(left % right));
}

static BOOL MADQLParseInt64ForRound(sqlite3_value *value, int64_t *outValue) {
	int type = sqlite3_value_type(value);
	if (type != SQLITE_INTEGER) return NO;
	*outValue = (int64_t)sqlite3_value_int64(value);
	return YES;
}

static BOOL MADQLRoundInt64(int64_t value, int64_t digits, int64_t *outValue, BOOL *outOverflow) {
	*outOverflow = NO;
	if (digits >= 0) { *outValue = value; return YES; }
	if (digits < -19) { *outValue = 0; return YES; }
	NSInteger k = (NSInteger)(-digits);
	if (k == 0) { *outValue = value; return YES; }
	uint64_t magnitude = value < 0 ? (uint64_t)(-(value + 1)) + 1 : (uint64_t)value;
	if (k > 18) {
		// k == 19: divisor 10^19 is not a signed 64-bit value.
		uint64_t threshold = (uint64_t)5000000000000000000ULL;
		if (magnitude < threshold) { *outValue = 0; return YES; }
		*outOverflow = YES;
		return NO;
	}
	uint64_t divisor = 1;
	for (NSInteger i = 0; i < k; i++) divisor *= 10ULL;
	uint64_t quotient = magnitude / divisor;
	uint64_t remainder = magnitude % divisor;
	uint64_t half = divisor / 2;
	if (remainder >= half) {
		if (quotient + 1 > (uint64_t)INT64_MAX / divisor) { *outOverflow = YES; return NO; }
		quotient += 1;
	}
	uint64_t rounded = quotient * divisor;
	if (value < 0) {
		if (rounded > (uint64_t)INT64_MAX + 1ULL) { *outOverflow = YES; return NO; }
		if (rounded == (uint64_t)INT64_MAX + 1ULL) *outValue = INT64_MIN;
		else *outValue = -(int64_t)rounded;
	} else {
		if (rounded > (uint64_t)INT64_MAX) { *outOverflow = YES; return NO; }
		*outValue = (int64_t)rounded;
	}
	return YES;
}

static void MADQLIntRoundFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || count > 2 || sqlite3_value_type(values[0]) == SQLITE_NULL ||
		(count == 2 && sqlite3_value_type(values[1]) == SQLITE_NULL)) {
		sqlite3_result_null(context);
		return;
	}
	int64_t value = 0, digits = 0;
	if (!MADQLParseInt64ForRound(values[0], &value)) {
		MADQLResultError(context, @"MADQL argument: ROUND requires an integer value.");
		return;
	}
	if (count == 2 && !MADQLParseInt64ForRound(values[1], &digits)) {
		MADQLResultError(context, @"MADQL argument: ROUND digit count must be an integer.");
		return;
	}
	if (digits < -38 || digits > 38) {
		MADQLResultError(context, @"MADQL argument: ROUND digit count is outside the supported range.");
		return;
	}
	int64_t result = 0; BOOL overflow = NO;
	if (!MADQLRoundInt64(value, digits, &result, &overflow) || overflow) {
		MADQLResultError(context, @"MADQL numeric: integer overflow in 64-bit ROUND.");
		return;
	}
	sqlite3_result_int64(context, (sqlite3_int64)result);
}

static void MADQLAbsDynamicFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	int type = sqlite3_value_type(values[0]);
	if (type == SQLITE_NULL) { sqlite3_result_null(context); return; }
	if (type == SQLITE_INTEGER) { MADQLIntAbsFunc(context, count, values); return; }
	MADQLDecimalAbsFunc(context, count, values);
}

static void MADQLCeilingDynamicFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	int type = sqlite3_value_type(values[0]);
	if (type == SQLITE_NULL) { sqlite3_result_null(context); return; }
	if (type == SQLITE_INTEGER) { sqlite3_result_value(context, values[0]); return; }
	MADQLDecimalCeilingWrapper(context, count, values);
}

static void MADQLFloorDynamicFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) { sqlite3_result_null(context); return; }
	int type = sqlite3_value_type(values[0]);
	if (type == SQLITE_NULL) { sqlite3_result_null(context); return; }
	if (type == SQLITE_INTEGER) { sqlite3_result_value(context, values[0]); return; }
	MADQLDecimalFloorWrapper(context, count, values);
}

static void MADQLRoundDynamicFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1 || count > 2) { sqlite3_result_null(context); return; }
	int type = sqlite3_value_type(values[0]);
	if (type == SQLITE_NULL || (count == 2 && sqlite3_value_type(values[1]) == SQLITE_NULL)) {
		sqlite3_result_null(context);
		return;
	}
	if (type == SQLITE_INTEGER) MADQLIntRoundFunc(context, count, values);
	else MADQLDecimalRoundFunc(context, count, values);
}

static void MADQLNullIfFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 3 || sqlite3_value_type(values[0]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	if (sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_value(context, values[0]);
		return;
	}
	int mode = sqlite3_value_int(values[2]);
	BOOL equal = NO;
	@autoreleasepool {
		if (mode == 0) {
			NSDecimalNumber *left = nil; NSDecimalNumber *right = nil; NSString *failure = nil;
			if (!MADQLDecimalSQLValue(values[0], &left, NULL, &failure) ||
				!MADQLDecimalSQLValue(values[1], &right, NULL, &failure)) {
				MADQLResultError(context, failure ?: @"MADQL numeric: NULLIF requires exact numeric operands.");
				return;
			}
			equal = [left compare: right] == NSOrderedSame;
		} else if (mode == 1) {
			const unsigned char *left = sqlite3_value_text(values[0]);
			int leftLength = sqlite3_value_bytes(values[0]);
			const unsigned char *right = sqlite3_value_text(values[1]);
			int rightLength = sqlite3_value_bytes(values[1]);
			if (left == NULL || right == NULL) {
				MADQLResultError(context, @"MADQL argument: NULLIF requires text operands.");
				return;
			}
			if (leftLength != rightLength) equal = NO;
			else equal = leftLength == 0 || memcmp(left, right, (size_t)leftLength) == 0;
		} else if (mode == 2) {
			int64_t left = 0, right = 0; NSString *failure = nil;
			if (!MADQLIntegerSQLValue(values[0], &left, &failure) ||
				!MADQLIntegerSQLValue(values[1], &right, &failure)) {
				MADQLResultError(context, @"MADQL argument: NULLIF requires boolean operands.");
				return;
			}
			equal = left == right;
		} else {
			int leftType = sqlite3_value_type(values[0]);
			int rightType = sqlite3_value_type(values[1]);
			if (leftType == SQLITE_INTEGER && rightType == SQLITE_INTEGER) {
				equal = sqlite3_value_int64(values[0]) == sqlite3_value_int64(values[1]);
			} else if (leftType == SQLITE_TEXT && rightType == SQLITE_TEXT) {
				const unsigned char *left = sqlite3_value_text(values[0]);
				const unsigned char *right = sqlite3_value_text(values[1]);
				int leftLength = sqlite3_value_bytes(values[0]);
				int rightLength = sqlite3_value_bytes(values[1]);
				equal = left != NULL && right != NULL && leftLength == rightLength &&
						(leftLength == 0 || memcmp(left, right, (size_t)leftLength) == 0);
			} else {
				equal = NO;
			}
		}
	}
	if (equal) sqlite3_result_null(context);
	else sqlite3_result_value(context, values[0]);
}

static BOOL MADQLCastTextValue(sqlite3_value *value, NSString **outText, BOOL *outNull, NSString **outFailure) {
	*outNull = NO; *outText = nil;
	int type = sqlite3_value_type(value);
	if (type == SQLITE_NULL) { *outNull = YES; return YES; }
	if (type != SQLITE_TEXT) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: a text operand is required.";
		return NO;
	}
	const unsigned char *bytes = sqlite3_value_text(value);
	int length = sqlite3_value_bytes(value);
	if (bytes == NULL && length > 0) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not valid UTF-8.";
		return NO;
	}
	if (length == 0) { *outText = @""; return YES; }
	NSString *text = [[NSString alloc] initWithBytes: (const void *)bytes
											  length: (NSUInteger)length
											encoding: NSUTF8StringEncoding];
	if (text == nil) {
		if (outFailure != NULL) *outFailure = @"MADQL cast: the text is not valid UTF-8.";
		return NO;
	}
	*outText = text;
	return YES;
}

static void MADQLCastFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 6) { sqlite3_result_null(context); return; }
	if (sqlite3_value_type(values[0]) == SQLITE_NULL) { sqlite3_result_null(context); return; }
	int targetKind = sqlite3_value_int(values[1]);
	int sourceKind = sqlite3_value_int(values[2]);
	int64_t targetPrecision = sqlite3_value_int64(values[3]);
	int64_t targetScale = sqlite3_value_int64(values[4]);
	int64_t sourceScale = sqlite3_value_int64(values[5]);
	@autoreleasepool {
		int sqliteType = sqlite3_value_type(values[0]);
		if (sourceKind == (int)MADQueryValueKindUnknown || sourceKind == (int)MADQueryValueKindNull) {
			if (sqliteType == SQLITE_INTEGER) sourceKind = (int)MADQueryValueKindInteger;
			else if (sqliteType == SQLITE_TEXT) sourceKind = (int)MADQueryValueKindText;
			else {
				MADQLResultError(context, @"MADQL cast: the source value is not an exact integer, decimal, text or boolean value.");
				return;
			}
		}
		NSString *failure = nil;
		NSString *textValue = nil;
		BOOL textNull = NO;
		if (sqliteType == SQLITE_TEXT) {
			if (!MADQLCastTextValue(values[0], &textValue, &textNull, &failure)) {
				MADQLResultError(context, failure);
				return;
			}
		} else if (sqliteType == SQLITE_FLOAT || sqliteType == SQLITE_BLOB) {
			MADQLResultError(context, @"MADQL cast: approximate or binary values cannot be converted by CAST.");
			return;
		}
		if (targetKind == (int)MADQLParameterTypeKindInteger) {
			int64_t result = 0;
			if (sourceKind == (int)MADQueryValueKindInteger || sourceKind == (int)MADQueryValueKindBoolean) {
				result = sqlite3_value_int64(values[0]);
			} else if (sourceKind == (int)MADQueryValueKindNumber) {
				NSString *fixed = nil;
				if (!MADQLCastStrictDecimalText(textValue ?: @"", &fixed, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
				if (!MADQLCastIntegerValue(values[0], fixed, NO, &result, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else if (sourceKind == (int)MADQueryValueKindText) {
				if (!MADQLCastIntegerValue(values[0], textValue ?: @"", YES, &result, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else {
				MADQLResultError(context, @"MADQL cast: the source value cannot be converted to INTEGER.");
				return;
			}
			sqlite3_result_int64(context, (sqlite3_int64)result);
			return;
		}
		if (targetKind == (int)MADQLParameterTypeKindDecimal) {
			if (targetPrecision < 1 || targetPrecision > 38 || targetScale < 0 || targetScale > 38 ||
				targetScale > targetPrecision) {
				MADQLResultError(context, @"MADQL cast: the DECIMAL target is outside the supported range.");
				return;
			}
			NSString *fixed = nil;
			if (sourceKind == (int)MADQueryValueKindInteger || sourceKind == (int)MADQueryValueKindBoolean) {
				int64_t integerValue = sqlite3_value_int64(values[0]);
				if (!MADQLCastStrictDecimalText([NSString stringWithFormat: @"%lld", (long long)integerValue], &fixed, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else if (sourceKind == (int)MADQueryValueKindNumber) {
				if (!MADQLCastStrictDecimalText(textValue ?: @"", &fixed, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else if (sourceKind == (int)MADQueryValueKindText) {
				if (!MADQLCastStrictDecimalText(textValue ?: @"", &fixed, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else {
				MADQLResultError(context, @"MADQL cast: the source value cannot be converted to DECIMAL.");
				return;
			}
			NSString *result = nil;
			if (!MADQLCastFormatDecimalAtScale(fixed, (NSInteger)targetScale, (NSInteger)targetPrecision, &result, &failure)) {
				MADQLResultError(context, failure);
				return;
			}
			sqlite3_result_text(context, result.UTF8String, -1, SQLITE_TRANSIENT);
			return;
		}
		if (targetKind == (int)MADQLParameterTypeKindText) {
			NSString *result = nil;
			if (sourceKind == (int)MADQueryValueKindText) {
				if (textValue == nil) {
					MADQLResultError(context, @"MADQL cast: the source text is missing.");
					return;
				}
				sqlite3_result_value(context, values[0]);
				return;
			}
			if (sourceKind == (int)MADQueryValueKindInteger) {
				result = [NSString stringWithFormat: @"%lld", (long long)sqlite3_value_int64(values[0])];
			} else if (sourceKind == (int)MADQueryValueKindBoolean) {
				result = sqlite3_value_int64(values[0]) != 0 ? @"TRUE" : @"FALSE";
			} else if (sourceKind == (int)MADQueryValueKindNumber) {
				NSString *fixed = nil;
				if (!MADQLCastStrictDecimalText(textValue ?: @"", &fixed, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
				int64_t scale = sourceScale < 0 ? 0 : (sourceScale > 38 ? 38 : sourceScale);
				if (!MADQLCastFormatDecimalAtScale(fixed, (NSInteger)scale, 38, &result, &failure)) {
					MADQLResultError(context, failure);
					return;
				}
			} else if (sourceKind == (int)MADQueryValueKindDate || sourceKind == (int)MADQueryValueKindTime ||
					   sourceKind == (int)MADQueryValueKindTimestamp) {
				result = textValue;
			} else {
				MADQLResultError(context, @"MADQL cast: the source value cannot be converted to TEXT.");
				return;
			}
			sqlite3_result_text(context, result.UTF8String, -1, SQLITE_TRANSIENT);
			return;
		}
		if (targetKind == (int)MADQLParameterTypeKindBoolean) {
			int64_t result = 0;
			if (sourceKind == (int)MADQueryValueKindBoolean) {
				result = sqlite3_value_int64(values[0]) != 0 ? 1 : 0;
			} else if (sourceKind == (int)MADQueryValueKindInteger) {
				int64_t integerValue = sqlite3_value_int64(values[0]);
				if (integerValue != 0 && integerValue != 1) {
					MADQLResultError(context, @"MADQL cast: only integer 0 or 1 can be converted to BOOLEAN.");
					return;
				}
				result = integerValue;
			} else if (sourceKind == (int)MADQueryValueKindText) {
				if (MADQLASCIIFoldEqual(textValue ?: @"", @"TRUE")) result = 1;
				else if (MADQLASCIIFoldEqual(textValue ?: @"", @"FALSE")) result = 0;
				else {
					MADQLResultError(context, @"MADQL cast: BOOLEAN text must be TRUE or FALSE.");
					return;
				}
			} else {
				MADQLResultError(context, @"MADQL cast: the source value cannot be converted to BOOLEAN.");
				return;
			}
			sqlite3_result_int(context, (int)result);
			return;
		}
		if (targetKind >= (int)MADQLParameterTypeKindDate && targetKind <= (int)MADQLParameterTypeKindTimestamptz) {
			MADQLParameterTypeKind target = (MADQLParameterTypeKind)targetKind;
			BOOL identity = NO;
			if (sourceKind == (int)MADQueryValueKindDate && target == MADQLParameterTypeKindDate) identity = YES;
			if (sourceKind == (int)MADQueryValueKindTime && target == MADQLParameterTypeKindTime) identity = YES;
			if (sourceKind == (int)MADQueryValueKindTimestamp &&
				(target == MADQLParameterTypeKindTimestamp || target == MADQLParameterTypeKindTimestamptz)) identity = YES;
			if (sourceKind != (int)MADQueryValueKindText && !identity) {
				MADQLResultError(context, @"MADQL cast: the source value cannot be converted to this temporal type.");
				return;
			}
			if (textValue == nil) {
				MADQLResultError(context, @"MADQL cast: the source text is missing.");
				return;
			}
			if (target == MADQLParameterTypeKindDate) {
				if (!MADQLParameterValidateDateText(textValue)) {
					MADQLResultError(context, @"MADQL cast: the text is not a valid DATE.");
					return;
				}
			} else if (target == MADQLParameterTypeKindTime) {
				if (!MADQLParameterValidateTimeText(textValue)) {
					MADQLResultError(context, @"MADQL cast: the text is not a valid TIME.");
					return;
				}
			} else if (target == MADQLParameterTypeKindTimestamp) {
				if (!MADQLParameterValidateTimestampText(textValue, NO)) {
					MADQLResultError(context, @"MADQL cast: the text is not a valid TIMESTAMP.");
					return;
				}
			} else {
				if (!MADQLParameterValidateTimestampText(textValue, YES)) {
					MADQLResultError(context, @"MADQL cast: the text is not a valid TIMESTAMPTZ.");
					return;
				}
			}
			NSString *canonical = MADQLCanonicalTemporalText(target, textValue);
			sqlite3_result_text(context, canonical.UTF8String, -1, SQLITE_TRANSIENT);
			return;
		}
		MADQLResultError(context, @"MADQL cast: the target type is not supported.");
	}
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

@class MADQLResolvedParameter;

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
@property (nonatomic, strong, nullable) NSMutableArray<MADQLResolvedParameter *> *localBindings;
@property (nonatomic) BOOL nativeParameterBinding;
@property (nonatomic, strong, nullable) NSMutableArray<MADDatabaseParameter *> *sourceBindings;
@property (nonatomic) NSUInteger sourceParameterIndex;
@end

@implementation MADQLCompileContext
@end

#pragma mark - Parameter values

@interface MADQLResolvedParameter : NSObject
@property (copy, nonatomic) NSString *name;
@property (nonatomic) MADQLParameterTypeKind typeKind;
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) NSUInteger precision;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL nullable;
@property (nonatomic) BOOL offsetAware;
@property (strong, nonatomic) id value;
@end

@implementation MADQLResolvedParameter
@end

static NSString *MADQLParameterFold(NSString *name) {
	return [(name ?: @"") lowercaseString];
}

static BOOL MADQLParameterIsBooleanNumber(NSNumber *number) {
	if (![number isKindOfClass: [NSNumber class]]) return NO;
#if defined(__APPLE__)
	return CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID();
#else
	return MADNumberIsBoolean(number);
#endif
}

static BOOL MADQLParameterValidateDateText(NSString *text) {
	if (text.length != 10) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	NSInteger digits[3] = {0, 0, 0};
	const NSUInteger starts[3] = {0, 5, 8};
	const NSUInteger lengths[3] = {4, 2, 2};
	for (NSUInteger part = 0; part < 3; part++) {
		NSInteger value = 0;
		for (NSUInteger i = 0; i < lengths[part]; i++) {
			unichar c = [text characterAtIndex: starts[part] + i];
			if (c < '0' || c > '9') return NO;
			value = value * 10 + (c - '0');
		}
		digits[part] = value;
	}
	NSInteger year = digits[0], month = digits[1], day = digits[2];
	if (month < 1 || month > 12 || day < 1) return NO;
	static const NSInteger daysByMonth[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	NSInteger days = daysByMonth[month - 1];
	if (month == 2 && year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) days = 29;
	return day <= days;
}

static BOOL MADQLParameterValidateTimeText(NSString *text) {
	if (text.length < 8) return NO;
	if ([text characterAtIndex: 2] != ':' || [text characterAtIndex: 5] != ':') return NO;
	NSInteger hour = 0, minute = 0, second = 0;
	const NSUInteger starts[3] = {0, 3, 6};
	NSInteger *values[3] = {&hour, &minute, &second};
	for (NSUInteger part = 0; part < 3; part++) {
		NSInteger value = 0;
		for (NSUInteger i = 0; i < 2; i++) {
			unichar c = [text characterAtIndex: starts[part] + i];
			if (c < '0' || c > '9') return NO;
			value = value * 10 + (c - '0');
		}
		*values[part] = value;
	}
	if (hour > 23 || minute > 59 || second > 59) return NO;
	if (text.length == 8) return YES;
	if ([text characterAtIndex: 8] != '.') return NO;
	NSUInteger fractionLength = text.length - 9;
	if (fractionLength < 1 || fractionLength > 9) return NO;
	for (NSUInteger i = 0; i < fractionLength; i++) {
		unichar c = [text characterAtIndex: 9 + i];
		if (c < '0' || c > '9') return NO;
	}
	return YES;
}

static BOOL MADQLParameterValidateTimestampText(NSString *text, BOOL offsetAware) {
	if (text.length < 19) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	unichar separator = [text characterAtIndex: 10];
	if (separator != 'T' && separator != ' ') return NO;
	if (!MADQLParameterValidateDateText([text substringToIndex: 10])) return NO;
	NSString *timeAndOffset = [text substringFromIndex: 11];
	if (!offsetAware) return MADQLParameterValidateTimeText(timeAndOffset);
	if (timeAndOffset.length == 0) return NO;
	unichar last = [timeAndOffset characterAtIndex: timeAndOffset.length - 1];
	if (last == 'Z') {
		return MADQLParameterValidateTimeText([timeAndOffset substringToIndex: timeAndOffset.length - 1]);
	}
	NSRange plus = [timeAndOffset rangeOfString: @"+" options: NSLiteralSearch];
	NSRange minus = [timeAndOffset rangeOfString: @"-" options: NSLiteralSearch];
	NSRange sign = plus.location != NSNotFound ? plus : minus;
	if (sign.location == NSNotFound || sign.location == 0) return NO;
	if (timeAndOffset.length - sign.location != 6) return NO;
	if ([timeAndOffset characterAtIndex: sign.location + 3] != ':') return NO;
	if (!MADQLParameterValidateTimeText([timeAndOffset substringToIndex: sign.location])) return NO;
	NSInteger offsetHours = 0, offsetMinutes = 0;
	NSInteger *values[2] = {&offsetHours, &offsetMinutes};
	const NSUInteger starts[2] = {sign.location + 1, sign.location + 4};
	for (NSUInteger part = 0; part < 2; part++) {
		NSInteger value = 0;
		for (NSUInteger i = 0; i < 2; i++) {
			unichar c = [timeAndOffset characterAtIndex: starts[part] + i];
			if (c < '0' || c > '9') return NO;
			value = value * 10 + (c - '0');
		}
		*values[part] = value;
	}
	if (offsetHours > 14 || offsetMinutes > 59) return NO;
	if (offsetHours == 14 && offsetMinutes != 0) return NO;
	return YES;
}

static BOOL MADQLParameterCanonicalDecimal(NSString *text,
										   NSUInteger precision,
										   NSUInteger scale,
										   NSString **outCanonical,
										   NSString **outReason,
										   NSString **outFailure) {
	if (outReason != NULL) *outReason = nil;
	if (outFailure != NULL) *outFailure = nil;
	if (![text isKindOfClass: [NSString class]] || text.length == 0) {
		if (outReason != NULL) *outReason = @"invalid_decimal";
		if (outFailure != NULL) *outFailure = @"The value is not a valid exact decimal.";
		return NO;
	}
	NSString *fixed = nil;
	NSString *parseFailure = nil;
	if (!MADQLDecimalParseString(text, NULL, NULL, &fixed, &parseFailure)) {
		if (outReason != NULL) *outReason = @"invalid_decimal";
		if (outFailure != NULL) *outFailure = parseFailure ?: @"The value is not a valid exact decimal.";
		return NO;
	}
	BOOL negative = [fixed hasPrefix: @"-"];
	NSString *unsignedFixed = negative ? [fixed substringFromIndex: 1] : fixed;
	NSRange dot = [unsignedFixed rangeOfString: @"."];
	NSString *integerPart = dot.location == NSNotFound ? unsignedFixed : [unsignedFixed substringToIndex: dot.location];
	NSString *fractionPart = dot.location == NSNotFound ? @"" : [unsignedFixed substringFromIndex: dot.location + 1];
	NSUInteger index = 0;
	while (index < integerPart.length && [integerPart characterAtIndex: index] == '0') index++;
	NSString *integerSignificant = [integerPart substringFromIndex: index];
	BOOL integerZero = integerSignificant.length == 0;
	if (fractionPart.length > scale) {
		for (NSUInteger i = scale; i < fractionPart.length; i++) {
			if ([fractionPart characterAtIndex: i] != '0') {
				if (outReason != NULL) *outReason = @"decimal_scale";
				if (outFailure != NULL) *outFailure = @"The decimal value has more fractional digits than the declared scale.";
				return NO;
			}
		}
		fractionPart = [fractionPart substringToIndex: scale];
	}
	NSUInteger allowedInteger = precision > scale ? precision - scale : 0;
	if (!integerZero && integerSignificant.length > allowedInteger) {
		if (outReason != NULL) *outReason = @"decimal_precision";
		if (outFailure != NULL) *outFailure = @"The decimal value exceeds the declared precision.";
		return NO;
	}
	NSMutableString *paddedFraction = [fractionPart mutableCopy];
	while (paddedFraction.length < scale) [paddedFraction appendString: @"0"];
	BOOL allZero = integerZero;
	for (NSUInteger i = 0; i < paddedFraction.length && allZero; i++) {
		if ([paddedFraction characterAtIndex: i] != '0') allZero = NO;
	}
	NSMutableString *canonical = [NSMutableString string];
	if (negative && !allZero) [canonical appendString: @"-"];
	[canonical appendString: integerZero ? @"0" : integerSignificant];
	if (scale > 0) {
		[canonical appendString: @"."];
		[canonical appendString: paddedFraction];
	}
	if (outCanonical != NULL) *outCanonical = [canonical copy];
	return YES;
}

static NSString *MADQLParameterTypeDescription(MADQLParameterDeclaration *declaration) {
	switch (declaration.typeKind) {
		case MADQLParameterTypeKindInteger: return @"INTEGER";
		case MADQLParameterTypeKindDecimal:
			return [NSString stringWithFormat: @"DECIMAL(%lu, %lu)",
					(unsigned long)declaration.precision, (unsigned long)declaration.scale];
		case MADQLParameterTypeKindText: return @"TEXT";
		case MADQLParameterTypeKindBoolean: return @"BOOLEAN";
		case MADQLParameterTypeKindDate: return @"DATE";
		case MADQLParameterTypeKindTime: return @"TIME";
		case MADQLParameterTypeKindTimestamp: return @"TIMESTAMP";
		case MADQLParameterTypeKindTimestamptz: return @"TIMESTAMPTZ";
	}
	return @"value";
}

static MADQueryValueKind MADQLParameterQueryKind(MADQLParameterTypeKind typeKind) {
	switch (typeKind) {
		case MADQLParameterTypeKindInteger: return MADQueryValueKindInteger;
		case MADQLParameterTypeKindDecimal: return MADQueryValueKindNumber;
		case MADQLParameterTypeKindText: return MADQueryValueKindText;
		case MADQLParameterTypeKindBoolean: return MADQueryValueKindBoolean;
		case MADQLParameterTypeKindDate: return MADQueryValueKindDate;
		case MADQLParameterTypeKindTime: return MADQueryValueKindTime;
		case MADQLParameterTypeKindTimestamp:
		case MADQLParameterTypeKindTimestamptz: return MADQueryValueKindTimestamp;
	}
	return MADQueryValueKindUnknown;
}

static NSError *MADQLParameterError(MADQLErrorCode errorCode,
									NSString *diagnosticCode,
									NSString *reason,
									NSString *message) {
	NSError *error = MADQLMakeError(errorCode, diagnosticCode, reason.length > 0 ? message : message,
									@"bind", nil, nil, reason);
	if (error != nil && reason.length > 0) {
		NSMutableDictionary *userInfo = [error.userInfo mutableCopy];
		userInfo[MADQLReasonErrorKey] = reason;
		return [NSError errorWithDomain: error.domain code: error.code userInfo: userInfo];
	}
	return error;
}

static BOOL MADQLResolveParameterValues(MADQLStatement *statement,
										NSDictionary<NSString *, id> *values,
										BOOL requireAll,
										NSDictionary<NSString *, MADQLResolvedParameter *> * _Nullable * _Nullable outParameters,
										NSError **error) {
	if (statement == nil) {
		if (error) *error = MADQLParameterError(MADQLErrorInternal, @"E_INTERNAL", nil,
												@"The parameter declarations are unavailable.");
		return NO;
	}
	NSDictionary *input = values ?: @{};
	NSMutableDictionary<NSString *, MADQLParameterDeclaration *> *declarations = [NSMutableDictionary dictionary];
	for (MADQLParameterDeclaration *declaration in statement.parameters) {
		NSString *fold = MADQLParameterFold(declaration.name.text);
		if (declarations[fold] != nil) {
			if (error) *error = MADQLParameterError(MADQLErrorDuplicate, @"E_DUPLICATE", @"duplicate_parameter",
													[NSString stringWithFormat: @"The parameter '%@' is declared more than once.",
													 declaration.name.text ?: @""]);
			return NO;
		}
		declarations[fold] = declaration;
	}
	NSMutableDictionary<NSString *, id> *provided = [NSMutableDictionary dictionary];
	for (id key in input) {
		if (![key isKindOfClass: [NSString class]] || [(NSString *)key length] == 0) {
			if (error) *error = MADQLParameterError(MADQLErrorBinding, @"E_BINDING", @"invalid_parameter_binding",
													@"A parameter binding must have a nonempty parameter name.");
			return NO;
		}
		NSString *fold = MADQLParameterFold(key);
		if (provided[fold] != nil) {
			if (error) *error = MADQLParameterError(MADQLErrorBinding, @"E_BINDING", @"duplicate_parameter",
													[NSString stringWithFormat: @"The parameter '%@' is bound more than once.", key]);
			return NO;
		}
		if (declarations[fold] == nil) {
			if (error) *error = MADQLParameterError(MADQLErrorBinding, @"E_BINDING", @"unknown_parameter",
													[NSString stringWithFormat: @"The parameter binding '%@' has no declaration.", key]);
			return NO;
		}
		provided[fold] = input[key] ?: [NSNull null];
	}
	NSMutableDictionary<NSString *, MADQLResolvedParameter *> *resolved = [NSMutableDictionary dictionary];
	for (MADQLParameterDeclaration *declaration in statement.parameters) {
		NSString *name = declaration.name.text ?: @"";
		NSString *fold = MADQLParameterFold(name);
		id raw = provided[fold];
		if (raw == nil) {
			if (requireAll) {
				if (error) *error = MADQLParameterError(MADQLErrorBinding, @"E_BINDING", @"missing_parameter",
														[NSString stringWithFormat: @"The parameter ':%@' requires a bound value.", name]);
				return NO;
			}
			continue;
		}
		MADQLResolvedParameter *parameter = [[MADQLResolvedParameter alloc] init];
		parameter.name = name;
		parameter.typeKind = declaration.typeKind;
		parameter.kind = MADQLParameterQueryKind(declaration.typeKind);
		parameter.scale = declaration.typeKind == MADQLParameterTypeKindDecimal
			? (int16_t)MIN(declaration.scale, (NSUInteger)38) : 0;
		parameter.precision = declaration.typeKind == MADQLParameterTypeKindDecimal
			? MIN(declaration.precision, (NSUInteger)38) : 0;
		parameter.nullable = declaration.nullable;
		parameter.offsetAware = declaration.typeKind == MADQLParameterTypeKindTimestamptz;
		if (raw == nil || [raw isKindOfClass: [NSNull class]]) {
			if (!declaration.nullable) {
				if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"null_not_allowed",
														[NSString stringWithFormat: @"The parameter ':%@' is not declared NULL.", name]);
				return NO;
			}
			parameter.value = [NSNull null];
			resolved[fold] = parameter;
			continue;
		}
		switch (declaration.typeKind) {
			case MADQLParameterTypeKindInteger: {
				if (![raw isKindOfClass: [NSNumber class]] || MADQLParameterIsBooleanNumber(raw)) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires an INTEGER value.", name]);
					return NO;
				}
				NSNumber *number = raw;
				BOOL decimalIntegerToken = [number isKindOfClass: [NSDecimalNumber class]];
				const char *type = number.objCType;
				if (!decimalIntegerToken && type != NULL && (type[0] == 'd' || type[0] == 'f')) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires a lossless INTEGER value.", name]);
					return NO;
				}
				NSString *spelling = number.stringValue ?: @"";
				if (decimalIntegerToken) {
					NSString *canonical = MADDecimalCanonicalString(spelling);
					if (canonical != nil) spelling = canonical;
				}
				const char *text = spelling.UTF8String;
				long long parsed = 0;
				if (!MADQLStrictIntegerText(text, text != NULL ? strlen(text) : 0, &parsed)) {
					BOOL integerSyntax = MADQLNumericLiteralSyntaxIsValid(spelling, YES);
					if (decimalIntegerToken && !integerSyntax) {
						if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires a lossless INTEGER value.", name]);
						return NO;
					}
					if (error) *error = MADQLParameterError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
															@"integer_overflow",
															[NSString stringWithFormat: @"The parameter ':%@' is outside the INTEGER range.", name]);
					return NO;
				}
				parameter.value = @(parsed);
				break;
			}
			case MADQLParameterTypeKindDecimal: {
				if (![raw isKindOfClass: [NSString class]]) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires a DECIMAL(%lu, %lu) string value.",
															 name, (unsigned long)declaration.precision, (unsigned long)declaration.scale]);
					return NO;
				}
				NSString *canonical = nil;
				NSString *reason = nil;
				NSString *failure = nil;
				if (!MADQLParameterCanonicalDecimal(raw, declaration.precision, declaration.scale,
													&canonical, &reason, &failure)) {
					BOOL overflow = [reason isEqualToString: @"decimal_precision"] || [reason isEqualToString: @"decimal_scale"];
					if (error) *error = MADQLParameterError(overflow ? MADQLErrorUnrepresentable : MADQLErrorType,
															overflow ? @"E_UNREPRESENTABLE" : @"E_TYPE",
															overflow ? @"numeric_loss" : (reason ?: @"invalid_decimal"),
															[NSString stringWithFormat: @"The parameter ':%@' is not a valid %@ value: %@",
															 name, MADQLParameterTypeDescription(declaration), failure ?: @""]);
					return NO;
				}
				parameter.value = canonical;
				break;
			}
			case MADQLParameterTypeKindText: {
				BOOL validText = [raw isKindOfClass: [NSString class]] &&
					[(NSString *)raw rangeOfString: @"\0"].location == NSNotFound;
				if (validText) {
					NSString *text = raw;
					NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
					if (text.length > 0 && (byteLength == 0 || text.UTF8String == NULL)) validText = NO;
				}
				if (!validText) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires a TEXT value.", name]);
					return NO;
				}
				parameter.value = [raw copy];
				break;
			}
			case MADQLParameterTypeKindBoolean: {
				if (![raw isKindOfClass: [NSNumber class]] || !MADQLParameterIsBooleanNumber(raw)) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"type_mismatch",
															[NSString stringWithFormat: @"The parameter ':%@' requires a BOOLEAN value.", name]);
					return NO;
				}
				parameter.value = @([(NSNumber *)raw boolValue]);
				break;
			}
			case MADQLParameterTypeKindDate:
			case MADQLParameterTypeKindTime:
			case MADQLParameterTypeKindTimestamp:
			case MADQLParameterTypeKindTimestamptz: {
				BOOL valid = [raw isKindOfClass: [NSString class]];
				if (valid) {
					NSString *text = raw;
					if (declaration.typeKind == MADQLParameterTypeKindDate) valid = MADQLParameterValidateDateText(text);
					else if (declaration.typeKind == MADQLParameterTypeKindTime) valid = MADQLParameterValidateTimeText(text);
					else valid = MADQLParameterValidateTimestampText(text, declaration.typeKind == MADQLParameterTypeKindTimestamptz);
				}
				if (!valid) {
					if (error) *error = MADQLParameterError(MADQLErrorType, @"E_TYPE", @"invalid_temporal_value",
															[NSString stringWithFormat: @"The parameter ':%@' is not a valid %@ value.",
															 name, MADQLParameterTypeDescription(declaration)]);
					return NO;
				}
				parameter.value = [raw copy];
				break;
			}
		}
		resolved[fold] = parameter;
	}
	if (outParameters != NULL) *outParameters = [resolved copy];
	return YES;
}

BOOL MADQLValidateParameterValues(MADQLStatement *statement,
								  NSDictionary<NSString *, id> *values,
								  BOOL requireAllDeclared,
								  NSError **error) {
	return MADQLResolveParameterValues(statement, values, requireAllDeclared, NULL, error);
}

static long long MADQLDaysFromCivil(long long year, unsigned month, unsigned day) {
	year -= month <= 2;
	const long long era = (year >= 0 ? year : year - 399) / 400;
	const unsigned yoe = (unsigned)(year - era * 400);
	const unsigned doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
	const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	return era * 146097 + (long long)doe - 719468;
}

static void MADQLCivilFromDays(long long z, long long *outYear, unsigned *outMonth, unsigned *outDay) {
	z += 719468;
	const long long era = (z >= 0 ? z : z - 146096) / 146097;
	const unsigned doe = (unsigned)(z - era * 146097);
	const unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
	long long year = (long long)yoe + era * 400;
	const unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
	const unsigned mp = (5 * doy + 2) / 153;
	const unsigned day = doy - (153 * mp + 2) / 5 + 1;
	const unsigned month = mp + (mp < 10 ? 3 : -9);
	year += (month <= 2);
	if (outYear) *outYear = year;
	if (outMonth) *outMonth = month;
	if (outDay) *outDay = day;
}

static unsigned MADQLTwoDigit(NSString *text, NSUInteger offset) {
	return (unsigned)(([text characterAtIndex: offset] - '0') * 10 +
					  ([text characterAtIndex: offset + 1] - '0'));
}

static NSString *MADQLCanonicalTimeText(NSString *text) {
	if (text.length <= 8) return [text copy];
	NSString *base = [text substringToIndex: 8];
	NSString *fraction = [text substringFromIndex: 9];
	NSUInteger end = fraction.length;
	while (end > 0 && [fraction characterAtIndex: end - 1] == '0') end--;
	if (end == 0) return base;
	return [NSString stringWithFormat: @"%@.%@", base, [fraction substringToIndex: end]];
}

static NSString *MADQLCanonicalTemporalText(MADQLParameterTypeKind typeKind, NSString *text) {
	if (typeKind == MADQLParameterTypeKindDate) return [text copy];
	if (typeKind == MADQLParameterTypeKindTime) return MADQLCanonicalTimeText(text);
	if (typeKind == MADQLParameterTypeKindTimestamp) {
		NSString *datePart = [text substringToIndex: 10];
		NSString *timePart = MADQLCanonicalTimeText([text substringFromIndex: 11]);
		return [NSString stringWithFormat: @"%@T%@", datePart, timePart];
	}
	// TIMESTAMPTZ: canonically spell the instant in UTC.
	NSString *datePart = [text substringToIndex: 10];
	NSString *timeAndOffset = [text substringFromIndex: 11];
	long long year = 0;
	unsigned month = 0, day = 0;
	{
		const char *bytes = datePart.UTF8String;
		year = (long long)((bytes[0] - '0') * 1000 + (bytes[1] - '0') * 100 +
						   (bytes[2] - '0') * 10 + (bytes[3] - '0'));
		month = MADQLTwoDigit(datePart, 5);
		day = MADQLTwoDigit(datePart, 8);
	}
	NSString *timePart = nil;
	NSInteger offsetSeconds = 0;
	if ([timeAndOffset hasSuffix: @"Z"]) {
		timePart = [timeAndOffset substringToIndex: timeAndOffset.length - 1];
	} else {
		NSRange plus = [timeAndOffset rangeOfString: @"+" options: NSLiteralSearch];
		NSRange minus = [timeAndOffset rangeOfString: @"-" options: NSLiteralSearch];
		NSRange sign = plus.location != NSNotFound ? plus : minus;
		timePart = [timeAndOffset substringToIndex: sign.location];
		NSInteger hours = (NSInteger)MADQLTwoDigit(timeAndOffset, sign.location + 1);
		NSInteger minutes = (NSInteger)MADQLTwoDigit(timeAndOffset, sign.location + 4);
		offsetSeconds = hours * 3600 + minutes * 60;
		if ([timeAndOffset characterAtIndex: sign.location] == '-') offsetSeconds = -offsetSeconds;
	}
	NSString *canonicalTime = MADQLCanonicalTimeText(timePart);
	unsigned hour = MADQLTwoDigit(canonicalTime, 0);
	unsigned minute = MADQLTwoDigit(canonicalTime, 3);
	unsigned second = MADQLTwoDigit(canonicalTime, 6);
	NSString *fraction = canonicalTime.length > 8 ? [canonicalTime substringFromIndex: 8] : @"";
	long long days = MADQLDaysFromCivil(year, month, day);
	long long total = days * 86400 + (long long)hour * 3600 + (long long)minute * 60 + (long long)second;
	total -= offsetSeconds;
	long long normalizedDays = total / 86400;
	long long remainder = total % 86400;
	if (remainder < 0) {
		remainder += 86400;
		normalizedDays -= 1;
	}
	long long outYear = 0;
	unsigned outMonth = 0, outDay = 0;
	MADQLCivilFromDays(normalizedDays, &outYear, &outMonth, &outDay);
	unsigned outHour = (unsigned)(remainder / 3600);
	unsigned outMinute = (unsigned)((remainder % 3600) / 60);
	unsigned outSecond = (unsigned)(remainder % 60);
	return [NSString stringWithFormat: @"%04lld-%02u-%02uT%02u:%02u:%02u%@Z",
		outYear, outMonth, outDay, outHour, outMinute, outSecond, fraction];
}

BOOL MADQLNormalizeParameterValues(MADQLStatement *statement,
								   NSDictionary<NSString *, id> *values,
								   BOOL requireAllDeclared,
								   NSDictionary<NSString *, id> * _Nullable * _Nullable outNormalized,
								   NSError **error) {
	NSDictionary<NSString *, MADQLResolvedParameter *> *resolved = nil;
	if (!MADQLResolveParameterValues(statement, values, requireAllDeclared, &resolved, error)) {
		return NO;
	}
	NSMutableDictionary<NSString *, id> *normalized = [NSMutableDictionary dictionary];
	for (MADQLParameterDeclaration *declaration in statement.parameters) {
		NSString *name = declaration.name.text ?: @"";
		MADQLResolvedParameter *parameter = resolved[MADQLParameterFold(name)];
		if (parameter == nil) continue;
		id value = parameter.value ?: [NSNull null];
		if ([value isKindOfClass: [NSString class]] &&
			(declaration.typeKind == MADQLParameterTypeKindDate ||
			 declaration.typeKind == MADQLParameterTypeKindTime ||
			 declaration.typeKind == MADQLParameterTypeKindTimestamp ||
			 declaration.typeKind == MADQLParameterTypeKindTimestamptz)) {
			value = MADQLCanonicalTemporalText(declaration.typeKind, value);
		}
		normalized[name] = value;
	}
	if (outNormalized != NULL) *outNormalized = [normalized copy];
	if (error != NULL) *error = nil;
	return YES;
}

#pragma mark - Disk-backed result rows

static BOOL MADQLIndexesAreIdentity(NSArray<NSNumber *> *indexes, NSUInteger count) {
	if (indexes.count != count) return NO;
	for (NSUInteger i = 0; i < count; i++) {
		if (indexes[i].unsignedIntegerValue != i) return NO;
	}
	return YES;
}

static NSString *MADQLWorkspaceSelectSQL(NSString *tableName,
										 NSString *rowColumn,
										 NSArray<MADQueryColumn *> *columns,
										 BOOL pointLookup) {
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: MAX(columns.count, (NSUInteger)1)];
	if (columns.count == 0) {
		[keys addObject: MADQLSQLiteIdentifier(rowColumn)];
	} else {
		for (MADQueryColumn *column in columns) {
			[keys addObject: MADQLSQLiteIdentifier(column.key)];
		}
	}
	NSString *sql = [NSString stringWithFormat: @"SELECT %@ FROM %@",
					 [keys componentsJoinedByString: @", "],
					 MADQLSQLiteIdentifier(tableName)];
	if (pointLookup) {
		return [sql stringByAppendingFormat: @" WHERE %@ = ?;",
				MADQLSQLiteIdentifier(rowColumn)];
	}
	return [sql stringByAppendingFormat: @" ORDER BY %@;",
			MADQLSQLiteIdentifier(rowColumn)];
}

/// A lazy row source over the root result table in the private SQLite
/// workspace.  The source owns the workspace handle, database file and
/// directory until it is released; sequential reads share one cursor and
/// out-of-order reads use the INTEGER PRIMARY KEY row lookup.
@interface MADQLWorkspaceRowSource : NSObject <MADQueryResultRowSource> {
	sqlite3 *_handle;
	NSString *_databasePath;
	NSString *_directoryPath;
	NSString *_tableName;
	NSString *_rowColumn;
	NSArray<MADQueryColumn *> *_columns;
	NSUInteger _rowCount;
	sqlite3_stmt *_scanStatement;
	NSUInteger _scanNextIndex;
	sqlite3_stmt *_pointStatement;
	NSError *_readError;
}
- (instancetype)initWithHandle:(sqlite3 *)handle
				  databasePath:(NSString *)databasePath
				 directoryPath:(NSString *)directoryPath
					 tableName:(NSString *)tableName
					 rowColumn:(NSString *)rowColumn
					   columns:(NSArray<MADQueryColumn *> *)columns
					  rowCount:(NSUInteger)rowCount;
@end

@implementation MADQLWorkspaceRowSource

- (instancetype)initWithHandle:(sqlite3 *)handle
				  databasePath:(NSString *)databasePath
				 directoryPath:(NSString *)directoryPath
					 tableName:(NSString *)tableName
					 rowColumn:(NSString *)rowColumn
					   columns:(NSArray<MADQueryColumn *> *)columns
					  rowCount:(NSUInteger)rowCount {
	if (self = [super init]) {
		_handle = handle;
		_databasePath = [databasePath copy];
		_directoryPath = [directoryPath copy];
		_tableName = [tableName copy];
		_rowColumn = [rowColumn copy];
		_columns = [columns copy];
		_rowCount = rowCount;
		_scanNextIndex = 0;
	}
	return self;
}

- (void)closeWorkspace {
	if (_scanStatement != NULL) {
		sqlite3_finalize(_scanStatement);
		_scanStatement = NULL;
	}
	if (_pointStatement != NULL) {
		sqlite3_finalize(_pointStatement);
		_pointStatement = NULL;
	}
	MADQLCloseWorkspaceHandle(&_handle);
	if (_databasePath.length > 0) {
		MADQLRemoveWorkspacePath(_databasePath);
		_databasePath = nil;
	}
	if (_directoryPath.length > 0) {
		MADQLRemoveWorkspacePath(_directoryPath);
		_directoryPath = nil;
	}
}

- (void)dealloc {
	[self closeWorkspace];
}

- (NSUInteger)rowCount { return _rowCount; }

- (nullable NSError *)rowReadError { return _readError; }

- (void)recordReadError:(NSString *)message {
	if (_readError == nil) {
		_readError = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									message ?: @"The result row could not be read.",
									@"read", nil, nil, @"row_read_failed");
	}
}

- (sqlite3_stmt * _Nullable)prepareStatement:(sqlite3_stmt **)slot pointLookup:(BOOL)pointLookup {
	if (*slot != NULL) return *slot;
	if (_handle == NULL) {
		[self recordReadError: @"The result workspace is closed."];
		return NULL;
	}
	NSString *sql = MADQLWorkspaceSelectSQL(_tableName, _rowColumn, _columns, pointLookup);
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(_handle, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		const char *message = sqlite3_errmsg(_handle);
		[self recordReadError: [NSString stringWithFormat: @"The result workspace statement could not be prepared: %@",
			message != NULL ? [NSString stringWithUTF8String: message] ?: @"" : @""]];
		if (statement != NULL) sqlite3_finalize(statement);
		return NULL;
	}
	*slot = statement;
	return statement;
}

- (id _Nullable)valueFromStatement:(sqlite3_stmt *)statement column:(int)column {
	MADQueryColumn *metadata = _columns[(NSUInteger)column];
	int type = sqlite3_column_type(statement, column);
	if (type == SQLITE_NULL) return [NSNull null];
	switch (metadata.kind) {
		case MADQueryValueKindBoolean:
			if (type != SQLITE_INTEGER) return nil;
			return @(sqlite3_column_int64(statement, column) != 0);
		case MADQueryValueKindInteger:
			if (type != SQLITE_INTEGER) return nil;
			return @(sqlite3_column_int64(statement, column));
		case MADQueryValueKindBinary: {
			if (type != SQLITE_BLOB) return nil;
			const void *bytes = sqlite3_column_blob(statement, column);
			int length = sqlite3_column_bytes(statement, column);
			if (bytes == NULL || length <= 0) return [NSData data];
			return [NSData dataWithBytes: bytes length: (NSUInteger)length];
		}
		default: {
			if (type != SQLITE_TEXT) return nil;
			const unsigned char *text = sqlite3_column_text(statement, column);
			int length = sqlite3_column_bytes(statement, column);
			if (text == NULL || length <= 0) return @"";
			return [[NSString alloc] initWithBytes: (const void *)text
											length: (NSUInteger)length
										  encoding: NSUTF8StringEncoding];
		}
	}
}

- (NSArray * _Nullable)rowFromStatement:(sqlite3_stmt *)statement {
	NSMutableArray *row = [[NSMutableArray alloc] initWithCapacity: _columns.count];
	for (NSUInteger c = 0; c < _columns.count; c++) {
		id value = [self valueFromStatement: statement column: (int)c];
		if (value == nil) {
			MADQueryColumn *column = c < _columns.count ? _columns[c] : nil;
			[self recordReadError: [NSString stringWithFormat: @"The result workspace value for column '%@' does not match its declared type.",
				column.key ?: @"?"]];
			return nil;
		}
		[row addObject: value];
	}
	return row;
}

- (nullable NSArray *)rowAtIndex:(NSUInteger)index {
	if (index >= _rowCount) return nil;
	@synchronized (self) {
		if (_readError != nil) return nil;
		if (_handle == NULL) {
			[self recordReadError: @"The result workspace is closed."];
			return nil;
		}
		if (index == _scanNextIndex) {
			sqlite3_stmt *scan = [self prepareStatement: &_scanStatement pointLookup: NO];
			if (scan == NULL) return nil;
			int stepResult = sqlite3_step(scan);
			if (stepResult != SQLITE_ROW) {
				if (stepResult == SQLITE_DONE) {
					[self recordReadError: [NSString stringWithFormat: @"The result workspace ended before row %lu.", (unsigned long)index]];
				} else {
					const char *message = sqlite3_errmsg(_handle);
					[self recordReadError: [NSString stringWithFormat: @"The result workspace scan failed: %@",
						message != NULL ? [NSString stringWithUTF8String: message] ?: @"" : @""]];
				}
				sqlite3_reset(scan);
				_scanNextIndex = NSUIntegerMax;
				return nil;
			}
			_scanNextIndex = index + 1;
			return [self rowFromStatement: scan];
		}
		sqlite3_stmt *point = [self prepareStatement: &_pointStatement pointLookup: YES];
		if (point == NULL) return nil;
		sqlite3_reset(point);
		sqlite3_clear_bindings(point);
		if (sqlite3_bind_int64(point, 1, (sqlite3_int64)(index + 1)) != SQLITE_OK) {
			const char *message = sqlite3_errmsg(_handle);
			[self recordReadError: [NSString stringWithFormat: @"The result workspace row lookup could not be bound: %@",
				message != NULL ? [NSString stringWithUTF8String: message] ?: @"" : @""]];
			sqlite3_reset(point);
			return nil;
		}
		int stepResult = sqlite3_step(point);
		if (stepResult != SQLITE_ROW) {
			if (stepResult == SQLITE_DONE) {
				[self recordReadError: [NSString stringWithFormat: @"The result workspace is missing row %lu.", (unsigned long)index]];
			} else {
				const char *message = sqlite3_errmsg(_handle);
				[self recordReadError: [NSString stringWithFormat: @"The result workspace row lookup failed: %@",
					message != NULL ? [NSString stringWithUTF8String: message] ?: @"" : @""]];
			}
			sqlite3_reset(point);
			return nil;
		}
		NSArray *row = [self rowFromStatement: point];
		sqlite3_reset(point);
		return row;
	}
}

@end

/// A lazy column projection and page over another row source.
@interface MADQLProjectedRowSource : NSObject <MADQueryResultRowSource>
@property (nonatomic, strong) MADQueryResult *source;
@property (nonatomic, copy) NSArray<NSNumber *> *indexes;
@property (nonatomic) NSUInteger offset;
@property (nonatomic) NSUInteger count;
@end

@implementation MADQLProjectedRowSource

- (NSUInteger)rowCount { return _count; }

- (nullable NSArray *)rowAtIndex:(NSUInteger)index {
	if (index >= _count) return nil;
	NSArray *row = [_source rowAtIndex: _offset + index];
	if (row == nil) return nil;
	NSMutableArray *projected = [NSMutableArray arrayWithCapacity: _indexes.count];
	for (NSNumber *number in _indexes) {
		NSUInteger column = number.unsignedIntegerValue;
		[projected addObject: column < row.count ? row[column] : [NSNull null]];
	}
	return projected;
}

- (nullable NSError *)rowReadError {
	return [_source rowReadError];
}

@end

#pragma mark - Streaming source sink

@class MADQLExecutor;

/// Receives rows from any driver's executeSQL path and streams them into the
/// executor's workspace table, including the root result table.  A source
/// whose metadata cannot resolve every output kind falls back to the
/// in-memory virtual table used before streaming.
@interface MADQLSourceSink : NSObject <MADDataTableWriting>
@property (nonatomic, weak, nullable) MADQLExecutor *executor;
@property (nonatomic, strong, nullable) MADQLBoundNode *node;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic) NSUInteger expectedSourceColumns;
@property (nonatomic, strong, readonly) NSMutableArray<NSString *> *columnKeys;
@property (nonatomic, strong, readonly) NSMutableDictionary<NSString *, MADDataColumn *> *columns;
@property (nonatomic) BOOL begun;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL usesFallbackTable;
@property (nonatomic, strong, nullable) MADDataTableVirtual *fallbackTable;
@property (nonatomic, strong, nullable) NSArray<MADQueryColumn *> *resolvedColumns;
@property (nonatomic, copy, nullable) NSArray<MADQueryColumn *> *rootColumns;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *rootPublicIndexes;
@property (nonatomic, copy, nullable) NSString *rootTableName;
@property (nonatomic, copy, nullable) NSString *rootRowColumn;
@property (nonatomic, copy, nullable) NSString *localTableName;
@property (nonatomic) sqlite3_stmt *insertStatement;
@property (nonatomic, strong, nullable) NSError *pendingError;
@property (nonatomic) NSUInteger rowCount;
@end

@interface MADQLExecutor (MADQLSourceSinkSupport)
- (BOOL)sourceSinkWillBegin:(MADQLSourceSink *)sink error:(NSError **)error;
- (BOOL)sourceSink:(MADQLSourceSink *)sink appendRow:(NSDictionary *)row error:(NSError **)error;
- (BOOL)sourceSinkDidEnd:(MADQLSourceSink *)sink error:(NSError **)error;
- (BOOL)sourceSinkDidEndFallback:(MADQLSourceSink *)sink error:(NSError **)error;
@end

@implementation MADQLSourceSink {
	NSMutableArray<NSString *> *_sinkColumnKeys;
	NSMutableDictionary<NSString *, MADDataColumn *> *_sinkColumns;
}

- (instancetype)init {
	if (self = [super init]) {
		_sinkColumnKeys = [[NSMutableArray alloc] init];
		_sinkColumns = [[NSMutableDictionary alloc] init];
	}
	return self;
}

- (NSMutableArray<NSString *> *)columnKeys { return _sinkColumnKeys; }
- (NSMutableDictionary<NSString *, MADDataColumn *> *)columns { return _sinkColumns; }

- (void)dealloc {
	if (_insertStatement != NULL) {
		sqlite3_finalize(_insertStatement);
		_insertStatement = NULL;
	}
}

- (void)removeAllObjects {
	[_sinkColumnKeys removeAllObjects];
	[_sinkColumns removeAllObjects];
}

- (void)addColumn:(MADDataColumn *)column {
	NSString *identifier = column.identifier ?: column.fieldName ?: @"";
	[_sinkColumnKeys addObject: identifier];
	_sinkColumns[identifier] = column;
}

- (void)addRowWithDataForFieldKeys:(NSDictionary *)row {
	NSError *error = nil;
	(void)[self addRowWithDataForFieldKeys: row error: &error];
}

- (bool)addRow:(NSArray *)row error:(NSError * __autoreleasing *)error {
	NSMutableDictionary *dictionary = [[NSMutableDictionary alloc] initWithCapacity: _sinkColumnKeys.count];
	for (NSUInteger i = 0; i < _sinkColumnKeys.count; i++) {
		dictionary[_sinkColumnKeys[i]] = i < row.count ? row[i] : [NSNull null];
	}
	return [self addRowWithDataForFieldKeys: dictionary error: error];
}

- (BOOL)addRowWithDataForFieldKeys:(NSDictionary *)row error:(NSError * __autoreleasing *)error {
	if (!_begun) [self beginBulkInsert];
	if (_pendingError != nil) {
		if (error != NULL) *error = _pendingError;
		return NO;
	}
	if (_usesFallbackTable) {
		[_fallbackTable addRowWithDataForFieldKeys: row];
		_rowCount++;
		return YES;
	}
	NSError *appendError = nil;
	if (![_executor sourceSink: self appendRow: row error: &appendError]) {
		_pendingError = appendError ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
													  @"The source row could not be stored.", @"execute",
													  _sourceName, _node.nodeID, nil);
		if (error != NULL) *error = _pendingError;
		return NO;
	}
	return YES;
}

- (void)sortUsingDescriptors:(NSArray<NSSortDescriptor *> *)sortDescriptors {
	(void)sortDescriptors;
}

- (void)beginBulkInsert {
	if (_begun) return;
	_begun = YES;
	MADQLExecutor *executor = _executor;
	if (executor == nil) {
		_pendingError = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									   @"The source row sink has no executor.", @"execute", _sourceName, _node.nodeID, nil);
		return;
	}
	NSError *beginError = nil;
	if (![executor sourceSinkWillBegin: self error: &beginError]) {
		_pendingError = beginError ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
													 @"The source result table could not be prepared.",
													 @"execute", _sourceName, _node.nodeID, nil);
		return;
	}
	if (_usesFallbackTable) {
		NSUInteger columns = MAX(_expectedSourceColumns, _sinkColumnKeys.count);
		_fallbackTable = [[MADDataTableVirtual alloc] initWithNumberOfColumns: columns];
		for (NSString *key in _sinkColumnKeys) {
			MADDataColumn *column = _sinkColumns[key];
			if (column != nil) [_fallbackTable addColumn: column];
		}
	}
}

- (void)endBulkInsert {
	if (!_begun) [self beginBulkInsert];
	_finished = YES;
	if (_pendingError != nil) {
		if (_insertStatement != NULL) {
			sqlite3_finalize(_insertStatement);
			_insertStatement = NULL;
		}
		return;
	}
	MADQLExecutor *executor = _executor;
	if (executor == nil) return;
	NSError *endError = nil;
	BOOL ok = NO;
	if (_usesFallbackTable) {
		ok = [executor sourceSinkDidEndFallback: self error: &endError];
	} else {
		ok = [executor sourceSinkDidEnd: self error: &endError];
	}
	if (!ok) {
		_pendingError = endError ?: MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
												   @"The source result was not committed.",
												   @"execute", _sourceName, _node.nodeID, nil);
	}
}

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
- (BOOL)executeSetOperationNode:(MADQLBoundNode *)node error:(NSError **)error;
- (nullable NSString *)setOperationSQLForNode:(MADQLBoundNode *)node
									  columns:(NSArray<MADQueryColumn *> *)columns
									 leftTable:(NSString *)leftTable
									leftColumns:(NSArray<MADQueryColumn *> *)leftColumns
								rightTable:(nullable NSString *)rightTable
							   rightColumns:(nullable NSArray<MADQueryColumn *> *)rightColumns
										error:(NSError **)error;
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
	NSString *_rootTableName;
	NSString *_rootRowColumn;
	NSArray<MADQueryColumn *> *_rootTableColumns;
	NSUInteger _rootTableRowCount;
	NSMutableArray<MADQLExecutionRecord *> *_traceRecords;
	sqlite3 *_sqlite;
	sqlite3_int64 _workspacePageSize;
	MADQLSQLiteInterruptMonitor *_localInterruptMonitor;
	NSString *_temporaryDirectory;
	NSString *_temporaryDatabasePath;
	unsigned long long _nodeValueBytes;
	unsigned long long _peakWorkspaceBytes;
	NSMutableDictionary<NSString *, MADQLResolvedParameter *> *_parametersByFold;
	BOOL _redactParameterValues;
	BOOL _forceLiteralSourceParameters;
	// Production deadline: stored once in the execution entry before the
	// interrupt monitor threads start.  The test-only readiness seam
	// -testingArmTimeoutWithDuration: re-arms it while those monitor threads
	// poll operationWasCancelled, so access is atomic.  Relaxed ordering is
	// sufficient: the deadline is an independent scalar that publishes no other
	// state, and atomicity plus modification order prevents torn reads.
	_Atomic NSTimeInterval _deadline;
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

// Test-only readiness seam: lets a test arm the timeout deadline when the local
// statement is actually ready to execute, after preparation has finished.  The
// production deadline is set once at execute entry and is never re-armed here.
- (void)testingArmTimeoutWithDuration:(NSTimeInterval)duration {
	_maximumTimeout = duration;
	NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + duration;
	atomic_store_explicit(&_deadline, deadline, memory_order_relaxed);
}

- (unsigned long long)testingPeakWorkspaceBytes {
	return _peakWorkspaceBytes;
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
	_rootTableName = nil;
	_rootRowColumn = nil;
	_rootTableColumns = nil;
	_rootTableRowCount = 0;
	_nodeValueBytes = 0;
	_peakWorkspaceBytes = 0;
	[_parametersByFold removeAllObjects];
	_redactParameterValues = NO;
	_forceLiteralSourceParameters = NO;
	_localTableCounter = 0;
	atomic_store_explicit(&_deadline, 0, memory_order_relaxed);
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
		NSMutableArray<MADQueryColumn *> *internalColumns = [NSMutableArray array];
		for (MADQLBoundOutput *output in node.outputs ?: @[]) {
			if (output.isPrivate) {
				[internalColumns addObject: [[MADQueryColumn alloc] initWithKey: output.key
																		   name: output.name.length > 0 ? output.name : output.key
																		   kind: output.kind
																		  scale: output.scale]];
			} else if (output.key.length > 0) {
				[outputKeys addObject: output.key];
			}
		}
		stage.outputKeys = outputKeys;
		stage.internalColumns = internalColumns;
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
		} else if (node.kind == MADQLBoundNodeKindSetOperation) {
			stage.kind = MADQLPlanStageKindSetOperation;
			stage.executionSite = @"local";
			NSMutableArray<NSString *> *reads = [NSMutableArray array];
			for (NSString *dependency in node.dependencies) {
				MADQLBoundNode *upstream = bound.nodesByID[dependency];
				NSString *readName = upstream.name.length > 0 ? upstream.name : dependency;
				if (readName.length > 0) [reads addObject: readName];
			}
			stage.reads = reads;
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
		for (MADQLBoundOutput *output in root.outputs) if (!output.isPrivate) [keys addObject: output.key];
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
			stage.executionSite = (node.kind == MADQLBoundNodeKindLocal ||
								   node.kind == MADQLBoundNodeKindSetOperation) ? @"local" : @"source";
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
		if (node.kind != MADQLBoundNodeKindLocal &&
			(node.kind == MADQLBoundNodeKindSyntheticScan ||
			 node.kind == MADQLBoundNodeKindSourceLocal)) {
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
	NSTimeInterval deadline = atomic_load_explicit(&_deadline, memory_order_relaxed);
	if (deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > deadline) return YES;
	return NO;
}

- (NSError *)cancellationError {
	NSTimeInterval deadline = atomic_load_explicit(&_deadline, memory_order_relaxed);
	BOOL timedOut = deadline > 0 && [NSDate timeIntervalSinceReferenceDate] > deadline && !_options.cancelled;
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
	NSDictionary<NSString *, MADQLResolvedParameter *> *resolved = nil;
	NSError *parameterError = nil;
	if (!MADQLResolveParameterValues(statement, _options.parameterValues, YES, &resolved, &parameterError)) {
		if (error) *error = parameterError;
		return NO;
	}
	_parametersByFold = [resolved mutableCopy] ?: [NSMutableDictionary dictionary];
	return YES;
}

- (MADQLResolvedParameter *)resolvedParameterNamed:(NSString *)name {
	return _parametersByFold[MADQLParameterFold(name)];
}

- (MADDatabaseParameter *)databaseParameterForResolvedParameter:(MADQLResolvedParameter *)parameter {
	MADDatabaseParameterKind kind = MADDatabaseParameterKindText;
	switch (parameter.typeKind) {
		case MADQLParameterTypeKindInteger: kind = MADDatabaseParameterKindInteger; break;
		case MADQLParameterTypeKindDecimal: kind = MADDatabaseParameterKindDecimal; break;
		case MADQLParameterTypeKindText: kind = MADDatabaseParameterKindText; break;
		case MADQLParameterTypeKindBoolean: kind = MADDatabaseParameterKindBoolean; break;
		case MADQLParameterTypeKindDate: kind = MADDatabaseParameterKindDate; break;
		case MADQLParameterTypeKindTime: kind = MADDatabaseParameterKindTime; break;
		case MADQLParameterTypeKindTimestamp: kind = MADDatabaseParameterKindTimestamp; break;
		case MADQLParameterTypeKindTimestamptz: kind = MADDatabaseParameterKindTimestamptz; break;
	}
	id value = parameter.value;
	if (value == nil || [value isKindOfClass: [NSNull class]]) {
		return [MADDatabaseParameter nullParameterWithKind: kind
												 precision: parameter.precision
													 scale: (NSUInteger)parameter.scale];
	}
	switch (parameter.typeKind) {
		case MADQLParameterTypeKindInteger:
			return [MADDatabaseParameter integerParameterWithValue: [(NSNumber *)value longLongValue]];
		case MADQLParameterTypeKindDecimal:
			return [MADDatabaseParameter decimalParameterWithValue: (NSString *)value
														 precision: parameter.precision
															 scale: (NSUInteger)parameter.scale];
		case MADQLParameterTypeKindText:
			return [MADDatabaseParameter textParameterWithValue: (NSString *)value];
		case MADQLParameterTypeKindBoolean:
			return [MADDatabaseParameter booleanParameterWithValue: [(NSNumber *)value boolValue]];
		case MADQLParameterTypeKindDate:
			return [MADDatabaseParameter dateParameterWithValue: (NSString *)value];
		case MADQLParameterTypeKindTime:
			return [MADDatabaseParameter timeParameterWithValue: (NSString *)value];
		case MADQLParameterTypeKindTimestamp:
			return [MADDatabaseParameter timestampParameterWithValue: (NSString *)value];
		case MADQLParameterTypeKindTimestamptz:
			return [MADDatabaseParameter timestamptzParameterWithValue: (NSString *)value];
	}
	return nil;
}

- (NSString *)sourceSQLLiteralForParameter:(MADQLResolvedParameter *)parameter
								   context:(MADQLCompileContext *)context
									 error:(NSError **)error {
	id value = parameter.value;
	if (value == nil || [value isKindOfClass: [NSNull class]]) return @"NULL";
	switch (parameter.typeKind) {
		case MADQLParameterTypeKindInteger: {
			long long parsed = [(NSNumber *)value longLongValue];
			return [NSString stringWithFormat: @"%lld", parsed];
		}
		case MADQLParameterTypeKindBoolean: {
			BOOL flag = [(NSNumber *)value boolValue];
			if ([context.driverToken isEqualToString: @"postgres"]) return flag ? @"TRUE" : @"FALSE";
			return flag ? @"1" : @"0";
		}
		case MADQLParameterTypeKindDecimal:
		case MADQLParameterTypeKindText:
		case MADQLParameterTypeKindDate:
		case MADQLParameterTypeKindTime:
		case MADQLParameterTypeKindTimestamp:
		case MADQLParameterTypeKindTimestamptz: {
			NSString *literal = [context.database newSafeLiteral: (NSString *)value onConnection: context.connection];
			if (literal.length == 0) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
											[NSString stringWithFormat: @"The parameter ':%@' could not be rendered as a source literal.",
											 parameter.name],
											context.phase, context.node.sourceName, context.node.nodeID, nil);
				}
				return nil;
			}
			return literal;
		}
	}
	if (error) {
		*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
								[NSString stringWithFormat: @"The parameter ':%@' has an unsupported type.",
								 parameter.name],
								context.phase, context.node.sourceName, context.node.nodeID, nil);
	}
	return nil;
}

- (NSArray<NSString *> *)sourceParameterSecretStringsForDatabase:(MADDatabase *)database
													connection:(id)connection
													 driverToken:(NSString *)driverToken
															node:(MADQLBoundNode *)node {
	if (_parametersByFold.count == 0) return @[];
	MADQLCompileContext *context = [[MADQLCompileContext alloc] init];
	context.database = database;
	context.connection = connection;
	context.driverToken = driverToken ?: @"";
	context.phase = @"execute";
	context.node = node;
	NSMutableSet<NSString *> *secrets = [NSMutableSet set];
	for (MADQLResolvedParameter *parameter in _parametersByFold.allValues) {
		id value = parameter.value;
		if (value == nil || [value isKindOfClass: [NSNull class]]) continue;
		NSString *raw = nil;
		if ([value isKindOfClass: [NSString class]]) raw = value;
		else if ([value isKindOfClass: [NSNumber class]]) raw = [(NSNumber *)value stringValue];
		if (raw.length > 0) {
			if (raw.length > 1) [secrets addObject: raw];
			[secrets addObject: [NSString stringWithFormat: @"'%@'", raw]];
			[secrets addObject: [NSString stringWithFormat: @"\"%@\"", raw]];
		}
		if (parameter.typeKind == MADQLParameterTypeKindBoolean) {
			for (NSString *word in @[ @"true", @"false", @"TRUE", @"FALSE", @"1", @"0" ]) [secrets addObject: word];
		}
		NSString *literal = [self sourceSQLLiteralForParameter: parameter context: context error: NULL];
		if (literal.length > 1) [secrets addObject: literal];
	}
	return [secrets.allObjects sortedArrayUsingComparator: ^NSComparisonResult(NSString *a, NSString *b) {
		if (a.length > b.length) return NSOrderedAscending;
		if (a.length < b.length) return NSOrderedDescending;
		return [a compare: b];
	}];
}

- (BOOL)bindParameter:(MADQLResolvedParameter *)parameter
			toStatement:(sqlite3_stmt *)statement
				  index:(int)index
				   node:(MADQLBoundNode *)node
				  error:(NSError **)error {
	int result = SQLITE_OK;
	id value = parameter.value;
	if (value == nil || [value isKindOfClass: [NSNull class]]) {
		result = sqlite3_bind_null(statement, index);
	} else {
		switch (parameter.typeKind) {
			case MADQLParameterTypeKindInteger:
				result = sqlite3_bind_int64(statement, index, [(NSNumber *)value longLongValue]);
				break;
			case MADQLParameterTypeKindBoolean:
				result = sqlite3_bind_int(statement, index, [(NSNumber *)value boolValue] ? 1 : 0);
				break;
			case MADQLParameterTypeKindDecimal:
			case MADQLParameterTypeKindText:
			case MADQLParameterTypeKindDate:
			case MADQLParameterTypeKindTime:
			case MADQLParameterTypeKindTimestamp:
			case MADQLParameterTypeKindTimestamptz: {
				NSString *text = (NSString *)value;
				NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
				const char *bytes = byteLength > 0 ? text.UTF8String : "";
				if ((byteLength == 0 && text.length > 0) || byteLength > (NSUInteger)INT_MAX ||
					(byteLength > 0 && bytes == NULL)) {
					if (error) {
						*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												[NSString stringWithFormat: @"The parameter ':%@' is not representable as UTF-8 text.",
												 parameter.name],
												@"execute", node.sourceName, node.nodeID, @"storage_failure");
					}
					return NO;
				}
				result = sqlite3_bind_text(statement, index, bytes ?: "", (int)byteLength, SQLITE_TRANSIENT);
				break;
			}
		}
	}
	if (result != SQLITE_OK) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"The parameter ':%@' could not be bound.", parameter.name],
									@"execute", node.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	return YES;
}

- (BOOL)bindLocalParameters:(NSArray<MADQLResolvedParameter *> *)bindings
				toStatement:(sqlite3_stmt *)statement
					   node:(MADQLBoundNode *)node
					  error:(NSError **)error {
	int count = sqlite3_bind_parameter_count(statement);
	if ((NSUInteger)count != bindings.count) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"The local query has %d parameter placeholders for %lu bound values.",
									 count, (unsigned long)bindings.count],
									@"execute", node.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	for (NSUInteger i = 0; i < bindings.count; i++) {
		if (![self bindParameter: bindings[i] toStatement: statement index: (int)i + 1 node: node error: error]) {
			return NO;
		}
	}
	return YES;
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
	atomic_store_explicit(&_deadline, [NSDate timeIntervalSinceReferenceDate] + _maximumTimeout,
						  memory_order_relaxed);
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
	NSString *temporaryRoot = [MADURLFactory newURLLocalTemporaryDirectory].path;
	_temporaryDirectory = temporaryRoot.length > 0
		? [temporaryRoot stringByAppendingPathComponent:
		   [NSString stringWithFormat: @"mad-run-%@", NSUUID.UUID.UUIDString]]
		: nil;
	if (_temporaryDirectory.length == 0) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not create a temporary workspace: The temporary directory is unavailable.",
									@"execute", nil, nil, nil);
		}
		return NO;
	}
	NSError *createError = nil;
	NSURL *workspaceURL = [NSURL fileURLWithPath: _temporaryDirectory isDirectory: YES];
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: workspaceURL
										   createIfMissing: YES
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
	if (![MADPrivateStorage prepareManagedFileAtURL: [NSURL fileURLWithPath: _temporaryDatabasePath]
									 createIfMissing: YES
											   error: &createError]) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"Could not create the local workspace store: %@",
									 createError.localizedDescription ?: @"unknown error"],
									@"execute", nil, nil, nil);
		}
		return NO;
	}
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
	sqlite3_exec(_sqlite, "PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA temp_store=FILE; PRAGMA cache_size=-8000; PRAGMA mmap_size=0;", NULL, NULL, NULL);
	_workspacePageSize = 4096;
	{
		sqlite3_stmt *pageStatement = NULL;
		if (sqlite3_prepare_v2(_sqlite, "PRAGMA page_size;", -1, &pageStatement, NULL) == SQLITE_OK &&
			sqlite3_step(pageStatement) == SQLITE_ROW) {
			sqlite3_int64 size = sqlite3_column_int64(pageStatement, 0);
			if (size > 0) _workspacePageSize = size;
		}
		if (pageStatement != NULL) sqlite3_finalize(pageStatement);
	}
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
	sqlite3_create_function(_sqlite, "mad_int_rem", 2, SQLITE_UTF8, NULL,
							MADQLIntRemFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_abs", 1, SQLITE_UTF8, NULL,
							MADQLIntAbsFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_round", 1, SQLITE_UTF8, NULL,
							MADQLIntRoundFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_int_round", 2, SQLITE_UTF8, NULL,
							MADQLIntRoundFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_abs", 1, SQLITE_UTF8, NULL,
							MADQLDecimalAbsFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_floor", 1, SQLITE_UTF8, NULL,
							MADQLDecimalFloorWrapper, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_ceiling", 1, SQLITE_UTF8, NULL,
							MADQLDecimalCeilingWrapper, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_round", 1, SQLITE_UTF8, NULL,
							MADQLDecimalRoundFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_decimal_round", 2, SQLITE_UTF8, NULL,
							MADQLDecimalRoundFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_abs_dynamic", 1, SQLITE_UTF8, NULL,
							MADQLAbsDynamicFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_ceiling_dynamic", 1, SQLITE_UTF8, NULL,
							MADQLCeilingDynamicFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_floor_dynamic", 1, SQLITE_UTF8, NULL,
							MADQLFloorDynamicFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_round_dynamic", 1, SQLITE_UTF8, NULL,
							MADQLRoundDynamicFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_round_dynamic", 2, SQLITE_UTF8, NULL,
							MADQLRoundDynamicFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_upper_ascii", 1, SQLITE_UTF8, NULL,
							MADQLASCIIUpperFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_lower_ascii", 1, SQLITE_UTF8, NULL,
							MADQLASCIILowerFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_trim_space", 1, SQLITE_UTF8, NULL,
							MADQLTrimFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_length_scalars", 1, SQLITE_UTF8, NULL,
							MADQLLengthFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_substring_scalars", 2, SQLITE_UTF8, NULL,
							MADQLSubstringFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_substring_scalars", 3, SQLITE_UTF8, NULL,
							MADQLSubstringFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_nullif_value", 3, SQLITE_UTF8, NULL,
							MADQLNullIfFunc, NULL, NULL);
	sqlite3_create_function(_sqlite, "mad_cast_value", 6, SQLITE_UTF8, NULL,
							MADQLCastFunc, NULL, NULL);
	sqlite3_create_collation(_sqlite, "mad_decimal", SQLITE_UTF8, NULL, MADQLDecimalCollation);
	return YES;
}

- (void)closeLocalDatabase {
	if (_localInterruptMonitor != nil) {
		[_localInterruptMonitor stop];
		_localInterruptMonitor = nil;
	}
	// Finalize any statement an interrupted path left behind before closing:
	// unfinalized statements keep the connection (and its file handle) alive,
	// which on Windows prevents the workspace directory from being removed.
	MADQLCloseWorkspaceHandle(&_sqlite);
	if (_temporaryDatabasePath.length > 0) {
		// GNUstep's removeItemAtPath does not remove a non-empty directory on
		// Windows, so remove the database file before its workspace directory.
		MADQLRemoveWorkspacePath(_temporaryDatabasePath);
	}
	if (_temporaryDirectory.length > 0) {
		MADQLRemoveWorkspacePath(_temporaryDirectory);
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

#pragma mark - Budgets and streaming inserts

- (unsigned long long)workspaceBytesUsed {
	if (_sqlite == NULL) return 0;
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(_sqlite, "PRAGMA page_count;", -1, &statement, NULL) != SQLITE_OK) {
		if (statement != NULL) sqlite3_finalize(statement);
		return 0;
	}
	sqlite3_int64 pages = 0;
	if (sqlite3_step(statement) == SQLITE_ROW) pages = sqlite3_column_int64(statement, 0);
	sqlite3_finalize(statement);
	if (pages < 0) pages = 0;
	sqlite3_int64 pageSize = _workspacePageSize > 0 ? _workspacePageSize : 4096;
	return (unsigned long long)pages * (unsigned long long)pageSize;
}

- (BOOL)checkWorkspaceBudgetForNode:(MADQLBoundNode *)node error:(NSError **)error {
	unsigned long long used = [self workspaceBytesUsed];
	if (used > _peakWorkspaceBytes) _peakWorkspaceBytes = used;
	if (_maximumTemporaryBytes == 0 || used <= _maximumTemporaryBytes) return YES;
	if (error) {
		*error = MADQLMakeError(MADQLErrorLimit, @"E_LIMIT",
								[NSString stringWithFormat: @"The temporary workspace exceeded the limit of %llu bytes.",
								 _maximumTemporaryBytes],
								@"execute", node.sourceName, node.nodeID, @"budget_exceeded");
	}
	return NO;
}

- (NSError *)rowLimitErrorForNode:(MADQLBoundNode *)node
					   sourceName:(nullable NSString *)sourceName
							 rows:(NSUInteger)rows {
	NSString *message = sourceName.length > 0
		? [NSString stringWithFormat: @"The source '%@' returned more than %lu rows.",
		   sourceName, (unsigned long)_maximumRows]
		: [NSString stringWithFormat: @"The node '%@' returned more than %lu rows.",
		   node.name, (unsigned long)_maximumRows];
	return MADQLMakeError(MADQLErrorLimit, @"E_LIMIT", message, @"execute",
						  sourceName, node.nodeID, @"budget_exceeded");
}

- (NSError *)byteLimitErrorForNode:(MADQLBoundNode *)node sourceName:(nullable NSString *)sourceName {
	NSString *message = sourceName.length > 0
		? [NSString stringWithFormat: @"The source '%@' exceeded the byte limit of %llu bytes.",
		   sourceName, _maximumBytes]
		: [NSString stringWithFormat: @"The node '%@' exceeded the byte limit of %llu bytes.",
		   node.name, _maximumBytes];
	return MADQLMakeError(MADQLErrorLimit, @"E_LIMIT", message, @"execute",
						  sourceName, node.nodeID, @"budget_exceeded");
}

- (BOOL)prepareInsertStatementForTable:(NSString *)tableName
							   columns:(NSArray<MADQueryColumn *> *)columns
							  statement:(sqlite3_stmt * _Nullable * _Nullable)outStatement
								  error:(NSError **)error {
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
		if (statement != NULL) sqlite3_finalize(statement);
		if (MADQLSQLiteResultIsInterrupt(prepareResult) && [self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not prepare the local insert.", @"execute", nil, nil, nil);
		}
		return NO;
	}
	if (outStatement != NULL) *outStatement = statement;
	else sqlite3_finalize(statement);
	return YES;
}

- (BOOL)bindRowValues:(NSArray *)row
			  columns:(NSArray<MADQueryColumn *> *)columns
			statement:(sqlite3_stmt *)statement
			  failure:(NSString * _Nullable * _Nullable)outFailure {
	if (outFailure != NULL) *outFailure = nil;
	for (NSUInteger c = 0; c < columns.count; c++) {
		MADQueryColumn *column = columns[c];
		id value = c < row.count ? row[c] : [NSNull null];
		int index = (int)(c + 1);
		int result = SQLITE_OK;
		if (value == nil || [value isKindOfClass: [NSNull class]]) {
			result = sqlite3_bind_null(statement, index);
		} else {
			switch (column.kind) {
				case MADQueryValueKindInteger:
					result = sqlite3_bind_int64(statement, index, [value longLongValue]);
					break;
				case MADQueryValueKindBoolean:
					result = sqlite3_bind_int(statement, index, [value boolValue] ? 1 : 0);
					break;
				case MADQueryValueKindBinary: {
					NSData *data = [value isKindOfClass: [NSData class]] ? value : [NSData data];
					if (data.length > (NSUInteger)INT_MAX) {
						if (outFailure != NULL) *outFailure = @"a binary value is too large for the workspace";
						return NO;
					}
					if (data.length == 0) result = sqlite3_bind_zeroblob(statement, index, 0);
					else result = sqlite3_bind_blob(statement, index, data.bytes, (int)data.length, SQLITE_TRANSIENT);
				} break;
				default: {
					NSString *text = [value isKindOfClass: [NSString class]] ? value : [value description];
					NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
					if ((byteLength == 0 && text.length > 0) || byteLength > (NSUInteger)INT_MAX) {
						if (outFailure != NULL) *outFailure = @"a text value is not representable in the workspace";
						return NO;
					}
					const char *bytes = byteLength > 0 ? text.UTF8String : "";
					if (byteLength > 0 && bytes == NULL) {
						if (outFailure != NULL) *outFailure = @"a text value is not valid UTF-8";
						return NO;
					}
					result = sqlite3_bind_text(statement, index, bytes ?: "", (int)byteLength, SQLITE_TRANSIENT);
				} break;
			}
		}
		if (result != SQLITE_OK) {
			if (outFailure != NULL) {
				const char *message = sqlite3_errmsg(_sqlite);
				*outFailure = message != NULL ? [NSString stringWithUTF8String: message] : @"a value could not be bound";
			}
			return NO;
		}
	}
	return YES;
}
- (BOOL)resolveSourceColumnsForNode:(MADQLBoundNode *)node
						  fieldKeys:(NSArray<NSString *> *)fieldKeys
						dataColumns:(NSDictionary<NSString *, MADDataColumn *> *)dataColumns
						outComplete:(BOOL *)outComplete
						 outColumns:(NSArray<MADQueryColumn *> * _Nullable * _Nullable)outColumns
							  error:(NSError **)error {
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray arrayWithCapacity: node.outputs.count];
	BOOL complete = YES;
	for (NSUInteger index = 0; index < node.outputs.count; index++) {
		MADQLBoundOutput *output = node.outputs[index];
		NSString *fieldKey = index < fieldKeys.count ? fieldKeys[index] : nil;
		MADDataColumn *dataColumn = fieldKey.length > 0 ? dataColumns[fieldKey] : nil;
		MADQueryValueKind kind = output.kind;
		if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
			kind = dataColumn != nil ? MADQLKindForColumnType(dataColumn.type) : MADQueryValueKindUnknown;
			if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
				complete = NO;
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
					return NO;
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
	if (outComplete != NULL) *outComplete = complete;
	if (outColumns != NULL) *outColumns = columns;
	return YES;
}

- (NSArray<NSNumber *> *)publicOutputIndexesForNode:(MADQLBoundNode *)node
										   allColumns:(NSArray<MADQueryColumn *> *)allColumns {
	NSMutableArray<NSNumber *> *indexes = [NSMutableArray array];
	for (NSUInteger i = 0; i < node.outputs.count && i < allColumns.count; i++) {
		MADQLBoundOutput *output = node.outputs[i];
		if (node.kind == MADQLBoundNodeKindSyntheticScan || !output.isPrivate) {
			[indexes addObject: @(i)];
		}
	}
	if (indexes.count == 0) {
		for (NSUInteger i = 0; i < allColumns.count; i++) [indexes addObject: @(i)];
	}
	return indexes;
}

- (BOOL)sourceSinkWillBegin:(MADQLSourceSink *)sink error:(NSError **)error {
	MADQLBoundNode *node = sink.node;
	if (node == nil || _sqlite == NULL) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The source result table is not available.", @"execute", sink.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	if (sink.columnKeys.count != sink.expectedSourceColumns) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorSource, @"E_SOURCE",
									[NSString stringWithFormat: @"The source '%@' returned %lu columns for %lu outputs.",
									 sink.sourceName, (unsigned long)sink.columnKeys.count,
									 (unsigned long)sink.expectedSourceColumns],
									@"execute", sink.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	NSArray<NSString *> *fieldKeys = [sink.columnKeys copy];
	BOOL complete = YES;
	NSArray<MADQueryColumn *> *columns = nil;
	if (![self resolveSourceColumnsForNode: node
								 fieldKeys: fieldKeys
							   dataColumns: sink.columns
							   outComplete: &complete
								outColumns: &columns
									 error: error]) {
		return NO;
	}
	if (!complete) {
		sink.usesFallbackTable = YES;
		return YES;
	}
	sink.resolvedColumns = columns;
	BOOL isRoot = node.isRoot || [node.nodeID isEqualToString: self.boundStatement.rootNodeID];
	NSString *tableName = [self nextLocalTableName];
	NSArray<MADQueryColumn *> *storeColumns = columns;
	if (isRoot) {
		NSArray<NSNumber *> *publicIndexes = [self publicOutputIndexesForNode: node allColumns: columns];
		NSMutableArray<MADQueryColumn *> *publicColumns = [NSMutableArray arrayWithCapacity: publicIndexes.count];
		for (NSNumber *index in publicIndexes) [publicColumns addObject: columns[index.unsignedIntegerValue]];
		storeColumns = [publicColumns copy];
		NSString *rowColumn = nil;
		if (![self createResultTable: tableName columns: storeColumns rowColumn: &rowColumn error: error]) return NO;
		sink.rootTableName = tableName;
		sink.rootRowColumn = rowColumn;
		sink.rootColumns = storeColumns;
		sink.rootPublicIndexes = publicIndexes;
	} else {
		sink.localTableName = tableName;
		if (![self createLocalTable: tableName columns: columns error: error]) return NO;
	}
	if (![self checkWorkspaceBudgetForNode: node error: error]) return NO;
	sqlite3_stmt *insert = NULL;
	if (![self prepareInsertStatementForTable: tableName columns: storeColumns statement: &insert error: error]) return NO;
	sink.insertStatement = insert;
	if (sqlite3_exec(_sqlite, "BEGIN;", NULL, NULL, NULL) != SQLITE_OK) {
		sqlite3_finalize(insert);
		sink.insertStatement = NULL;
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not start the local insert.", @"execute",
									sink.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	return YES;
}

- (BOOL)sourceSink:(MADQLSourceSink *)sink appendRow:(NSDictionary *)row error:(NSError **)error {
	MADQLBoundNode *node = sink.node;
	if ([self operationWasCancelled]) {
		if (error) *error = [self cancellationError];
		return NO;
	}
	NSArray<MADQueryColumn *> *columns = sink.resolvedColumns;
	NSArray<NSString *> *fieldKeys = sink.columnKeys;
	NSError *rowError = nil;
	@autoreleasepool {
		NSMutableArray *values = [[NSMutableArray alloc] initWithCapacity: columns.count];
		for (NSUInteger c = 0; c < columns.count; c++) {
			MADQueryColumn *column = columns[c];
			id raw = row[fieldKeys[c]];
			NSString *normalizationFailure = nil;
			id value = MADQLNormalizedValue(raw, column.kind, column.scale, &normalizationFailure);
			if (value == nil) {
				rowError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
										  [NSString stringWithFormat:
										   @"The source '%@' returned %@ for the output '%@'.",
										   sink.sourceName, normalizationFailure ?: @"an unrepresentable value", column.key],
										  @"execute", sink.sourceName, node.nodeID, @"numeric_loss");
				break;
			}
			_nodeValueBytes += MADQLApproximateBytesForValue(value);
			if (_maximumBytes > 0 && _nodeValueBytes > _maximumBytes) {
				rowError = [self byteLimitErrorForNode: node sourceName: sink.sourceName];
				break;
			}
			[values addObject: value];
		}
		if (rowError == nil) {
			NSUInteger nextCount = sink.rowCount + 1;
			if (_maximumRows > 0 && nextCount > _maximumRows) {
				rowError = [self rowLimitErrorForNode: node sourceName: sink.sourceName rows: nextCount];
			} else if (sink.insertStatement != NULL) {
				NSArray *storeValues = values;
				NSArray<MADQueryColumn *> *storeColumns = columns;
				if (sink.rootTableName.length > 0) {
					storeColumns = sink.rootColumns;
					if (!MADQLIndexesAreIdentity(sink.rootPublicIndexes, values.count)) {
						NSMutableArray *publicValues = [[NSMutableArray alloc] initWithCapacity: sink.rootPublicIndexes.count];
						for (NSNumber *index in sink.rootPublicIndexes) {
							NSUInteger i = index.unsignedIntegerValue;
							[publicValues addObject: i < values.count ? values[i] : [NSNull null]];
						}
						storeValues = publicValues;
					}
				}
				NSString *bindFailure = nil;
				if (![self bindRowValues: storeValues columns: storeColumns statement: sink.insertStatement failure: &bindFailure]) {
					rowError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
											  [NSString stringWithFormat: @"Could not store a local row: %@.",
											   bindFailure ?: @"a value could not be bound"],
											  @"execute", sink.sourceName, node.nodeID, @"storage_failure");
				} else {
					int stepResult = sqlite3_step(sink.insertStatement);
					if (stepResult != SQLITE_DONE) {
						if (MADQLSQLiteResultIsInterrupt(stepResult) && [self operationWasCancelled]) {
							rowError = [self cancellationError];
						} else {
							rowError = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
															  [NSString stringWithFormat: @"Could not store a local row: %s",
															   sqlite3_errmsg(_sqlite)],
															  @"execute", sink.sourceName, node.nodeID, nil);
						}
					} else {
						sqlite3_reset(sink.insertStatement);
						sqlite3_clear_bindings(sink.insertStatement);
						if (nextCount % 2048 == 0) {
							NSError *budgetError = nil;
							if (![self checkWorkspaceBudgetForNode: node error: &budgetError]) {
								rowError = budgetError;
							}
						}
					}
				}
			}
		}
	}
	if (rowError != nil) {
		if (error) *error = rowError;
		return NO;
	}
	sink.rowCount++;
	return YES;
}

- (BOOL)sourceSinkDidEnd:(MADQLSourceSink *)sink error:(NSError **)error {
	MADQLBoundNode *node = sink.node;
	if (sink.insertStatement != NULL) {
		sqlite3_stmt *insert = sink.insertStatement;
		sink.insertStatement = NULL;
		sqlite3_finalize(insert);
		NSError *budgetError = nil;
		if (![self checkWorkspaceBudgetForNode: node error: &budgetError]) {
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
			if (error) *error = budgetError;
			return NO;
		}
		int commitResult = sqlite3_exec(_sqlite, "COMMIT;", NULL, NULL, NULL);
		if (commitResult != SQLITE_OK) {
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
			if (MADQLSQLiteResultIsInterrupt(commitResult) && [self operationWasCancelled]) {
				if (error) *error = [self cancellationError];
			} else if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"Could not commit the local rows: %s",
										 sqlite3_errmsg(_sqlite)],
										@"execute", sink.sourceName, node.nodeID, nil);
			}
			return NO;
		}
		if (![self checkWorkspaceBudgetForNode: node error: error]) return NO;
	}
	[self registerResolvedColumns: sink.resolvedColumns forNode: node];
	if (sink.rootTableName.length > 0) {
		_rootTableName = sink.rootTableName;
		_rootRowColumn = sink.rootRowColumn;
		_rootTableColumns = sink.rootColumns;
		_rootTableRowCount = sink.rowCount;
		_rootRows = nil;
	} else if (sink.localTableName.length > 0) {
		_localTableByNodeID[node.nodeID] = sink.localTableName;
	}
	return YES;
}

- (BOOL)sourceSinkDidEndFallback:(MADQLSourceSink *)sink error:(NSError **)error {
	MADQLBoundNode *node = sink.node;
	MADDataTableVirtual *table = sink.fallbackTable;
	if (table == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The source result table was not created.", @"execute",
									sink.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	NSArray<MADQueryColumn *> *columns = [self resolvedColumnsForSourceTable: table
																		node: node
																  fieldKeys: table.columnKeys
																	  error: error];
	if (columns == nil) return NO;
	NSArray<NSArray *> *rows = [self normalizedSourceRowsForTable: table
															 node: node
														fieldKeys: table.columnKeys
														  columns: columns
													   sourceName: sink.sourceName
															error: error];
	if (rows == nil) return NO;
	if (_maximumRows > 0 && rows.count > _maximumRows) {
		if (error) *error = [self rowLimitErrorForNode: node sourceName: sink.sourceName rows: rows.count];
		return NO;
	}
	if (![self materializeRows: rows forNode: node columns: columns error: error]) return NO;
	[self registerResolvedColumns: columns forNode: node];
	BOOL isRoot = node.isRoot || [node.nodeID isEqualToString: self.boundStatement.rootNodeID];
	if (isRoot) _rootRows = rows;
	sink.rowCount = rows.count;
	(void)sink;
	return YES;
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
		NSString *driverToken = descriptor.driverToken ?: node.driverToken;
		for (MADQLBoundOrderKey *key in orderKeys) {
			MADQLSourceOrderStrategy strategy = MADQLSourceOrderStrategyForDriverToken(driverToken, key.direction, key.nullsPlacement);
			if (strategy == MADQLSourceOrderStrategyUnsupported) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											@"A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
											@"execute", descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
				}
				return NO;
			}
			if (strategy != MADQLSourceOrderStrategyNativeClause &&
				key.referenceBindingKind == MADQLReferenceBindingKindOutputKey) {
				MADQLBoundOutput *output = nil;
				for (MADQLBoundOutput *candidate in node.outputs) {
					if ([candidate.key isEqualToString: key.outputKey] ||
						MADQLASCIIFoldEqual(candidate.key, key.outputKey)) {
						output = candidate;
						break;
					}
				}
				BOOL resolvable = output.isSimpleField && output.sourceAlias.length > 0 && output.sourceField.length > 0;
				if (resolvable) {
					resolvable = NO;
					for (MADQLBoundInput *candidate in node.inputs) {
						if ([candidate.alias isEqualToString: output.sourceAlias] ||
							MADQLASCIIFoldEqual(candidate.alias, output.sourceAlias)) {
							resolvable = YES;
							break;
						}
					}
				}
				if (!resolvable) {
					if (error) {
						*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
												@"A source-local order by an output alias is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
												@"execute", descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
					}
					return NO;
				}
			}
		}
	}
	return YES;
}

- (BOOL)executeNode:(MADQLBoundNode *)node error:(NSError **)error {
	_nodeValueBytes = 0;
	if (node.kind == MADQLBoundNodeKindLocal) {
		return [self executeLocalNode: node error: error];
	}
	if (node.kind == MADQLBoundNodeKindSetOperation) {
		return [self executeSetOperationNode: node error: error];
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
	NSMutableArray<MADDatabaseParameter *> *boundParameters = nil;
	BOOL nativeBinding = NO;
	BOOL usedLiteralFallback = NO;
	NSString *sql = [self sourceSQLForNode: node descriptor: descriptor database: session.database
								connection: session.connection phase: @"execute"
								parameters: &boundParameters nativeBinding: &nativeBinding error: error];
	if (sql == nil) return NO;
	id<MADDatabaseDataSource> dataSource = session.database;
	if (nativeBinding && boundParameters.count > 0 &&
		[dataSource respondsToSelector: @selector(canExecuteSQLWithBoundParameters:parameters:)] &&
		![dataSource canExecuteSQLWithBoundParameters: sql parameters: boundParameters]) {
		BOOL previousForce = _forceLiteralSourceParameters;
		_forceLiteralSourceParameters = YES;
		boundParameters = nil;
		nativeBinding = NO;
		usedLiteralFallback = YES;
		sql = [self sourceSQLForNode: node descriptor: descriptor database: session.database
						  connection: session.connection phase: @"execute"
						  parameters: &boundParameters nativeBinding: &nativeBinding error: error];
		_forceLiteralSourceParameters = previousForce;
		if (sql == nil) return NO;
	}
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
	NSString *traceSQL = sql;
	if (_parametersByFold.count > 0) {
		BOOL previousRedaction = _redactParameterValues;
		BOOL previousForce = _forceLiteralSourceParameters;
		_redactParameterValues = YES;
		_forceLiteralSourceParameters = usedLiteralFallback;
		NSString *redacted = [self sourceSQLForNode: node descriptor: descriptor database: session.database
										 connection: session.connection phase: @"execute" error: NULL];
		_forceLiteralSourceParameters = previousForce;
		_redactParameterValues = previousRedaction;
		traceSQL = redacted.length > 0 ? redacted : @"(redacted)";
	}
	MADQLSourceSink *sink = [[MADQLSourceSink alloc] init];
	sink.executor = self;
	sink.node = node;
	sink.sourceName = descriptor.logicalName;
	sink.expectedSourceColumns = expectedSourceColumns;
	NSError *executeError = nil;
	BOOL ok = NO;
	if (nativeBinding && boundParameters.count > 0 &&
		[dataSource respondsToSelector: @selector(executeSQL:withParameters:fieldKeys:onConnection:intoResultTable:withError:)]) {
		ok = [dataSource executeSQL: sql
					 withParameters: boundParameters
						  fieldKeys: fieldKeys
					   onConnection: session.connection
					intoResultTable: sink
						  withError: &executeError];
	} else {
		ok = [session.database executeSQL: sql
								fieldKeys: fieldKeys
							 onConnection: session.connection
						  intoResultTable: sink
								withError: &executeError];
	}
	if (sink.pendingError != nil) {
		if (error) *error = sink.pendingError;
		return NO;
	}
	if (!ok) {
		if ([self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else if (error) {
			NSError *safeError = executeError;
			if (_parametersByFold.count > 0) {
				NSArray<NSString *> *secrets = [self sourceParameterSecretStringsForDatabase: session.database
																									  connection: session.connection
																									 driverToken: descriptor.driverToken
																											node: node];
				safeError = MADQLSanitizedError(executeError, secrets, 0);
			}
			*error = MADQLSourceQueryError(safeError, descriptor.logicalName, node.nodeID);
		}
		return NO;
	}
	if (!sink.finished) {
		[sink endBulkInsert];
		if (sink.pendingError != nil) {
			if (error) *error = sink.pendingError;
			return NO;
		}
	}
	if ([self operationWasCancelled]) {
		if (error) *error = [self cancellationError];
		return NO;
	}
	[self appendTraceRecordForNode: node
						sourceName: descriptor.logicalName
						 sourceSQL: traceSQL
					   sourceReads: 1
				  rowsMaterialized: sink.rowCount];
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
			_nodeValueBytes += MADQLApproximateBytesForValue(value);
			if (_maximumBytes > 0 && _nodeValueBytes > _maximumBytes) {
				if (error) *error = [self byteLimitErrorForNode: node sourceName: sourceName];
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
	context.nativeParameterBinding = !_forceLiteralSourceParameters && database != nil &&
		[database respondsToSelector: @selector(executeSQL:withParameters:fieldKeys:onConnection:intoResultTable:withError:)];
	context.sourceBindings = [NSMutableArray array];
	context.sourceParameterIndex = 0;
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
					 parameters:(NSMutableArray<MADDatabaseParameter *> * _Nullable * _Nullable)outParameters
				  nativeBinding:(BOOL * _Nullable)outNativeBinding
						 error:(NSError **)error {
	if (outParameters != NULL) *outParameters = nil;
	if (outNativeBinding != NULL) *outNativeBinding = NO;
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
		if (outNativeBinding != NULL) *outNativeBinding = context.nativeParameterBinding;
		if (outParameters != NULL && context.nativeParameterBinding) *outParameters = context.sourceBindings;
		return sql;
	}
	return nil;
}

- (NSString *)sourceSQLForNode:(MADQLBoundNode *)node
					descriptor:(MADQLSourceDescriptor *)descriptor
					  database:(MADDatabase *)database
					connection:(id)connection
						 phase:(NSString *)phase
						 error:(NSError **)error {
	return [self sourceSQLForNode: node descriptor: descriptor database: database
					   connection: connection phase: phase parameters: NULL nativeBinding: NULL error: error];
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
	context.localBindings = [NSMutableArray array];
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
			if (expression.operation == MADQLExpressionOperatorRemainder) {
				return MADQueryValueKindInteger;
			}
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
		case MADQLExpressionKindFunction: {
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			switch (expression.scalarFunction) {
				case MADQLScalarFunctionAbs:
				case MADQLScalarFunctionCeiling:
				case MADQLScalarFunctionFloor: {
					if (arguments.count < 1) return MADQueryValueKindUnknown;
					int16_t operandScale = 0;
					MADQueryValueKind operandKind = [self inferKindForExpression: arguments[0]
																			scale: &operandScale context: context depth: depth + 1];
					if (operandKind == MADQueryValueKindNull) return MADQueryValueKindNull;
					if (expression.scalarFunction == MADQLScalarFunctionAbs) {
						if (outScale != NULL) *outScale = operandScale;
						return operandKind;
					}
					if (operandKind == MADQueryValueKindInteger) return MADQueryValueKindInteger;
					if (operandKind == MADQueryValueKindNumber) {
						if (outScale != NULL) *outScale = 0;
						return MADQueryValueKindNumber;
					}
					return MADQueryValueKindUnknown;
				}
				case MADQLScalarFunctionRound: {
					if (arguments.count < 1) return MADQueryValueKindUnknown;
					int16_t operandScale = 0;
					MADQueryValueKind operandKind = [self inferKindForExpression: arguments[0]
																			scale: &operandScale context: context depth: depth + 1];
					if (operandKind == MADQueryValueKindNull) return MADQueryValueKindNull;
					if (operandKind == MADQueryValueKindInteger) return MADQueryValueKindInteger;
					if (operandKind == MADQueryValueKindNumber) {
						if (outScale != NULL) *outScale = operandScale;
						return MADQueryValueKindNumber;
					}
					return MADQueryValueKindUnknown;
				}
				case MADQLScalarFunctionNullIf: {
					if (arguments.count < 1) return MADQueryValueKindUnknown;
					int16_t firstScale = 0;
					MADQueryValueKind firstKind = [self inferKindForExpression: arguments[0]
																		 scale: &firstScale context: context depth: depth + 1];
					if (outScale != NULL) *outScale = firstScale;
					return firstKind;
				}
				case MADQLScalarFunctionUpper:
				case MADQLScalarFunctionLower:
				case MADQLScalarFunctionTrim:
				case MADQLScalarFunctionSubstring: {
					for (MADQLExpression *argument in arguments) {
						MADQueryValueKind kind = [self inferKindForExpression: argument scale: NULL
																		context: context depth: depth + 1];
						if (kind == MADQueryValueKindNull) return MADQueryValueKindNull;
					}
					return MADQueryValueKindText;
				}
				case MADQLScalarFunctionLength: {
					if (arguments.count < 1) return MADQueryValueKindUnknown;
					MADQueryValueKind kind = [self inferKindForExpression: arguments[0] scale: NULL
																	context: context depth: depth + 1];
					if (kind == MADQueryValueKindNull) return MADQueryValueKindNull;
					return MADQueryValueKindInteger;
				}
				case MADQLScalarFunctionNone:
					return MADQueryValueKindUnknown;
			}
			return MADQueryValueKindUnknown;
		}
		case MADQLExpressionKindCast: {
			switch (expression.castTypeKind) {
				case MADQLParameterTypeKindInteger:
					return MADQueryValueKindInteger;
				case MADQLParameterTypeKindDecimal:
					if (outScale != NULL) *outScale = (int16_t)MIN(expression.castScale, (NSUInteger)38);
					return MADQueryValueKindNumber;
				case MADQLParameterTypeKindText:
					return MADQueryValueKindText;
				case MADQLParameterTypeKindBoolean:
					return MADQueryValueKindBoolean;
				case MADQLParameterTypeKindDate:
					return MADQueryValueKindDate;
				case MADQLParameterTypeKindTime:
					return MADQueryValueKindTime;
				case MADQLParameterTypeKindTimestamp:
				case MADQLParameterTypeKindTimestamptz:
					return MADQueryValueKindTimestamp;
			}
			return MADQueryValueKindUnknown;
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

static BOOL MADQLExpressionContainsOffsetAwareTimestamptz(MADQLExpression *expression,
															   MADQLStatement *statement) {
	if (expression == nil) return NO;
	if (expression.kind == MADQLExpressionKindLiteral) {
		return expression.literalKind == MADQLLiteralKindTimestamptz;
	}
	if (expression.kind == MADQLExpressionKindParameter) {
		NSString *name = expression.parameterName ?: @"";
		for (MADQLParameterDeclaration *declaration in statement.parameters) {
			if (MADQLASCIIFoldEqual(declaration.name.text, name)) {
				return declaration.typeKind == MADQLParameterTypeKindTimestamptz;
			}
		}
		return NO;
	}
	if (expression.kind == MADQLExpressionKindReference) return NO;
	if (MADQLExpressionContainsOffsetAwareTimestamptz(expression.operand, statement)) return YES;
	if (MADQLExpressionContainsOffsetAwareTimestamptz(expression.left, statement)) return YES;
	if (MADQLExpressionContainsOffsetAwareTimestamptz(expression.right, statement)) return YES;
	if (MADQLExpressionContainsOffsetAwareTimestamptz(expression.elseExpression, statement)) return YES;
	for (MADQLExpression *argument in expression.arguments) {
		if (MADQLExpressionContainsOffsetAwareTimestamptz(argument, statement)) return YES;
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
	MADQLStatement *statement = context.boundStatement.statement ?: _statement;
	if (MADQLExpressionContainsOffsetAwareTimestamptz(leftExpression, statement) ||
		MADQLExpressionContainsOffsetAwareTimestamptz(rightExpression, statement)) {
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
		case MADQLExpressionKindParameter: {
			MADQLResolvedParameter *parameter = [self resolvedParameterNamed: expression.parameterName];
			if (parameter == nil) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: [NSString stringWithFormat: @"The parameter ':%@' is not declared or bound.",
								  expression.parameterName ?: @""]
						 reason: @"unknown_parameter"];
				return nil;
			}
			if (context.localBindings == nil) context.localBindings = [NSMutableArray array];
			[context.localBindings addObject: parameter];
			return @"?";
		}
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
				operation != MADQLExpressionOperatorDivide &&
				operation != MADQLExpressionOperatorRemainder) {
				[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
						 detail: @"The binary operator is not supported." reason: nil];
				return nil;
			}
			if (operation == MADQLExpressionOperatorRemainder) {
				NSString *leftSQL = [self compileLocalExpression: expression.left context: context];
				if (leftSQL == nil) return nil;
				NSString *rightSQL = [self compileLocalExpression: expression.right context: context];
				if (rightSQL == nil) return nil;
				MADQueryValueKind leftKind = [self inferKindForExpression: expression.left scale: NULL context: context];
				MADQueryValueKind rightKind = [self inferKindForExpression: expression.right scale: NULL context: context];
				BOOL badLeft = (leftKind != MADQueryValueKindInteger && leftKind != MADQueryValueKindUnknown &&
								leftKind != MADQueryValueKindNull);
				BOOL badRight = (rightKind != MADQueryValueKindInteger && rightKind != MADQueryValueKindUnknown &&
								 rightKind != MADQueryValueKindNull);
				if (badLeft || badRight) {
					[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
							 detail: @"Remainder requires integer operands." reason: @"incompatible_types"];
					return nil;
				}
				return [NSString stringWithFormat: @"mad_int_rem(%@, %@)", leftSQL, rightSQL];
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
		case MADQLExpressionKindFunction: {
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			switch (expression.scalarFunction) {
				case MADQLScalarFunctionAbs:
				case MADQLScalarFunctionCeiling:
				case MADQLScalarFunctionFloor: {
					if (arguments.count != 1) {
						[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
								 detail: @"A scalar function has the wrong arity." reason: nil];
						return nil;
					}
					MADQueryValueKind kind = [self inferKindForExpression: arguments[0] scale: NULL context: context];
					if (kind != MADQueryValueKindInteger && kind != MADQueryValueKindNumber &&
						kind != MADQueryValueKindUnknown && kind != MADQueryValueKindNull) {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"ABS, CEILING and FLOOR require a numeric operand." reason: @"incompatible_types"];
						return nil;
					}
					NSString *argumentSQL = [self compileLocalExpression: arguments[0] context: context];
					if (argumentSQL == nil) return nil;
					if (kind == MADQueryValueKindNull) return @"NULL";
					if (expression.scalarFunction == MADQLScalarFunctionAbs) {
						if (kind == MADQueryValueKindInteger) return [NSString stringWithFormat: @"mad_int_abs(%@)", argumentSQL];
						if (kind == MADQueryValueKindNumber) return [NSString stringWithFormat: @"mad_decimal_abs(%@)", argumentSQL];
						return [NSString stringWithFormat: @"mad_abs_dynamic(%@)", argumentSQL];
					}
					BOOL ceiling = expression.scalarFunction == MADQLScalarFunctionCeiling;
					if (kind == MADQueryValueKindInteger) return [NSString stringWithFormat: @"(%@)", argumentSQL];
					if (kind == MADQueryValueKindNumber) {
						return [NSString stringWithFormat: ceiling ? @"mad_decimal_ceiling(%@)" : @"mad_decimal_floor(%@)",
								argumentSQL];
					}
					return [NSString stringWithFormat: ceiling ? @"mad_ceiling_dynamic(%@)" : @"mad_floor_dynamic(%@)",
							argumentSQL];
				}
				case MADQLScalarFunctionRound: {
					if (arguments.count < 1 || arguments.count > 2) {
						[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
								 detail: @"ROUND has the wrong arity." reason: nil];
						return nil;
					}
					MADQueryValueKind kind = [self inferKindForExpression: arguments[0] scale: NULL context: context];
					if (kind != MADQueryValueKindInteger && kind != MADQueryValueKindNumber &&
						kind != MADQueryValueKindUnknown && kind != MADQueryValueKindNull) {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"ROUND requires a numeric operand." reason: @"incompatible_types"];
						return nil;
					}
					if (arguments.count == 2) {
						MADQueryValueKind digitsKind = [self inferKindForExpression: arguments[1] scale: NULL context: context];
						if (digitsKind != MADQueryValueKindInteger && digitsKind != MADQueryValueKindUnknown &&
							digitsKind != MADQueryValueKindNull) {
							[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
									 detail: @"The ROUND digit count must be an integer." reason: @"incompatible_types"];
							return nil;
						}
					}
					NSString *valueSQL = [self compileLocalExpression: arguments[0] context: context];
					if (valueSQL == nil) return nil;
					NSString *digitsSQL = nil;
					if (arguments.count == 2) {
						digitsSQL = [self compileLocalExpression: arguments[1] context: context];
						if (digitsSQL == nil) return nil;
					}
					NSString *function = @"mad_round_dynamic";
					if (kind == MADQueryValueKindInteger) function = @"mad_int_round";
					else if (kind == MADQueryValueKindNumber) function = @"mad_decimal_round";
					return digitsSQL != nil
						? [NSString stringWithFormat: @"%@(%@, %@)", function, valueSQL, digitsSQL]
						: [NSString stringWithFormat: @"%@(%@)", function, valueSQL];
				}
				case MADQLScalarFunctionNullIf: {
					if (arguments.count != 2) {
						[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
								 detail: @"NULLIF has the wrong arity." reason: nil];
						return nil;
					}
					if (MADQLExpressionContainsOffsetAwareTimestamptz(arguments[0], context.boundStatement.statement ?: _statement) ||
						MADQLExpressionContainsOffsetAwareTimestamptz(arguments[1], context.boundStatement.statement ?: _statement)) {
						[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
								 detail: @"Comparing offset-aware TIMESTAMPTZ values by instant is not available in this build."
								 reason: @"temporal_offset_comparison"];
						return nil;
					}
					NSString *firstSQL = [self compileLocalExpression: arguments[0] context: context];
					if (firstSQL == nil) return nil;
					NSString *secondSQL = [self compileLocalExpression: arguments[1] context: context];
					if (secondSQL == nil) return nil;
					MADQueryValueKind firstKind = [self inferKindForExpression: arguments[0] scale: NULL context: context];
					MADQueryValueKind secondKind = [self inferKindForExpression: arguments[1] scale: NULL context: context];
					if (firstKind == MADQueryValueKindBinary || secondKind == MADQueryValueKindBinary) {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"Binary values cannot be compared in MADQL." reason: nil];
						return nil;
					}
					int mode = 3;
					BOOL firstNumeric = (firstKind == MADQueryValueKindInteger || firstKind == MADQueryValueKindNumber);
					BOOL secondNumeric = (secondKind == MADQueryValueKindInteger || secondKind == MADQueryValueKindNumber);
					if (firstNumeric && secondNumeric) mode = 0;
					else if (firstKind == MADQueryValueKindBoolean && secondKind == MADQueryValueKindBoolean) mode = 2;
					else if ((firstKind == MADQueryValueKindText || firstKind == MADQueryValueKindDate ||
							  firstKind == MADQueryValueKindTime || firstKind == MADQueryValueKindTimestamp) &&
							 (secondKind == MADQueryValueKindText || secondKind == MADQueryValueKindDate ||
							  secondKind == MADQueryValueKindTime || secondKind == MADQueryValueKindTimestamp)) mode = 1;
					else if (firstKind == MADQueryValueKindNull || firstKind == MADQueryValueKindUnknown ||
							 secondKind == MADQueryValueKindNull || secondKind == MADQueryValueKindUnknown) {
						if (firstNumeric || secondNumeric) mode = 0;
						else if (firstKind == MADQueryValueKindBoolean || secondKind == MADQueryValueKindBoolean) mode = 2;
						else if (firstKind == MADQueryValueKindText || secondKind == MADQueryValueKindText) mode = 1;
						else mode = 3;
					} else {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"The operands of NULLIF have incompatible types." reason: @"incompatible_types"];
						return nil;
					}
					return [NSString stringWithFormat: @"mad_nullif_value(%@, %@, %d)", firstSQL, secondSQL, mode];
				}
				case MADQLScalarFunctionUpper:
				case MADQLScalarFunctionLower:
				case MADQLScalarFunctionTrim:
				case MADQLScalarFunctionLength: {
					if (arguments.count != 1) {
						[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
								 detail: @"A text function has the wrong arity." reason: nil];
						return nil;
					}
					MADQueryValueKind kind = [self inferKindForExpression: arguments[0] scale: NULL context: context];
					if (kind != MADQueryValueKindText && kind != MADQueryValueKindUnknown &&
						kind != MADQueryValueKindNull) {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"The scalar function requires a text operand." reason: @"incompatible_types"];
						return nil;
					}
					NSString *argumentSQL = [self compileLocalExpression: arguments[0] context: context];
					if (argumentSQL == nil) return nil;
					NSString *function = @"mad_trim_space";
					switch (expression.scalarFunction) {
						case MADQLScalarFunctionUpper: function = @"mad_upper_ascii"; break;
						case MADQLScalarFunctionLower: function = @"mad_lower_ascii"; break;
						case MADQLScalarFunctionTrim: function = @"mad_trim_space"; break;
						case MADQLScalarFunctionLength: function = @"mad_length_scalars"; break;
						default: break;
					}
					return [NSString stringWithFormat: @"%@(%@)", function, argumentSQL];
				}
				case MADQLScalarFunctionSubstring: {
					if (arguments.count < 2 || arguments.count > 3) {
						[self context: context setErrorCode: MADQLErrorInternal diagnostic: @"E_INTERNAL"
								 detail: @"SUBSTRING has the wrong arity." reason: nil];
						return nil;
					}
					MADQueryValueKind textKind = [self inferKindForExpression: arguments[0] scale: NULL context: context];
					if (textKind != MADQueryValueKindText && textKind != MADQueryValueKindUnknown &&
						textKind != MADQueryValueKindNull) {
						[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
								 detail: @"SUBSTRING requires a text value." reason: @"incompatible_types"];
						return nil;
					}
					for (NSUInteger index = 1; index < arguments.count; index++) {
						MADQueryValueKind positionKind = [self inferKindForExpression: arguments[index]
																				 scale: NULL context: context];
						if (positionKind != MADQueryValueKindInteger && positionKind != MADQueryValueKindUnknown &&
							positionKind != MADQueryValueKindNull) {
							[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
									 detail: @"SUBSTRING positions must be integers." reason: @"incompatible_types"];
							return nil;
						}
					}
					NSMutableArray<NSString *> *sqlArguments = [NSMutableArray array];
					for (MADQLExpression *argument in arguments) {
						NSString *sql = [self compileLocalExpression: argument context: context];
						if (sql == nil) return nil;
						[sqlArguments addObject: sql];
					}
					return [NSString stringWithFormat: @"mad_substring_scalars(%@)",
							[sqlArguments componentsJoinedByString: @", "]];
				}
				case MADQLScalarFunctionNone:
					break;
			}
			[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
					 detail: @"The scalar function is not supported." reason: nil];
			return nil;
		}
		case MADQLExpressionKindCast: {
			int16_t sourceScale = 0;
			MADQueryValueKind sourceKind = [self inferKindForExpression: expression.operand
																  scale: &sourceScale context: context depth: 0];
			if (sourceKind == MADQueryValueKindBinary) {
				[self context: context setErrorCode: MADQLErrorType diagnostic: @"E_TYPE"
						 detail: @"Binary values cannot be cast in MADQL." reason: @"unsupported_cast"];
				return nil;
			}
			NSString *operandSQL = [self compileLocalExpression: expression.operand context: context];
			if (operandSQL == nil) return nil;
			int target = (int)expression.castTypeKind;
			int source = sourceKind == MADQueryValueKindNull ? (int)MADQueryValueKindNull :
						 (sourceKind == MADQueryValueKindUnknown ? (int)MADQueryValueKindUnknown : (int)sourceKind);
			return [NSString stringWithFormat: @"mad_cast_value(%@, %d, %d, %lu, %lu, %d)",
					operandSQL, target, source,
					(unsigned long)expression.castPrecision, (unsigned long)expression.castScale,
					(int)sourceScale];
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
		case MADQLExpressionKindParameter: {
			if ([context.phase isEqualToString: @"plan"] || _redactParameterValues) {
				if (context.nativeParameterBinding && context.database != nil) {
					context.sourceParameterIndex += 1;
					return [context.database sqlParameterPlaceholderForIndex: context.sourceParameterIndex];
				}
				return @"?";
			}
			MADQLResolvedParameter *parameter = [self resolvedParameterNamed: expression.parameterName];
			if (parameter == nil) {
				[self context: context setErrorCode: MADQLErrorReference diagnostic: @"E_REFERENCE"
						 detail: [NSString stringWithFormat: @"The parameter ':%@' is not declared or bound.",
								  expression.parameterName ?: @""]
						 reason: @"unknown_parameter"];
				return nil;
			}
			if (context.nativeParameterBinding && context.database != nil) {
				MADDatabaseParameter *bound = [self databaseParameterForResolvedParameter: parameter];
				if (bound != nil) {
					if (context.sourceBindings == nil) context.sourceBindings = [NSMutableArray array];
					[context.sourceBindings addObject: bound];
					context.sourceParameterIndex += 1;
					return [context.database sqlParameterPlaceholderForIndex: context.sourceParameterIndex];
				}
			}
			NSError *literalError = nil;
			NSString *literal = [self sourceSQLLiteralForParameter: parameter context: context error: &literalError];
			if (literal == nil && literalError != nil) context.error = literalError;
			return literal;
		}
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
		case MADQLExpressionKindFunction:
		case MADQLExpressionKindCast:
			[self context: context setErrorCode: MADQLErrorUnsupported diagnostic: @"E_UNSUPPORTED"
					 detail: @"This expression is evaluated locally rather than pushed to the source."
					 reason: @"local_evaluation_required"];
			return nil;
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
		[keys addObject: [MADQLBoundOrderKey madql_boundOrderKeyFromQueryOrderKey: sourceKey]];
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
	NSMutableArray<NSString *> *terms = [NSMutableArray arrayWithCapacity: keys.count];
	for (MADQLBoundOrderKey *key in keys) {
		MADQLSourceOrderStrategy strategy = MADQLSourceOrderStrategyForDriverToken(driverToken, key.direction, key.nullsPlacement);
		if (strategy == MADQLSourceOrderStrategyUnsupported) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										@"A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
										context.phase, descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
			}
			return nil;
		}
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
		if (isOutputKey && strategy == MADQLSourceOrderStrategyNativeClause) {
			expressionSQL = [context.database newSafeIdentifier:
							 [NSString stringWithFormat: @"o%lu", (unsigned long)outputIndex]];
		} else if (isOutputKey) {
			// MySQL and SQL Server cannot use a select alias inside a CASE
			// expression (and not inside an expression at all on SQL Server).
			// Source-local outputs are verified simple field references, so
			// order by the underlying dialect-quoted source field instead.
			MADQLBoundOutput *output = outputIndex < node.outputs.count ? node.outputs[outputIndex] : nil;
			MADQLBoundInput *input = output.sourceAlias.length > 0
				? MADQLLookupName(context.inputsByAlias, output.sourceAlias, NULL) : nil;
			NSString *sqlAlias = input != nil ? context.sqlAliasByInputAlias[input.alias] : nil;
			if (output == nil || !output.isSimpleField || output.sourceField.length == 0 || sqlAlias.length == 0) {
				if (error) {
					*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											@"A source-local order by an output alias is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
											context.phase, descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
				}
				return nil;
			}
			expressionSQL = [NSString stringWithFormat: @"%@.%@",
							 [context.database newSafeIdentifier: sqlAlias],
							 [context.database newSafeFieldIdentifier: output.sourceField]];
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
		NSString *term = MADQLSourceOrderTermsForKey(expressionSQL, driverToken, key.direction, key.nullsPlacement);
		if (term == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										@"A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL.",
										context.phase, descriptor.logicalName, node.nodeID, @"null_ordering_unavailable");
			}
			return nil;
		}
		[terms addObject: term];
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

static NSString *MADQLColumnSQLDefinition(MADQueryColumn *column) {
	switch (column.kind) {
		case MADQueryValueKindInteger:
		case MADQueryValueKindBoolean:
			return @"INTEGER";
		case MADQueryValueKindBinary:
			return @"BLOB";
		case MADQueryValueKindNumber:
			return @"TEXT COLLATE mad_decimal";
		default:
			return @"TEXT";
	}
}

- (BOOL)executeCreateTableSQL:(NSString *)sql error:(NSError * _Nullable __autoreleasing * _Nullable)error {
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

- (BOOL)createLocalTable:(NSString *)tableName
				 columns:(NSArray<MADQueryColumn *> *)columns
				   error:(NSError **)error {
	NSMutableArray<NSString *> *definitions = [NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[definitions addObject: [NSString stringWithFormat: @"%@ %@",
								 MADQLSQLiteIdentifier(column.key),
								 MADQLColumnSQLDefinition(column)]];
	}
	if (definitions.count == 0) {
		[definitions addObject: [NSString stringWithFormat: @"%@ INTEGER",
								 MADQLSQLiteIdentifier(MADQLDummyRowColumn)]];
	}
	NSString *sql = [NSString stringWithFormat: @"CREATE TABLE %@ (%@);",
					 MADQLSQLiteIdentifier(tableName), [definitions componentsJoinedByString: @", "]];
	return [self executeCreateTableSQL: sql error: error];
}

- (BOOL)createResultTable:(NSString *)tableName
				  columns:(NSArray<MADQueryColumn *> *)columns
				rowColumn:(NSString * _Nullable __autoreleasing * _Nullable)outRowColumn
					error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSString *rowColumn = MADQLDummyRowColumn;
	NSUInteger suffix = 0;
	for (;;) {
		BOOL conflict = NO;
		for (MADQueryColumn *column in columns) {
			if (MADQLASCIIFoldEqual(column.key, rowColumn)) {
				conflict = YES;
				break;
			}
		}
		if (!conflict) break;
		suffix++;
		rowColumn = [NSString stringWithFormat: @"%@_%lu", MADQLDummyRowColumn, (unsigned long)suffix];
	}
	NSMutableArray<NSString *> *definitions = [NSMutableArray arrayWithCapacity: columns.count + 1];
	[definitions addObject: [NSString stringWithFormat: @"%@ INTEGER PRIMARY KEY",
							 MADQLSQLiteIdentifier(rowColumn)]];
	for (MADQueryColumn *column in columns) {
		[definitions addObject: [NSString stringWithFormat: @"%@ %@",
								 MADQLSQLiteIdentifier(column.key),
								 MADQLColumnSQLDefinition(column)]];
	}
	NSString *sql = [NSString stringWithFormat: @"CREATE TABLE %@ (%@);",
					 MADQLSQLiteIdentifier(tableName), [definitions componentsJoinedByString: @", "]];
	if (![self executeCreateTableSQL: sql error: error]) return NO;
	if (outRowColumn != NULL) *outRowColumn = rowColumn;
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
		NSString *bindFailure = nil;
		if (![self bindRowValues: row columns: columns statement: statement failure: &bindFailure]) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
										[NSString stringWithFormat: @"Could not store a local row: %@.",
										 bindFailure ?: @"a value could not be bound"],
										@"execute", nil, nil, @"storage_failure");
			}
			success = NO;
			break;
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
		sqlite3_clear_bindings(statement);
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
	if (![self checkWorkspaceBudgetForNode: node error: error]) return NO;
	if (![self insertRows: rows intoTable: tableName columns: columns error: error]) return NO;
	if (![self checkWorkspaceBudgetForNode: node error: error]) return NO;
	_localTableByNodeID[node.nodeID] = tableName;
	return YES;
}

- (void)registerResolvedColumns:(NSArray<MADQueryColumn *> *)columns forNode:(MADQLBoundNode *)node {
	// Runtime-resolved column metadata belongs to this execution only.  The
	// bound statement and its nodes/outputs are immutable and may be shared by
	// independent concurrent executors, so this state is never written back.
	_resolvedColumnsByNodeID[node.nodeID] = [columns copy];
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
						  failure:(NSString * _Nullable __autoreleasing *)outFailure {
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
	if ([lower rangeOfString: @"madql argument:"].location != NSNotFound) {
		return MADQLMakeError(MADQLErrorType, @"E_TYPE",
							  [NSString stringWithFormat: @"The local query for '%@' failed: %@", node.name, message ?: @""],
							  @"execute", nil, node.nodeID, @"invalid_argument");
	}
	if ([lower rangeOfString: @"madql cast:"].location != NSNotFound) {
		return MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
							  [NSString stringWithFormat: @"The local query for '%@' failed: %@", node.name, message ?: @""],
							  @"execute", nil, node.nodeID, @"invalid_conversion");
	}
	if ([lower rangeOfString: @"madql numeric:"].location != NSNotFound) {
		return MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
							  [NSString stringWithFormat: @"The local query for '%@' failed: %@", node.name, message ?: @""],
							  @"execute", nil, node.nodeID, @"numeric_loss");
	}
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
						   bindings:(NSArray<MADQLResolvedParameter *> *)bindings
					resolvedColumns:(NSArray<MADQueryColumn *> * _Nullable __autoreleasing * _Nullable)outColumns
							  error:(NSError * _Nullable __autoreleasing *)error {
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
	if (![self bindLocalParameters: bindings toStatement: statement node: node error: error]) {
		sqlite3_finalize(statement);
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
				_nodeValueBytes += MADQLApproximateBytesForValue(value);
				if (_maximumBytes > 0 && _nodeValueBytes > _maximumBytes) {
					localError = [self byteLimitErrorForNode: node sourceName: nil];
					break;
				}
			}
		}
		if (localError != nil) break;
		[rows addObject: values];
		if (_maximumRows > 0 && rows.count > _maximumRows) {
			localError = [self rowLimitErrorForNode: node sourceName: nil rows: rows.count];
			break;
		}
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
					_nodeValueBytes += MADQLApproximateBytesForValue(value);
					if (_maximumBytes > 0 && _nodeValueBytes > _maximumBytes) {
						if (error) *error = [self byteLimitErrorForNode: node sourceName: nil];
						return nil;
					}
				} else {
					[values addObject: raw];
				}
			}
			[normalizedRows addObject: values];
		}
		rows = normalizedRows;
	}
	if (outColumns != NULL) *outColumns = finalColumns;
	return rows;
}

- (BOOL)executeLocalNode:(MADQLBoundNode *)node error:(NSError * _Nullable __autoreleasing *)error {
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
	BOOL allKindsKnown = YES;
	for (MADQueryColumn *column in columns) {
		if (column.kind == MADQueryValueKindUnknown || column.kind == MADQueryValueKindNull) {
			allKindsKnown = NO;
			break;
		}
	}
	if (allKindsKnown) {
		return [self executeLocalNodeStreaming: node sql: sql columns: columns
									  bindings: context.localBindings ?: @[] error: error];
	}
	NSArray<MADQueryColumn *> *resolvedColumns = columns;
	NSArray<NSArray *> *rows = [self runLocalSQL: sql node: node columns: columns
										bindings: context.localBindings ?: @[]
							   resolvedColumns: &resolvedColumns error: error];
	if (rows == nil) return NO;
	if (![self materializeRows: rows forNode: node columns: resolvedColumns error: error]) return NO;
	[self registerResolvedColumns: resolvedColumns forNode: node];
	BOOL isRoot = node.isRoot || (self.boundStatement.rootNodeID != nil && [node.nodeID isEqualToString: self.boundStatement.rootNodeID]);
	if (isRoot) _rootRows = rows;
	[self appendTraceRecordForNode: node
						sourceName: nil
						 sourceSQL: nil
					   sourceReads: 0
				  rowsMaterialized: rows.count];
	return YES;
}

- (BOOL)executeLocalNodeStreaming:(MADQLBoundNode *)node
							   sql:(NSString *)sql
						   columns:(NSArray<MADQueryColumn *> *)columns
						  bindings:(NSArray<MADQLResolvedParameter *> *)bindings
							 error:(NSError * _Nullable __autoreleasing *)error {
	BOOL isRoot = node.isRoot || (self.boundStatement.rootNodeID != nil && [node.nodeID isEqualToString: self.boundStatement.rootNodeID]);
	NSArray<NSNumber *> *publicIndexes = nil;
	BOOL rootIdentity = YES;
	NSArray<MADQueryColumn *> *storeColumns = columns;
	NSString *tableName = [self nextLocalTableName];
	NSString *rowColumn = nil;
	sqlite3_stmt *insert = NULL;
	if (isRoot) {
		publicIndexes = [self publicOutputIndexesForNode: node allColumns: columns];
		NSMutableArray<MADQueryColumn *> *publicColumns = [NSMutableArray arrayWithCapacity: publicIndexes.count];
		for (NSNumber *index in publicIndexes) [publicColumns addObject: columns[index.unsignedIntegerValue]];
		storeColumns = [publicColumns copy];
		rootIdentity = MADQLIndexesAreIdentity(publicIndexes, columns.count);
		if (![self createResultTable: tableName columns: storeColumns rowColumn: &rowColumn error: error]) return NO;
	} else {
		if (![self createLocalTable: tableName columns: columns error: error]) return NO;
	}
	if (![self checkWorkspaceBudgetForNode: node error: error]) return NO;
	if (![self prepareInsertStatementForTable: tableName columns: storeColumns statement: &insert error: error]) return NO;
	if (sqlite3_exec(_sqlite, "BEGIN;", NULL, NULL, NULL) != SQLITE_OK) {
		sqlite3_finalize(insert);
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"Could not start the local insert.", @"execute",
									node.sourceName, node.nodeID, nil);
		}
		return NO;
	}
	sqlite3_stmt *select = NULL;
	int prepareResult = sqlite3_prepare_v2(_sqlite, sql.UTF8String, -1, &select, NULL);
	if (prepareResult != SQLITE_OK) {
		if (select != NULL) sqlite3_finalize(select);
		if (insert != NULL) {
			sqlite3_finalize(insert);
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
		}
		if (MADQLSQLiteResultIsInterrupt(prepareResult) && [self operationWasCancelled]) {
			if (error) *error = [self cancellationError];
		} else {
			NSString *message = [NSString stringWithUTF8String: sqlite3_errmsg(_sqlite)] ?: @"";
			if (error) *error = [self localStepErrorForMessage: message node: node];
		}
		return NO;
	}
	int columnCount = sqlite3_column_count(select);
	if ((NSUInteger)columnCount != columns.count) {
		sqlite3_finalize(select);
		if (insert != NULL) {
			sqlite3_finalize(insert);
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
		}
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"The local query for '%@' returned %d columns for %lu outputs.",
									 node.name, columnCount, (unsigned long)columns.count],
									@"execute", nil, node.nodeID, nil);
		}
		return NO;
	}
	if (![self bindLocalParameters: bindings toStatement: select node: node error: error]) {
		sqlite3_finalize(select);
		if (insert != NULL) {
			sqlite3_finalize(insert);
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
		}
		return NO;
	}
	if (_testingLocalSQLWillStepBlock != nil) {
		void (^block)(void) = _testingLocalSQLWillStepBlock;
		_testingLocalSQLWillStepBlock = nil;
		block();
	}
	NSUInteger rowCount = 0;
	NSError *localError = nil;
	int stepResult = SQLITE_ROW;
	while ((stepResult = sqlite3_step(select)) == SQLITE_ROW) {
		if ([self operationWasCancelled]) {
			localError = [self cancellationError];
			break;
		}
		@autoreleasepool {
			NSMutableArray *values = [[NSMutableArray alloc] initWithCapacity: columns.count];
			for (NSUInteger c = 0; c < columns.count; c++) {
				MADQueryColumn *column = columns[c];
				NSString *rawFailure = nil;
				id raw = [self rawSQLiteValueFromStatement: select column: (int)c failure: &rawFailure];
				if (raw == nil) {
					localError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
												[NSString stringWithFormat: @"The output '%@' produced %@.",
												 column.key, rawFailure ?: @"an unrepresentable value"],
												@"execute", nil, node.nodeID, @"numeric_loss");
					break;
				}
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
				_nodeValueBytes += MADQLApproximateBytesForValue(value);
				if (_maximumBytes > 0 && _nodeValueBytes > _maximumBytes) {
					localError = [self byteLimitErrorForNode: node sourceName: nil];
					break;
				}
			}
			if (localError == nil) {
				rowCount++;
				if (_maximumRows > 0 && rowCount > _maximumRows) {
					localError = [self rowLimitErrorForNode: node sourceName: nil rows: rowCount];
				} else {
					NSArray *storeValues = values;
					if (isRoot && !rootIdentity) {
						NSMutableArray *publicValues = [[NSMutableArray alloc] initWithCapacity: publicIndexes.count];
						for (NSNumber *index in publicIndexes) {
							NSUInteger i = index.unsignedIntegerValue;
							[publicValues addObject: i < values.count ? values[i] : [NSNull null]];
						}
						storeValues = publicValues;
					}
					NSString *bindFailure = nil;
					if (![self bindRowValues: storeValues columns: storeColumns statement: insert failure: &bindFailure]) {
						localError = MADQLMakeError(MADQLErrorUnrepresentable, @"E_UNREPRESENTABLE",
													[NSString stringWithFormat: @"Could not store a local row: %@.",
													 bindFailure ?: @"a value could not be bound"],
													@"execute", nil, node.nodeID, @"storage_failure");
					} else {
						int insertResult = sqlite3_step(insert);
						if (insertResult != SQLITE_DONE) {
							if (MADQLSQLiteResultIsInterrupt(insertResult) && [self operationWasCancelled]) {
								localError = [self cancellationError];
							} else {
								localError = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
																	[NSString stringWithFormat: @"Could not store a local row: %s",
																	 sqlite3_errmsg(_sqlite)],
																	@"execute", nil, node.nodeID, nil);
							}
						} else {
							sqlite3_reset(insert);
							sqlite3_clear_bindings(insert);
							if (rowCount % 2048 == 0) {
								NSError *budgetError = nil;
								if (![self checkWorkspaceBudgetForNode: node error: &budgetError]) {
									localError = budgetError;
								}
							}
						}
					}
				}
			}
		}
		if (localError != nil) break;
	}
	if (localError == nil && stepResult != SQLITE_DONE) {
		if (MADQLSQLiteResultIsInterrupt(stepResult) && [self operationWasCancelled]) {
			localError = [self cancellationError];
		} else {
			NSString *message = [NSString stringWithUTF8String: sqlite3_errmsg(_sqlite)] ?: @"";
			localError = [self localStepErrorForMessage: message node: node];
		}
	}
	sqlite3_finalize(select);
	if (localError == nil && insert != NULL) {
		sqlite3_finalize(insert);
		insert = NULL;
		NSError *budgetError = nil;
		if (![self checkWorkspaceBudgetForNode: node error: &budgetError]) {
			localError = budgetError;
		} else {
			int commitResult = sqlite3_exec(_sqlite, "COMMIT;", NULL, NULL, NULL);
			if (commitResult != SQLITE_OK) {
				sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
				if (MADQLSQLiteResultIsInterrupt(commitResult) && [self operationWasCancelled]) {
					localError = [self cancellationError];
				} else {
					localError = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
												[NSString stringWithFormat: @"Could not commit the local rows: %s",
												 sqlite3_errmsg(_sqlite)],
												@"execute", nil, node.nodeID, nil);
				}
			} else {
				NSError *postError = nil;
				if (![self checkWorkspaceBudgetForNode: node error: &postError]) localError = postError;
			}
		}
	}
	if (localError != nil) {
		if (insert != NULL) {
			sqlite3_finalize(insert);
			sqlite3_exec(_sqlite, "ROLLBACK;", NULL, NULL, NULL);
		}
		if (error) *error = localError;
		return NO;
	}
	if (isRoot) {
		_rootTableName = tableName;
		_rootRowColumn = rowColumn;
		_rootTableColumns = storeColumns;
		_rootTableRowCount = rowCount;
		_rootRows = nil;
	} else {
		_localTableByNodeID[node.nodeID] = tableName;
	}
	[self registerResolvedColumns: columns forNode: node];
	[self appendTraceRecordForNode: node
						sourceName: nil
						 sourceSQL: nil
					   sourceReads: 0
				  rowsMaterialized: rowCount];
	return YES;
}

#pragma mark - Set operations

static BOOL MADQLResolveSetColumnType(MADQueryValueKind leftKind, int16_t leftScale,
									  MADQueryValueKind rightKind, int16_t rightScale,
									  MADQueryValueKind *outKind, int16_t *outScale) {
	BOOL leftNumeric = (leftKind == MADQueryValueKindInteger || leftKind == MADQueryValueKindNumber);
	BOOL rightNumeric = (rightKind == MADQueryValueKindInteger || rightKind == MADQueryValueKindNumber);
	if (leftNumeric && rightNumeric) {
		BOOL anyNumber = (leftKind == MADQueryValueKindNumber || rightKind == MADQueryValueKindNumber);
		if (!anyNumber) { *outKind = MADQueryValueKindInteger; *outScale = 0; return YES; }
		int16_t scale = MAX(leftKind == MADQueryValueKindNumber ? leftScale : (int16_t)0,
							rightKind == MADQueryValueKindNumber ? rightScale : (int16_t)0);
		*outKind = MADQueryValueKindNumber; *outScale = scale; return YES;
	}
	if (leftKind == MADQueryValueKindNull && rightKind == MADQueryValueKindNull) return NO;
	if (leftKind == MADQueryValueKindNull) { *outKind = rightKind; *outScale = rightScale; return YES; }
	if (rightKind == MADQueryValueKindNull) { *outKind = leftKind; *outScale = leftScale; return YES; }
	if (leftKind == MADQueryValueKindUnknown || rightKind == MADQueryValueKindUnknown) return NO;
	if (leftKind != rightKind) return NO;
	*outKind = leftKind;
	*outScale = leftKind == MADQueryValueKindNumber ? MAX(leftScale, rightScale) : 0;
	return YES;
}

static int MADQLCastTargetCodeForValueKind(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger: return (int)MADQLParameterTypeKindInteger;
		case MADQueryValueKindNumber: return (int)MADQLParameterTypeKindDecimal;
		case MADQueryValueKindText: return (int)MADQLParameterTypeKindText;
		case MADQueryValueKindBoolean: return (int)MADQLParameterTypeKindBoolean;
		case MADQueryValueKindDate: return (int)MADQLParameterTypeKindDate;
		case MADQueryValueKindTime: return (int)MADQLParameterTypeKindTime;
		case MADQueryValueKindTimestamp: return (int)MADQLParameterTypeKindTimestamp;
		default: return -1;
	}
}

- (NSString *)setOperationConversionSQLForColumn:(MADQueryColumn *)source
									  expression:(NSString *)expression
									  targetKind:(MADQueryValueKind)targetKind
									 targetScale:(int16_t)targetScale {
	if (source.kind == targetKind) {
		if (targetKind != MADQueryValueKindNumber || source.scale == targetScale) return expression;
	}
	if (source.kind == MADQueryValueKindNull) return @"NULL";
	if ((source.kind == MADQueryValueKindInteger || source.kind == MADQueryValueKindBoolean) &&
		source.kind == targetKind) {
		return expression;
	}
	if (targetKind == MADQueryValueKindTimestamp && source.kind == MADQueryValueKindTimestamp) {
		return expression;
	}
	int targetCode = MADQLCastTargetCodeForValueKind(targetKind);
	if (targetCode < 0) return expression;
	int sourceCode = (int)source.kind;
	NSInteger precision = targetKind == MADQueryValueKindNumber ? 38 : 0;
	NSInteger scale = targetKind == MADQueryValueKindNumber ? targetScale : 0;
	NSInteger sourceScale = source.kind == MADQueryValueKindNumber ? source.scale : 0;
	return [NSString stringWithFormat: @"mad_cast_value(%@, %d, %d, %ld, %ld, %ld)",
			expression, targetCode, sourceCode, (long)precision, (long)scale, (long)sourceScale];
}

- (NSString *)setOperationOperandSelectSQLForTable:(NSString *)table
										  columns:(NSArray<MADQueryColumn *> *)columns
									targetColumns:(NSArray<MADQueryColumn *> *)targetColumns {
	NSMutableArray<NSString *> *projections = [NSMutableArray arrayWithCapacity: columns.count];
	for (NSUInteger index = 0; index < columns.count && index < targetColumns.count; index++) {
		MADQueryColumn *source = columns[index];
		MADQueryColumn *target = targetColumns[index];
		NSString *expression = [NSString stringWithFormat: @"t.%@", MADQLSQLiteIdentifier(source.key)];
		NSString *converted = [self setOperationConversionSQLForColumn: source
															 expression: expression
															 targetKind: target.kind
															targetScale: target.scale];
		[projections addObject: [NSString stringWithFormat: @"%@ AS %@", converted,
								 MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)index])]];
	}
	return [NSString stringWithFormat: @"SELECT %@ FROM %@ AS t",
			[projections componentsJoinedByString: @", "], MADQLSQLiteIdentifier(table)];
}

- (nullable NSString *)setOperationOrderTermsForNode:(MADQLBoundNode *)node
											  columns:(NSArray<MADQueryColumn *> *)columns
												error:(NSError **)error {
	if (node.orderKeys.count == 0) return @"";
	NSMutableArray<NSString *> *terms = [NSMutableArray arrayWithCapacity: node.orderKeys.count];
	for (MADQLBoundOrderKey *key in node.orderKeys) {
		NSString *wanted = key.outputKey;
		if (wanted.length == 0 && key.sourceKey.name.componentCount == 1) {
			wanted = key.sourceKey.name.components.firstObject.text;
		}
		NSUInteger found = NSNotFound;
		for (NSUInteger index = 0; index < columns.count; index++) {
			if ([columns[index].key isEqualToString: wanted ?: @""] ||
				MADQLASCIIFoldEqual(columns[index].key, wanted ?: @"")) {
				found = index;
				break;
			}
		}
		if (found == NSNotFound) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorReference, @"E_REFERENCE",
										[NSString stringWithFormat: @"The output '%@' is not available for ordering.", wanted ?: @""],
										@"execute", nil, node.nodeID, nil);
			}
			return nil;
		}
		NSString *term = MADQLSQLiteIdentifier([NSString stringWithFormat: @"o%lu", (unsigned long)found]);
		if (columns[found].kind == MADQueryValueKindNumber) {
			term = [term stringByAppendingString: @" COLLATE mad_decimal"];
		}
		NSString *direction = key.direction == MADQLOrderDirectionDescending ? @"DESC" : @"ASC";
		NSString *nulls = key.nullsPlacement == MADQLNullsPlacementFirst ? @"NULLS FIRST" : @"NULLS LAST";
		[terms addObject: [NSString stringWithFormat: @"%@ %@ %@", term, direction, nulls]];
	}
	return [terms componentsJoinedByString: @", "];
}

- (nullable NSString *)setOperationSQLForNode:(MADQLBoundNode *)node
									  columns:(NSArray<MADQueryColumn *> *)columns
									 leftTable:(NSString *)leftTable
									leftColumns:(NSArray<MADQueryColumn *> *)leftColumns
								rightTable:(nullable NSString *)rightTable
							   rightColumns:(nullable NSArray<MADQueryColumn *> *)rightColumns
										error:(NSError **)error {
	NSString *leftSQL = [self setOperationOperandSelectSQLForTable: leftTable
														   columns: leftColumns
													 targetColumns: columns];
	NSString *core = nil;
	if (node.setOperation == MADQLSetOperationNone) {
		core = leftSQL;
	} else {
		if (rightTable.length == 0 || rightColumns == nil) {
			if (error) {
				*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
										@"A compound query operand has no materialized result.",
										@"execute", nil, node.nodeID, nil);
			}
			return nil;
		}
		NSString *rightSQL = [self setOperationOperandSelectSQLForTable: rightTable
																columns: rightColumns
														  targetColumns: columns];
		NSString *operatorText = @"UNION ALL";
		switch (node.setOperation) {
			case MADQLSetOperationUnionAll: operatorText = @"UNION ALL"; break;
			case MADQLSetOperationUnionDistinct: operatorText = @"UNION"; break;
			case MADQLSetOperationIntersect: operatorText = @"INTERSECT"; break;
			case MADQLSetOperationExcept: operatorText = @"EXCEPT"; break;
			case MADQLSetOperationNone: break;
		}
		core = [NSString stringWithFormat: @"%@\n%@\n%@", leftSQL, operatorText, rightSQL];
	}
	NSString *orderSQL = [self setOperationOrderTermsForNode: node columns: columns error: error];
	if (orderSQL == nil) return nil;
	NSMutableString *sql = [NSMutableString stringWithFormat: @"SELECT * FROM (\n%@\n)", core];
	if (orderSQL.length > 0) [sql appendFormat: @"\nORDER BY %@", orderSQL];
	[sql appendString: @";"];
	return [sql copy];
}

- (BOOL)executeSetOperationNode:(MADQLBoundNode *)node error:(NSError **)error {
	NSString *leftID = node.setLeftNodeID;
	NSString *leftTable = leftID.length > 0 ? _localTableByNodeID[leftID] : nil;
	NSArray<MADQueryColumn *> *leftColumns = leftID.length > 0 ? _resolvedColumnsByNodeID[leftID] : nil;
	if (leftTable.length == 0 || leftColumns == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"A set-operation operand has no materialized result.",
									@"execute", nil, node.nodeID, nil);
		}
		return NO;
	}
	NSString *rightID = node.setRightNodeID;
	NSString *rightTable = rightID.length > 0 ? _localTableByNodeID[rightID] : nil;
	NSArray<MADQueryColumn *> *rightColumns = rightID.length > 0 ? _resolvedColumnsByNodeID[rightID] : nil;
	if (node.setOperation != MADQLSetOperationNone &&
		(rightTable.length == 0 || rightColumns == nil)) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"A set-operation right operand has no materialized result.",
									@"execute", nil, node.nodeID, nil);
		}
		return NO;
	}
	if (node.outputs.count != leftColumns.count) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									[NSString stringWithFormat: @"The set operation for '%@' expects %lu columns but its left operand produced %lu.",
									 node.name, (unsigned long)node.outputs.count, (unsigned long)leftColumns.count],
									@"execute", nil, node.nodeID, nil);
		}
		return NO;
	}
	if (node.setOperation != MADQLSetOperationNone && rightColumns.count != leftColumns.count) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorType, @"E_TYPE",
									[NSString stringWithFormat: @"The operands of a compound query must return the same number of columns (left has %lu, right has %lu).",
									 (unsigned long)leftColumns.count, (unsigned long)rightColumns.count],
									@"execute", nil, node.nodeID, @"incompatible_column_count");
		}
		return NO;
	}
	// Compound output typing is resolved per execution from the materialized
	// operand columns; the bound output's bind-time kind/scale is only an input
	// to that resolution and is never overwritten with runtime metadata.
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray arrayWithCapacity: node.outputs.count];
	for (NSUInteger index = 0; index < node.outputs.count; index++) {
		MADQLBoundOutput *output = node.outputs[index];
		MADQueryValueKind kind = output.kind;
		int16_t scale = output.scale;
		if (node.setOperation == MADQLSetOperationNone) {
			MADQueryColumn *source = leftColumns[index];
			kind = source.kind;
			scale = source.scale;
		} else {
			MADQueryValueKind runtimeKind = MADQueryValueKindUnknown;
			int16_t runtimeScale = 0;
			BOOL runtimeOK = MADQLResolveSetColumnType(leftColumns[index].kind, leftColumns[index].scale,
													   rightColumns[index].kind, rightColumns[index].scale,
													   &runtimeKind, &runtimeScale);
			if (!runtimeOK) {
				if (error) {
					BOOL bothNull = leftColumns[index].kind == MADQueryValueKindNull &&
									rightColumns[index].kind == MADQueryValueKindNull;
					*error = MADQLMakeError(MADQLErrorType, @"E_TYPE",
											bothNull
												? [NSString stringWithFormat: @"Compound query output '%@' has only NULL branches; use CAST or a typed operand.", output.key]
												: [NSString stringWithFormat: @"Compound query output '%@' has incompatible operand types (%@ and %@).",
												   output.key, MADQueryValueTypeName(leftColumns[index].kind),
												   MADQueryValueTypeName(rightColumns[index].kind)],
											@"execute", nil, node.nodeID,
											bothNull ? @"untyped_null" : @"incompatible_types");
				}
				return NO;
			}
			if (kind == MADQueryValueKindUnknown || kind == MADQueryValueKindNull) {
				kind = runtimeKind;
				scale = runtimeScale;
			}
		}
		[columns addObject: [[MADQueryColumn alloc] initWithKey: output.key
														   name: output.name.length > 0 ? output.name : output.key
														   kind: kind
														  scale: scale]];
	}
	NSString *sql = [self setOperationSQLForNode: node
										  columns: columns
										leftTable: leftTable
									leftColumns: leftColumns
									 rightTable: rightTable
								   rightColumns: rightColumns
										  error: error];
	if (sql == nil) return NO;
	return [self executeLocalNodeStreaming: node
									   sql: sql
								   columns: columns
								  bindings: @[]
									 error: error];
}

#pragma mark - Root result and paging

- (MADQueryResult *)buildRootResultForNode:(MADQLBoundNode *)root error:(NSError * _Nullable __autoreleasing *)error {
	if (_resolvedColumnsByNodeID[root.nodeID] == nil) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The root node produced no typed result.", @"execute", nil, root.nodeID, nil);
		}
		return nil;
	}
	if (_rootTableName.length > 0 && _rootTableColumns != nil) {
		if (_rootTableRowCount == 0) {
			return [self emptyResultForColumns: _rootTableColumns];
		}
		return [self pageWorkspaceTable: _rootTableName
							  rowColumn: _rootRowColumn
								columns: _rootTableColumns
							   rowCount: _rootTableRowCount
								  error: error];
	}
	NSArray<MADQueryColumn *> *allColumns = _resolvedColumnsByNodeID[root.nodeID];
	NSArray<NSArray *> *allRows = _rootRows ?: @[];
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

- (NSArray<NSNumber *> *)selectedResultIndexesForColumns:(NSArray<MADQueryColumn *> *)columns {
	NSMutableArray<NSNumber *> *selectedIndexes = [NSMutableArray arrayWithCapacity: columns.count];
	if (_options.selectedColumnKeys.count > 0) {
		for (NSString *key in _options.selectedColumnKeys) {
			for (NSUInteger i = 0; i < columns.count; i++) {
				if ([columns[i].key isEqualToString: key]) {
					[selectedIndexes addObject: @(i)];
					break;
				}
			}
		}
	} else {
		for (NSUInteger i = 0; i < columns.count; i++) [selectedIndexes addObject: @(i)];
	}
	return selectedIndexes;
}

- (NSArray<MADQueryColumn *> *)selectedResultColumnsFromColumns:(NSArray<MADQueryColumn *> *)columns
													   indexes:(NSArray<NSNumber *> *)selectedIndexes {
	NSMutableArray<MADQueryColumn *> *selectedColumns = [NSMutableArray arrayWithCapacity: selectedIndexes.count];
	for (NSNumber *number in selectedIndexes) [selectedColumns addObject: columns[number.unsignedIntegerValue]];
	return [selectedColumns copy];
}

- (MADQueryResult *)emptyResultForColumns:(NSArray<MADQueryColumn *> *)columns {
	NSArray<NSNumber *> *selectedIndexes = [self selectedResultIndexesForColumns: columns];
	NSArray<MADQueryColumn *> *selectedColumns = [self selectedResultColumnsFromColumns: columns
																				 indexes: selectedIndexes];
	return [[MADQueryResult alloc] initWithColumns: selectedColumns rows: @[] rowCount: 0 truncated: NO];
}

- (MADQLWorkspaceRowSource * _Nullable)detachWorkspaceRowSourceForTable:(NSString *)tableName
															  rowColumn:(NSString *)rowColumn
																columns:(NSArray<MADQueryColumn *> *)columns
															   rowCount:(NSUInteger)rowCount
																  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_sqlite == NULL || tableName.length == 0) {
		if (error) {
			*error = MADQLMakeError(MADQLErrorInternal, @"E_INTERNAL",
									@"The result workspace is not available.", @"execute", nil, nil, nil);
		}
		return nil;
	}
	if (_localInterruptMonitor != nil) {
		[_localInterruptMonitor stop];
		_localInterruptMonitor = nil;
	}
	sqlite3_stmt *statement = sqlite3_next_stmt(_sqlite, NULL);
	while (statement != NULL) {
		sqlite3_finalize(statement);
		statement = sqlite3_next_stmt(_sqlite, NULL);
	}
	sqlite3 *handle = _sqlite;
	_sqlite = NULL;
	NSString *databasePath = _temporaryDatabasePath;
	_temporaryDatabasePath = nil;
	NSString *directoryPath = _temporaryDirectory;
	_temporaryDirectory = nil;
	return [[MADQLWorkspaceRowSource alloc] initWithHandle: handle
											 databasePath: databasePath
											directoryPath: directoryPath
												tableName: tableName
												rowColumn: rowColumn
												  columns: columns
												 rowCount: rowCount];
}

- (MADQueryResult *)pageWorkspaceTable:(NSString *)tableName
							 rowColumn:(NSString *)rowColumn
							   columns:(NSArray<MADQueryColumn *> *)columns
							  rowCount:(NSUInteger)total
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSArray<NSNumber *> *selectedIndexes = [self selectedResultIndexesForColumns: columns];
	NSArray<MADQueryColumn *> *selectedColumns = [self selectedResultColumnsFromColumns: columns
																				 indexes: selectedIndexes];
	NSUInteger offset = _options.pageOffset;
	NSUInteger limit = _options.pageLimit;
	if (offset > total) offset = total;
	NSUInteger end = total;
	if (limit > 0) end = offset + MIN(limit, total - offset);
	BOOL identity = MADQLIndexesAreIdentity(selectedIndexes, columns.count);
	MADQLWorkspaceRowSource *source = [self detachWorkspaceRowSourceForTable: tableName
																  rowColumn: rowColumn
																	columns: columns
																   rowCount: total
																	  error: error];
	if (source == nil) return nil;
	if (identity && offset == 0 && end == total) {
		return [[MADQueryResult alloc] initWithColumns: selectedColumns
											  rowCount: total
											 rowSource: source
											 truncated: NO];
	}
	MADQueryResult *base = [[MADQueryResult alloc] initWithColumns: columns
														  rowCount: total
														 rowSource: source
														 truncated: NO];
	MADQLProjectedRowSource *projection = [[MADQLProjectedRowSource alloc] init];
	projection.source = base;
	projection.indexes = selectedIndexes;
	projection.offset = offset;
	projection.count = end - offset;
	return [[MADQueryResult alloc] initWithColumns: selectedColumns
										  rowCount: total
										 rowSource: projection
										 truncated: (offset > 0 || end < total)];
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
	if (limit > 0) end = offset + MIN(limit, total - offset);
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
