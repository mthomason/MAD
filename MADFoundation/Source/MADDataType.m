//
//  MADDataType.m
//  MAD
//
//  Created by Michael Thomason on 3/31/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/NSData+Comparison.h>
#import <MADFoundation/NSString+Comparison.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSLocale.h>
#import <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <limits.h>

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

static NSRange MADDecimalTrimmedUTF8(const char *bytes, size_t len) {
	size_t start = 0, end = len;
	while (start < end && MADDecimalIsSpace((unsigned char)bytes[start])) start++;
	while (end > start && MADDecimalIsSpace((unsigned char)bytes[end - 1])) end--;
	return NSMakeRange(start, end - start);
}

BOOL MADDecimalStringIsNonFinite(NSString *text) {
	if (text.length == 0) return NO;
	NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	const char *bytes = byteLength > 0 ? text.UTF8String : NULL;
	if (bytes == NULL) return NO;
	NSRange range = MADDecimalTrimmedUTF8(bytes, (size_t)byteLength);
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
	size_t valueLength = len;
	if (value[0] == '+' || value[0] == '-') {
		value++;
		valueLength--;
	}
	return (valueLength == 3 && memcmp(value, "nan", 3) == 0) ||
		(valueLength == 3 && memcmp(value, "inf", 3) == 0) ||
		(valueLength == 8 && memcmp(value, "infinity", 8) == 0);
}

