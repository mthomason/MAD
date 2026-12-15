//
//  MADDataType.m
//  MAD
//
//  Created by Michael Thomason on 3/31/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/NSData+Comparison.h>
#import <MADFoundation/NSString+Comparison.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSLocale.h>
#import <stdlib.h>
#include <string.h>

BOOL MADNumberIsBoolean(NSNumber *number) {
	if (![number isKindOfClass: [NSNumber class]]) return NO;
	const char *type = number.objCType;
	if (type == NULL) return NO;
	if (strcmp(type, "c") == 0 || strcmp(type, "C") == 0 || strcmp(type, "B") == 0) {
		return YES;
	}
	if (strcmp(type, @encode(BOOL)) == 0) {
		NSString *className = NSStringFromClass([number class]);
		return [className isEqualToString: @"NSBoolNumber"] ||
			   [className isEqualToString: @"__NSCFBoolean"] ||
			   [className isEqualToString: @"GSBoolNumber"];
	}
	return NO;
}

//  The comparison selector for a sort or group level.  The cache's sort
//  descriptors carry it and the in-memory tables sort by it; the report
//  formatter compares group keys directly from the level's MADDataType
//  (MADReportFormatter +compareValue:withValue:forDataType:), which must agree
//  with the collation the cache's ORDER BY picks
//  (+[MADDatabaseSqlite3 sortDescriptionForColumnType:ascending:]).  A string
//  level compares through the defined order (NSString+Comparison.h), the one
//  comparison the three sites share.

#if ! __has_feature(objc_arc)
#error MADDataType.m requires ARC
#endif

static BOOL MADDecimalIsSpace(unsigned char c) {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

static NSRange MADDecimalTrimmedUTF8(const char *bytes) {
	size_t len = strlen(bytes);
	size_t start = 0, end = len;
	while (start < end && MADDecimalIsSpace((unsigned char)bytes[start])) start++;
	while (end > start && MADDecimalIsSpace((unsigned char)bytes[end - 1])) end--;
	return NSMakeRange(start, end - start);
}

BOOL MADDecimalStringIsNonFinite(NSString *text) {
	if (text.length == 0) return NO;
	const char *bytes = text.UTF8String;
	if (bytes == NULL) return NO;
	NSRange range = MADDecimalTrimmedUTF8(bytes);
	size_t len = range.length;
	if (len == 0) return NO;
	char buffer[16];
	if (len >= sizeof(buffer)) return NO;
	for (size_t i = 0; i < len; i++) {
		char c = bytes[range.location + i];
		if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
		buffer[i] = c;
	}
	buffer[len] = '\0';
	const char *value = buffer;
	if (value[0] == '+' || value[0] == '-') value++;
	return strcmp(value, "nan") == 0 || strcmp(value, "inf") == 0 ||
		strcmp(value, "infinity") == 0;
}

NSString *MADDecimalCanonicalString(NSString *text) {
	if (text.length == 0) return nil;
	const char *raw = text.UTF8String;
	if (raw == NULL) return nil;
	NSRange range = MADDecimalTrimmedUTF8(raw);
	if (range.length == 0) return nil;
	const char *bytes = raw + range.location;
	size_t length = range.length;
	size_t i = 0;
	BOOL negative = NO;
	if (bytes[i] == '+' || bytes[i] == '-') {
		negative = bytes[i] == '-';
		i++;
	}
	if (i >= length) return nil;
	if ((bytes[i] >= 'A' && bytes[i] <= 'Z') || (bytes[i] >= 'a' && bytes[i] <= 'z')) return nil;
	size_t intStart = i;
	while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
	size_t intLen = i - intStart;
	size_t fracStart = i;
	size_t fracLen = 0;
	if (i < length && bytes[i] == '.') {
		i++;
		fracStart = i;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
		fracLen = i - fracStart;
	}
	if (intLen == 0 && fracLen == 0) return nil;
	long long exponent = 0;
	if (i < length && (bytes[i] == 'e' || bytes[i] == 'E')) {
		i++;
		BOOL expNegative = NO;
		if (i < length && (bytes[i] == '+' || bytes[i] == '-')) {
			expNegative = bytes[i] == '-';
			i++;
		}
		if (i >= length || bytes[i] < '0' || bytes[i] > '9') return nil;
		long long magnitude = 0;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') {
			if (magnitude <= 100000) magnitude = magnitude * 10 + (bytes[i] - '0');
			i++;
		}
		if (magnitude > 100000) return nil;
		exponent = expNegative ? -magnitude : magnitude;
	}
	if (i != length) return nil;

	size_t totalDigits = intLen + fracLen;
	char *digits = (char *)malloc(totalDigits + 1);
	if (digits == NULL) return nil;
	if (intLen > 0) memcpy(digits, bytes + intStart, intLen);
	if (fracLen > 0) memcpy(digits + intLen, bytes + fracStart, fracLen);
	digits[totalDigits] = '\0';

	long long point = (long long)intLen + exponent;
	size_t lead = 0;
	while (lead < totalDigits && digits[lead] == '0') lead++;
	if (lead == totalDigits) {
		free(digits);
		return @"0";
	}
	long long normalizedPoint = point - (long long)lead;
	size_t end = totalDigits;
	while (end > lead + 1 && digits[end - 1] == '0') end--;
	size_t sigLen = end - lead;
	if (sigLen == 0 || sigLen > 38) {
		free(digits);
		return nil;
	}
	long long integerDigits = normalizedPoint > 0 ? normalizedPoint : 0;
	long long fractionDigits = 0;
	if (normalizedPoint < 0) fractionDigits = sigLen - normalizedPoint;
	else if (normalizedPoint < (long long)sigLen) fractionDigits = (long long)sigLen - normalizedPoint;
	if (integerDigits > 38 || fractionDigits > 38) {
		free(digits);
		return nil;
	}
	size_t outLen = (negative ? 1 : 0) + (integerDigits > 0 ? (size_t)integerDigits : 1) +
		(fractionDigits > 0 ? (size_t)fractionDigits + 1 : 0) + 1;
	char *out = (char *)malloc(outLen);
	if (out == NULL) {
		free(digits);
		return nil;
	}
	size_t pos = 0;
	if (negative) out[pos++] = '-';
	if (normalizedPoint <= 0) {
		out[pos++] = '0';
		if (fractionDigits > 0) {
			out[pos++] = '.';
			for (long long z = 0; z < -normalizedPoint; z++) out[pos++] = '0';
			memcpy(out + pos, digits + lead, sigLen);
			pos += sigLen;
		}
	} else if (normalizedPoint >= (long long)sigLen) {
		memcpy(out + pos, digits + lead, sigLen);
		pos += sigLen;
		for (long long z = 0; z < normalizedPoint - (long long)sigLen; z++) out[pos++] = '0';
	} else {
		size_t intPart = (size_t)normalizedPoint;
		memcpy(out + pos, digits + lead, intPart);
		pos += intPart;
		size_t fracPart = sigLen - intPart;
		if (fracPart > 0) {
			out[pos++] = '.';
			memcpy(out + pos, digits + lead + intPart, fracPart);
			pos += fracPart;
		}
	}
	out[pos] = '\0';
	free(digits);
	NSString *result = [[NSString alloc] initWithBytes:out length:pos encoding:NSUTF8StringEncoding];
	free(out);
	return result;
}