NSString *MADDecimalCanonicalString(NSString *text) {
	if (text.length == 0) return nil;
	NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	const char *raw = byteLength > 0 ? text.UTF8String : NULL;
	if (raw == NULL) return nil;
	NSRange range = MADDecimalTrimmedUTF8(raw, (size_t)byteLength);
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
	char digitsStack[256];
	BOOL digitsHeap = totalDigits + 1 > sizeof(digitsStack);
	char *digits = digitsHeap ? (char *)malloc(totalDigits + 1) : digitsStack;
	if (digits == NULL) return nil;
	if (intLen > 0) memcpy(digits, bytes + intStart, intLen);
	if (fracLen > 0) memcpy(digits + intLen, bytes + fracStart, fracLen);
	digits[totalDigits] = '\0';

	long long point = (long long)intLen + exponent;
	size_t lead = 0;
	while (lead < totalDigits && digits[lead] == '0') lead++;
	if (lead == totalDigits) {
		if (digitsHeap) free(digits);
		return @"0";
	}
	long long normalizedPoint = point - (long long)lead;
	size_t end = totalDigits;
	while (end > lead + 1 && digits[end - 1] == '0') end--;
	size_t sigLen = end - lead;
	if (sigLen == 0 || sigLen > 38) {
		if (digitsHeap) free(digits);
		return nil;
	}
	long long integerDigits = normalizedPoint > 0 ? normalizedPoint : 0;
	long long fractionDigits = 0;
	if (normalizedPoint < 0) fractionDigits = sigLen - normalizedPoint;
	else if (normalizedPoint < (long long)sigLen) fractionDigits = (long long)sigLen - normalizedPoint;
	if (integerDigits > 38 || fractionDigits > 38) {
		if (digitsHeap) free(digits);
		return nil;
	}
	size_t outLen = (negative ? 1 : 0) + (integerDigits > 0 ? (size_t)integerDigits : 1) +
		(fractionDigits > 0 ? (size_t)fractionDigits + 1 : 0) + 1;
	char outStack[128];
	BOOL outHeap = outLen > sizeof(outStack);
	char *out = outHeap ? (char *)malloc(outLen) : outStack;
	if (out == NULL) {
		if (digitsHeap) free(digits);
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
	NSString *result = nil;
	if (range.location == 0 && range.length == byteLength && pos == byteLength &&
		memcmp(out, raw, pos) == 0) {
		result = [text copy];
	} else {
		result = [[NSString alloc] initWithBytes:out length:pos encoding:NSUTF8StringEncoding];
	}
	if (outHeap) free(out);
	if (digitsHeap) free(digits);
	return result;
}

typedef struct {
	BOOL valid;
	BOOL zero;
	BOOL negative;
	const char *intPart;
	int intLen;
	const char *fracPart;
	int fracLen;
	int totalLen;
	int lead;
	int sigEnd;
	int decimalPos;
} MADDecimalOrderView;

static char MADDecimalOrderCombinedDigit(MADDecimalOrderView view, int combinedIndex) {
	if (combinedIndex < view.intLen) return view.intPart[combinedIndex];
	return view.fracPart[combinedIndex - view.intLen];
}

static char MADDecimalOrderSignificantDigit(MADDecimalOrderView view, int index) {
	return MADDecimalOrderCombinedDigit(view, view.lead + index);
}

static MADDecimalOrderView MADDecimalOrderViewFromBytes(const char *bytes, int length) {
	MADDecimalOrderView view;
	memset(&view, 0, sizeof(view));
	if (bytes == NULL || length <= 0) return view;
	int i = 0;
	if (bytes[i] == '+' || bytes[i] == '-') {
		view.negative = bytes[i] == '-';
		i++;
	}
	if (i >= length) return view;
	int intStart = i;
	while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
	view.intPart = bytes + intStart;
	view.intLen = i - intStart;
	if (i < length && bytes[i] == '.') {
		i++;
		int fracStart = i;
		while (i < length && bytes[i] >= '0' && bytes[i] <= '9') i++;
		view.fracPart = bytes + fracStart;
		view.fracLen = i - fracStart;
	} else {
		view.fracPart = bytes + i;
		view.fracLen = 0;
	}
	if (i != length) return view;
	if (view.intLen == 0 && view.fracLen == 0) return view;
	view.valid = YES;
	view.totalLen = view.intLen + view.fracLen;
	int lead = 0;
	while (lead < view.totalLen && MADDecimalOrderCombinedDigit(view, lead) == '0') lead++;
	view.lead = lead;
	if (lead == view.totalLen) {
		view.zero = YES;
		view.sigEnd = lead;
		view.decimalPos = view.intLen - lead;
		return view;
	}
	int end = view.totalLen;
	while (end > lead && MADDecimalOrderCombinedDigit(view, end - 1) == '0') end--;
	view.sigEnd = end;
	view.decimalPos = view.intLen - lead;
	return view;
}

static int MADDecimalOrderCompareMagnitude(MADDecimalOrderView a, MADDecimalOrderView b) {
	int exponentA = a.decimalPos - 1;
	int exponentB = b.decimalPos - 1;
	if (exponentA != exponentB) return exponentA < exponentB ? -1 : 1;
	int lengthA = a.sigEnd - a.lead;
	int lengthB = b.sigEnd - b.lead;
	int maxLength = lengthA > lengthB ? lengthA : lengthB;
	for (int k = 0; k < maxLength; k++) {
		char ca = k < lengthA ? MADDecimalOrderSignificantDigit(a, k) : '0';
		char cb = k < lengthB ? MADDecimalOrderSignificantDigit(b, k) : '0';
		if (ca != cb) return ca < cb ? -1 : 1;
	}
	return 0;
}

int MADDecimalBytesCompare(const void *a, int lenA, const void *b, int lenB) {
	if (a == NULL || b == NULL) {
		if (a == b) return 0;
		return a == NULL ? -1 : 1;
	}
	const char *bytesA = (const char *)a;
	const char *bytesB = (const char *)b;
	MADDecimalOrderView viewA = MADDecimalOrderViewFromBytes(bytesA, lenA);
	MADDecimalOrderView viewB = MADDecimalOrderViewFromBytes(bytesB, lenB);
	if (viewA.valid && viewB.valid) {
		if (viewA.zero && viewB.zero) return 0;
		if (viewA.zero) return viewB.negative ? 1 : -1;
		if (viewB.zero) return viewA.negative ? -1 : 1;
		if (viewA.negative != viewB.negative) return viewA.negative ? -1 : 1;
		int magnitude = MADDecimalOrderCompareMagnitude(viewA, viewB);
		return viewA.negative ? -magnitude : magnitude;
	}
	// Valid decimals form one numerically ordered group before invalid text, which
	// is ordered lexically.  Mixing numeric and memcmp order across groups can form
	// a cycle, which a collation must never do.
	if (viewA.valid != viewB.valid) return viewA.valid ? -1 : 1;
	int minLen = lenA < lenB ? lenA : lenB;
	int cmp = minLen > 0 ? memcmp(bytesA, bytesB, (size_t)minLen) : 0;
	if (cmp != 0) return cmp < 0 ? -1 : 1;
	return lenA == lenB ? 0 : (lenA < lenB ? -1 : 1);
}

NSComparisonResult MADDecimalStringCompare(NSString *a, NSString *b) {
	NSUInteger lengthA = [a lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	NSUInteger lengthB = [b lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	const char *bytesA = lengthA > 0 ? a.UTF8String : NULL;
	const char *bytesB = lengthB > 0 ? b.UTF8String : NULL;
	if (bytesA == NULL || bytesB == NULL || lengthA > (NSUInteger)INT_MAX || lengthB > (NSUInteger)INT_MAX) {
		return [a compare: b];
	}
	int cmp = MADDecimalBytesCompare(bytesA, (int)lengthA, bytesB, (int)lengthB);
	if (cmp < 0) return NSOrderedAscending;
	if (cmp > 0) return NSOrderedDescending;
	return NSOrderedSame;
}

NSDecimalNumber *MADDecimalNumberFromString(NSString *text) {
	if (text.length == 0) return nil;
	NSString *canonical = MADDecimalCanonicalString(text);
	if (canonical == nil) return nil;
	// GNUstep's NSDecimalFromString stores the integer zero and every leading
	// fractional zero in its 38-digit mantissa before compacting, dropping the
	// final significant digit for values such as -0.000...001 (38 fractional
	// places).  Pass the same exact value in digit-exponent form so the mantissa
	// contains only significant digits on every platform.
	NSUInteger byteLength = [canonical lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	if (byteLength == 0 || byteLength > (NSUInteger)INT_MAX) return nil;
	const char *raw = canonical.UTF8String;
	if (raw == NULL) return nil;
	char stackBuffer[512];
	size_t bufferSize = byteLength + 32;
	BOOL bufferHeap = bufferSize > sizeof(stackBuffer);
	char *buffer = bufferHeap ? (char *)malloc(bufferSize) : stackBuffer;
	if (buffer == NULL) return nil;
	size_t out = 0;
	size_t index = 0;
	if (raw[0] == '-' || raw[0] == '+') {
		if (raw[0] == '-') buffer[out++] = '-';
		index = 1;
	}
	BOOL sawDigit = NO;
	BOOL sawPoint = NO;
	BOOL started = NO;
	size_t fractionalDigits = 0;
	for (; index < byteLength; index++) {
		char c = raw[index];
		if (c >= '0' && c <= '9') {
			sawDigit = YES;
			if (sawPoint) fractionalDigits++;
			if (c != '0' || started) {
				started = YES;
				buffer[out++] = c;
			}
		} else if (c == '.' && !sawPoint) {
			sawPoint = YES;
		} else {
			if (bufferHeap) free(buffer);
			return nil;
		}
	}
	if (!sawDigit) {
		if (bufferHeap) free(buffer);
		return nil;
	}
	if (!started) buffer[out++] = '0';
	size_t exactLength = out;
	if (fractionalDigits > 0) {
		int written = snprintf(buffer + out, bufferSize - out, "e-%lu", (unsigned long)fractionalDigits);
		if (written < 0) {
			if (bufferHeap) free(buffer);
			return nil;
		}
		exactLength += (size_t)written;
	} else {
		buffer[out] = '\0';
	}
	NSString *exact = [[NSString alloc] initWithBytes: buffer length: exactLength encoding: NSUTF8StringEncoding];
	if (bufferHeap) free(buffer);
	if (exact == nil) return nil;
	NSDecimalNumber *number = [NSDecimalNumber decimalNumberWithString:exact
																	locale:@{ NSLocaleDecimalSeparator: @"." }];
	if (number == nil || [number isEqualToNumber:[NSDecimalNumber notANumber]]) return nil;
	return number;
}

NSString *MADDecimalStringAtScale(NSString *text, NSInteger scale) {
	if (scale < 0 || text.length == 0) return text;
	NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	const char *bytes = byteLength > 0 ? text.UTF8String : NULL;
	if (bytes == NULL) return text;
	size_t length = (size_t)byteLength;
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
	while (rawLength > 1 && rawBytes[0] == '0') {
		rawBytes++;
		rawLength--;
	}
	BOOL nonzero = NO;
	for (size_t j = 0; j < rawLength; j++) {
		if (rawBytes[j] != '0') { nonzero = YES; break; }
	}
	// Build the final digits in one buffer instead of appending through an
	// NSMutableString; the output is a plain decimal with scale fractional digits.
	size_t integerLength = 0;
	size_t leadingZeroes = 0;
	if (scale > 0 && rawLength <= (size_t)scale) {
		integerLength = 1;
		leadingZeroes = (size_t)scale - rawLength;
	} else if (scale > 0) {
		integerLength = rawLength - (size_t)scale;
	} else {
		integerLength = rawLength;
	}
	size_t outLength = (negative && nonzero ? 1 : 0) + integerLength +
		(scale > 0 ? (size_t)scale + 1 : 0) + 1;
	char outStack[128];
	BOOL outHeap = outLength > sizeof(outStack);
	char *out = outHeap ? (char *)malloc(outLength) : outStack;
	if (out == NULL) {
		free(raw);
		free(digits);
		return text;
	}
	size_t position = 0;
	if (negative && nonzero) out[position++] = '-';
	if (scale > 0 && rawLength <= (size_t)scale) {
		out[position++] = '0';
		out[position++] = '.';
		if (leadingZeroes > 0) {
			memset(out + position, '0', leadingZeroes);
			position += leadingZeroes;
		}
		memcpy(out + position, rawBytes, rawLength);
		position += rawLength;
	} else if (scale > 0) {
		memcpy(out + position, rawBytes, integerLength);
		position += integerLength;
		out[position++] = '.';
		memcpy(out + position, rawBytes + integerLength, (size_t)scale);
		position += (size_t)scale;
	} else {
		memcpy(out + position, rawBytes, rawLength);
		position += rawLength;
	}
	NSString *result = [[NSString alloc] initWithBytes: out
												length: position
											  encoding: NSUTF8StringEncoding];
	if (outHeap) free(out);
	free(raw);
	free(digits);
	return result ?: text;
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

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS

#if defined(_MSC_VER) && !defined(__clang__)
#define MAD_AGGREGATE_DIAGNOSTIC_TLS __declspec(thread)
#else
#define MAD_AGGREGATE_DIAGNOSTIC_TLS _Thread_local
#endif

static MAD_AGGREGATE_DIAGNOSTIC_TLS MADAggregateDiagnosticContext *MADAggregateDiagnosticActiveContext;
static MAD_AGGREGATE_DIAGNOSTIC_TLS MADAggregateDiagnosticContext MADAggregateDiagnosticDefaultContext;

static const char * const MADAggregateDiagnosticCounterNames[MADDiag_counter_count] = {
#define MAD_AGGREGATE_DIAG_NAME(name) #name,
	MAD_AGGREGATE_DIAGNOSTIC_COUNTERS(MAD_AGGREGATE_DIAG_NAME)
#undef MAD_AGGREGATE_DIAG_NAME
};

MADAggregateDiagnosticContext *MADAggregateDiagnosticCurrentContext(void) {
	MADAggregateDiagnosticContext *context = MADAggregateDiagnosticActiveContext;
	return context != NULL ? context : &MADAggregateDiagnosticDefaultContext;
}

void MADAggregateDiagnosticContextEnter(MADAggregateDiagnosticContext *context,
										MADAggregateDiagnosticSave *save) {
	if (save == NULL) return;
	save->previous = MADAggregateDiagnosticActiveContext;
	if (context != NULL) {
		MADAggregateDiagnosticActiveContext = context;
	}
}

void MADAggregateDiagnosticContextLeave(MADAggregateDiagnosticSave *save) {
	if (save == NULL) return;
	MADAggregateDiagnosticActiveContext = save->previous;
}

void MADAggregateDiagnosticContextReset(MADAggregateDiagnosticContext *context) {
	if (context == NULL) return;
	for (size_t index = 0; index < (size_t)MADDiag_counter_count; index++) {
		context->counters.values[index] = 0;
	}
}

void MADAggregateDiagnosticsReset(void) {
	MADAggregateDiagnosticContextReset(MADAggregateDiagnosticCurrentContext());
}

void MADAggregateDiagnosticContextMerge(MADAggregateDiagnosticContext *destination,
										const MADAggregateDiagnosticContext *source) {
	if (destination == NULL || source == NULL) return;
	MADAggregateDiagnosticsMergeCounters(destination, &source->counters);
}

void MADAggregateDiagnosticsMergeCounters(MADAggregateDiagnosticContext *destination,
										  const MADAggregateDiagnosticCounters *source) {
	if (destination == NULL || source == NULL) return;
	for (size_t index = 0; index < (size_t)MADDiag_counter_count; index++) {
		destination->counters.values[index] += source->values[index];
	}
}

size_t MADAggregateDiagnosticsFormatSummaryForContext(const MADAggregateDiagnosticContext *context,
													  char *buffer, size_t capacity, const char *tag) {
	if (buffer == NULL || capacity == 0) return 0;
	if (context == NULL) {
		buffer[0] = '\0';
		return 0;
	}
	size_t used = 0;
	int written = snprintf(buffer, capacity, "MAD_AGG_DIAG tag=%s", tag != NULL && tag[0] != '\0' ? tag : "run");
	if (written < 0) { buffer[0] = '\0'; return 0; }
	used = (size_t)written < capacity ? (size_t)written : capacity - 1;
	for (size_t index = 0; index < (size_t)MADDiag_counter_count; index++) {
		uint64_t value = context->counters.values[index];
		if (value == 0) continue;
		if (used + 3 >= capacity) break;
		written = snprintf(buffer + used, capacity - used, " %s=%llu",
						   MADAggregateDiagnosticCounterNames[index], (unsigned long long)value);
		if (written < 0) break;
		size_t step = (size_t)written;
		if (used + step >= capacity) { used = capacity - 1; break; }
		used += step;
	}
	buffer[used] = '\0';
	return used;
}

size_t MADAggregateDiagnosticsFormatSummary(char *buffer, size_t capacity, const char *tag) {
	return MADAggregateDiagnosticsFormatSummaryForContext(MADAggregateDiagnosticCurrentContext(),
														  buffer, capacity, tag);
}

void MADAggregateDiagnosticsWriteSummaryForContext(FILE *stream,
												   const MADAggregateDiagnosticContext *context,
												   const char *tag) {
	if (stream == NULL) return;
	char buffer[8192];
	MADAggregateDiagnosticsFormatSummaryForContext(context, buffer, sizeof(buffer), tag);
	fprintf(stream, "%s\n", buffer);
	fflush(stream);
}

void MADAggregateDiagnosticsWriteSummary(FILE *stream, const char *tag) {
	MADAggregateDiagnosticsWriteSummaryForContext(stream, MADAggregateDiagnosticCurrentContext(), tag);
}

#endif