static BOOL MADDecimalBytesAreCanonical(const char *bytes, int length) {
	if (bytes == NULL || length <= 0) return NO;
	int i = 0;
	if (bytes[i] == '-') i++;
	if (i >= length) return NO;
	int intStart = i;
	while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
	int intLen = i - intStart;
	if (intLen == 0) return NO;
	if (intLen > 1 && bytes[intStart] == '0') return NO;
	int fracLen = 0;
	if (i < length && bytes[i] == '.') {
		i++;
		int fracStart = i;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
		fracLen = i - fracStart;
		if (fracLen == 0) return NO;
	}
	if (i != length) return NO;
	if (fracLen > 0 && bytes[length - 1] == '0') return NO;
	return YES;
}

typedef struct {
	BOOL negative;
	const char *bytes;
	int length;
	const char *intPart;
	int intLen;
	const char *fracPart;
	int fracLen;
} MADDecimalBytesView;

static MADDecimalBytesView MADDecimalView(const char *bytes, int length) {
	MADDecimalBytesView view;
	memset(&view, 0, sizeof(view));
	if (bytes == NULL || length <= 0) {
		view.bytes = "0";
		view.length = 1;
		view.intPart = view.bytes;
		view.intLen = 1;
		return view;
	}
	view.bytes = bytes;
	view.length = length;
	int i = 0;
	if (bytes[i] == '-') { view.negative = YES; i++; }
	view.intPart = bytes + i;
	int intStart = i;
	while (i < length && bytes[i] != '.') i++;
	view.intLen = i - intStart;
	if (i < length && bytes[i] == '.') {
		i++;
		view.fracPart = bytes + i;
		view.fracLen = length - i;
	} else {
		view.fracPart = bytes + length;
		view.fracLen = 0;
	}
	return view;
}

static NSComparisonResult MADDecimalCompareCanonicalViews(MADDecimalBytesView a, MADDecimalBytesView b) {
	if (a.negative != b.negative) return a.negative ? NSOrderedAscending : NSOrderedDescending;
	NSComparisonResult magnitude = NSOrderedSame;
	if (a.intLen != b.intLen) {
		magnitude = a.intLen < b.intLen ? NSOrderedAscending : NSOrderedDescending;
	} else {
		int cmp = memcmp(a.intPart, b.intPart, (size_t)a.intLen);
		if (cmp < 0) magnitude = NSOrderedAscending;
		else if (cmp > 0) magnitude = NSOrderedDescending;
	}
	if (magnitude == NSOrderedSame) {
		int maxFrac = a.fracLen > b.fracLen ? a.fracLen : b.fracLen;
		for (int i = 0; i < maxFrac; i++) {
			char ca = i < a.fracLen ? a.fracPart[i] : '0';
			char cb = i < b.fracLen ? b.fracPart[i] : '0';
			if (ca != cb) {
				magnitude = ca < cb ? NSOrderedAscending : NSOrderedDescending;
				break;
			}
		}
	}
	if (!a.negative) return magnitude;
	return magnitude == NSOrderedAscending ? NSOrderedDescending :
		(magnitude == NSOrderedDescending ? NSOrderedAscending : NSOrderedSame);
}

int MADDecimalBytesCompare(const void *a, int lenA, const void *b, int lenB) {
	if (a == NULL || b == NULL) {
		if (a == b) return 0;
		return a == NULL ? -1 : 1;
	}
	const char *bytesA = (const char *)a;
	const char *bytesB = (const char *)b;
	if (!MADDecimalBytesAreCanonical(bytesA, lenA) || !MADDecimalBytesAreCanonical(bytesB, lenB)) {
		int minLen = lenA < lenB ? lenA : lenB;
		int cmp = minLen > 0 ? memcmp(bytesA, bytesB, (size_t)minLen) : 0;
		if (cmp != 0) return cmp < 0 ? -1 : 1;
		return lenA == lenB ? 0 : (lenA < lenB ? -1 : 1);
	}
	NSComparisonResult result = MADDecimalCompareCanonicalViews(MADDecimalView(bytesA, lenA),
																MADDecimalView(bytesB, lenB));
	return result == NSOrderedAscending ? -1 : (result == NSOrderedDescending ? 1 : 0);
}

NSComparisonResult MADDecimalStringCompare(NSString *a, NSString *b) {
	const char *bytesA = a.UTF8String;
	const char *bytesB = b.UTF8String;
	if (bytesA == NULL || bytesB == NULL) return NSOrderedSame;
	int cmp = MADDecimalBytesCompare(bytesA, (int)strlen(bytesA), bytesB, (int)strlen(bytesB));
	if (cmp < 0) return NSOrderedAscending;
	if (cmp > 0) return NSOrderedDescending;
	return NSOrderedSame;
}

NSDecimalNumber *MADDecimalNumberFromString(NSString *text) {
	if (text.length == 0) return nil;
	NSString *canonical = MADDecimalCanonicalString(text);
	if (canonical == nil) return nil;
	NSDecimalNumber *number = [NSDecimalNumber decimalNumberWithString:canonical
																locale:@{ NSLocaleDecimalSeparator: @"." }];
	if (number == nil || [number isEqualToNumber:[NSDecimalNumber notANumber]]) return nil;
	return number;
}

NSString *MADDecimalStringAtScale(NSString *text, NSInteger scale) {
	if (scale < 0 || text.length == 0) return text;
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
	if (scale == 0) {
		[result appendFormat: @"%.*s", (int)rawLength, rawBytes];
	} else if (rawLength <= (size_t)scale) {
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

SEL MADDataTypeSelectorForSorting(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeGeometry:
		case MADDataTypeImage:
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeUnknown:
			//NSAssert(NO, @"Not implemented: selectorForSorted in MADDatabaseField.");
		case MADDataTypeBit:
		case MADDataTypeFloat:
		case MADDataTypeInteger:
		case MADDataTypeNumber:
			return @selector(compare:);
			break;
			
		case MADDataTypeBlob:
			return @selector(compareData:);
			break;
			
		case MADDataTypeString:
			return @selector(mad_orderedCompare:);
			break;
			
		default:
			return @selector(compare:);
			break;
	}
}
