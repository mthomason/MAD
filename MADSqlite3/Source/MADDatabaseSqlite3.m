//
//  MADDatabaseSqlite3.m
//  MAD
//
//  Created by Michael Thomason on 10/23/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADDatabaseSqlite3.h"
#import "MADDatabaseSqlite3SourceFile.h"
#import "MADVerifiedRowAccess.h"
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADFileSystemPath.h>

#import "MADQueryCacheDeleteAllFromTable.h"
#import "MADQueryCacheSyncOff.h"
#import "MADQueryCacheJournalModeOverride.h"
#import "MADQueryCacheBeginTransaction.h"
#import "MADQueryCacheEndTransaction.h"
#import "MADQueryCacheSyncDefault.h"
#import "MADDataTableFast.h"

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/NSString+Comparison.h>

#import <MADSqlite3/sqlite3.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataTable.h>
#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADAPI/MADQuery.h>

static NSLock *MADVerifiedRowAccessTestLock(void) {
	static NSLock *lock = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		lock = [[NSLock alloc] init];
	});
	return lock;
}

static void (^gMADVerifiedRowAccessTestInterlock)(NSString *stage);
static int gMADVerifiedRowAccessTestInterlockInstalled;
static int gMADVerifiedRowAccessForcedFailureInstalled;
static BOOL gMADVerifiedRowAccessForcedVerifiedOpenFailure;

void MADVerifiedRowAccessSetTestInterlock(void (^block)(NSString *stage)) {
	NSLock *lock = MADVerifiedRowAccessTestLock();
	[lock lock];
	gMADVerifiedRowAccessTestInterlock = [block copy];
	__atomic_store_n(&gMADVerifiedRowAccessTestInterlockInstalled, block != nil ? 1 : 0, __ATOMIC_RELEASE);
	[lock unlock];
}

void MADVerifiedRowAccessRunTestInterlock(NSString *stage) {
	if (__atomic_load_n(&gMADVerifiedRowAccessTestInterlockInstalled, __ATOMIC_ACQUIRE) == 0) return;
	NSLock *lock = MADVerifiedRowAccessTestLock();
	[lock lock];
	void (^block)(NSString *) = [gMADVerifiedRowAccessTestInterlock copy];
	[lock unlock];
	if (block != nil) block(stage);
}

void MADVerifiedRowAccessSetTestForcedVerifiedOpenFailure(BOOL fail) {
	NSLock *lock = MADVerifiedRowAccessTestLock();
	[lock lock];
	gMADVerifiedRowAccessForcedVerifiedOpenFailure = fail;
	__atomic_store_n(&gMADVerifiedRowAccessForcedFailureInstalled, fail ? 1 : 0, __ATOMIC_RELEASE);
	[lock unlock];
}

static BOOL MADVerifiedRowAccessConsumeForcedVerifiedOpenFailure(void) {
	if (__atomic_load_n(&gMADVerifiedRowAccessForcedFailureInstalled, __ATOMIC_ACQUIRE) == 0) return NO;
	NSLock *lock = MADVerifiedRowAccessTestLock();
	[lock lock];
	BOOL fail = gMADVerifiedRowAccessForcedVerifiedOpenFailure;
	gMADVerifiedRowAccessForcedVerifiedOpenFailure = NO;
	__atomic_store_n(&gMADVerifiedRowAccessForcedFailureInstalled, 0, __ATOMIC_RELEASE);
	[lock unlock];
	return fail;
}

static NSLock *MADVerifiedSQLCheckTraceLock(void) {
	static NSLock *lock = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		lock = [[NSLock alloc] init];
	});
	return lock;
}

static int gMADVerifiedSQLCheckTraceEnabled;
static NSUInteger gMADVerifiedSQLCheckTraceCounts[3];

void MADVerifiedSQLCheckTraceSetEnabled(BOOL enabled) {
	__atomic_store_n(&gMADVerifiedSQLCheckTraceEnabled, enabled ? 1 : 0, __ATOMIC_RELEASE);
}

void MADVerifiedSQLCheckTraceReset(void) {
	NSLock *lock = MADVerifiedSQLCheckTraceLock();
	[lock lock];
	for (NSUInteger i = 0; i < 3; i++) gMADVerifiedSQLCheckTraceCounts[i] = 0;
	[lock unlock];
}

NSUInteger MADVerifiedSQLCheckTraceCount(MADVerifiedSQLCheckKind kind) {
	NSInteger index = (NSInteger)kind;
	if (index < 0 || index >= 3) return 0;
	NSLock *lock = MADVerifiedSQLCheckTraceLock();
	[lock lock];
	NSUInteger value = gMADVerifiedSQLCheckTraceCounts[index];
	[lock unlock];
	return value;
}

void MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKind kind) {
	if (__atomic_load_n(&gMADVerifiedSQLCheckTraceEnabled, __ATOMIC_ACQUIRE) == 0) return;
	NSInteger index = (NSInteger)kind;
	if (index < 0 || index >= 3) return;
	NSLock *lock = MADVerifiedSQLCheckTraceLock();
	[lock lock];
	gMADVerifiedSQLCheckTraceCounts[index] += 1;
	[lock unlock];
}

#if __APPLE__
#import <CoreFoundation/CFString.h>
#import <CoreFoundation/CFData.h>
#endif

#import <Foundation/NSException.h>

#include <sys/stat.h>
#import <Foundation/NSThread.h>
#import <Foundation/NSLock.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSData.h>
#import <Foundation/NSCalendar.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSDecimal.h>
#import <Foundation/NSDecimalNumber.h>
#include <math.h>
#include <stdint.h>

#import <string.h>
#import <stdlib.h>
#import <stdio.h>
#import <limits.h>

#import <dispatch/dispatch.h>
#import <dispatch/dispatch.h>
#import <dispatch/object.h>

// Double quotes wrap *names* here, and only names: SQLite reads them as identifiers, and
// SQLITE_DQS=0 (Compressor/sqlite3.xcconfig) means it will not fall back to reading one as
// a string when no such column exists.  Values do not come through these; they go through
// -newSafeLiteral:, which this class inherits from MADDatabase -- single quotes with the
// interior doubled, which is SQLite's own escaping.  There is deliberately no override.
NSString * const MADDatabaseSqlite3ErrorDomain = @"MADDatabaseSqlite3";
NSString * const MADDatabaseSqlite3SafeQuote = @"\"";
NSString * const MADDatabaseSqlite3SafeFormatIdentifier = @"\"%@\"";
NSString * const MADDatabaseSqlite3SafeFormatField = @"\"%@\".\"%@\"";

BOOL Sqlite3StepResultOK(int result) {
	return (result == SQLITE_OK) || (result == SQLITE_ROW) || (result == SQLITE_DONE);
}
static BOOL MADSQLiteUTF8Bytes(NSString *text, const char **outBytes, NSUInteger *outLength) {
	if (text.length == 0) {
		if (outBytes) *outBytes = "";
		if (outLength) *outLength = 0;
		return YES;
	}
	NSUInteger length = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	if (length == 0 || length > (NSUInteger)INT_MAX) return NO;
	const char *bytes = text.UTF8String;
	if (bytes == NULL) return NO;
	if (outBytes) *outBytes = bytes;
	if (outLength) *outLength = length;
	return YES;
}

// Returns -1 when the text has no exact UTF-8 representation; otherwise the
// sqlite3_bind_text result.  Short ASCII text is bound from one copy without
// strlen, while non-ASCII and long text keep the exact encoder path.
static int MADSQLiteBindUTF8Text(sqlite3_stmt *statement, int columnNumber, NSString *text) {
	NSUInteger units = text.length;
	if (units == 0) {
		return sqlite3_bind_text(statement, columnNumber, "", 0, SQLITE_TRANSIENT);
	}
	if (units <= 128) {
		unichar characters[128];
		char asciiBytes[128];
		[text getCharacters:characters range:NSMakeRange(0, units)];
		BOOL ascii = YES;
		for (NSUInteger index = 0; index < units; index++) {
			unichar character = characters[index];
			if (character >= 0x80) {
				ascii = NO;
				break;
			}
			asciiBytes[index] = (char)character;
		}
		if (ascii) {
			return sqlite3_bind_text(statement, columnNumber, asciiBytes,
									 (int)units, SQLITE_TRANSIENT);
		}
	}
	const char *utf8 = NULL;
	NSUInteger length = 0;
	if (!MADSQLiteUTF8Bytes(text, &utf8, &length)) return -1;
	return sqlite3_bind_text(statement, columnNumber, utf8, (int)length, SQLITE_TRANSIENT);
}

static NSError *MADSQLiteValueConversionError(NSString *reason);
static NSError *MADSQLiteRowAcquisitionError(NSError *underlying);

// sqlite3_column_blob/text return the same NULL as SQL NULL on an OOM
// conversion, so consult sqlite3_errcode immediately after a suspect return
// (before any other SQLite interface, as sqlite3.h requires) and keep a genuine
// zero-length value distinct from a failed extraction.  A zero-length BLOB may
// legally carry a NULL pointer; an empty TEXT value is a valid zero bytes too.
// Non-empty non-NULL returns cannot be an OOM result, so the hot path avoids
// redundant errcode calls.
static NSData *MADSQLiteResultData(sqlite3_stmt *statement, int column) {
	sqlite3 *database = sqlite3_db_handle(statement);
	if (database == NULL) return nil;
	const void *bytes = sqlite3_column_blob(statement, column);
	if (bytes == NULL) {
		if (sqlite3_errcode(database) == SQLITE_NOMEM) return nil;
		int length = sqlite3_column_bytes(statement, column);
		if (sqlite3_errcode(database) == SQLITE_NOMEM || length < 0) return nil;
		return length == 0 ? [NSData data] : nil;
	}
	int length = sqlite3_column_bytes(statement, column);
	if (length < 0) return nil;
	if (length == 0) {
		if (sqlite3_errcode(database) == SQLITE_NOMEM) return nil;
		return [NSData data];
	}
	return [[NSData alloc] initWithBytes: bytes length: (NSUInteger)length];
}

// Strict UTF-8 validation so an invalid stored byte sequence is a read failure on
// every platform instead of a platform-dependent replacement character.  Embedded
// U+0000 is valid UTF-8 and stays part of the value.
#if !__APPLE__
static BOOL MADSQLiteBytesAreValidUTF8(const unsigned char *bytes, NSUInteger length) {
	NSUInteger index = 0;
	// Fast path for the common ASCII case: eight bytes per iteration until a
	// high bit is seen, then validate the remaining code points strictly.
	while (index + 8 <= length) {
		uint64_t word = 0;
		memcpy(&word, bytes + index, sizeof(word));
		if ((word & UINT64_C(0x8080808080808080)) != 0) break;
		index += 8;
	}
	while (index < length) {
		unsigned char first = bytes[index];
		if (first < 0x80) { index++; continue; }
		if (first >= 0xC2 && first <= 0xDF) {
			if (index + 1 >= length) return NO;
			unsigned char second = bytes[index + 1];
			if (second < 0x80 || second > 0xBF) return NO;
			index += 2;
			continue;
		}
		if (first >= 0xE0 && first <= 0xEF) {
			if (index + 2 >= length) return NO;
			unsigned char second = bytes[index + 1];
			unsigned char third = bytes[index + 2];
			if (third < 0x80 || third > 0xBF) return NO;
			if (first == 0xE0) {
				if (second < 0xA0 || second > 0xBF) return NO;
			} else if (first == 0xED) {
				if (second < 0x80 || second > 0x9F) return NO;
			} else if (second < 0x80 || second > 0xBF) {
				return NO;
			}
			index += 3;
			continue;
		}
		if (first >= 0xF0 && first <= 0xF4) {
			if (index + 3 >= length) return NO;
			unsigned char second = bytes[index + 1];
			unsigned char third = bytes[index + 2];
			unsigned char fourth = bytes[index + 3];
			if (third < 0x80 || third > 0xBF || fourth < 0x80 || fourth > 0xBF) return NO;
			if (first == 0xF0) {
				if (second < 0x90 || second > 0xBF) return NO;
			} else if (first == 0xF4) {
				if (second < 0x80 || second > 0x8F) return NO;
			} else if (second < 0x80 || second > 0xBF) {
				return NO;
			}
			index += 4;
			continue;
		}
		return NO;
	}
	return YES;
}
#endif

static NSString *MADSQLiteResultText(sqlite3_stmt *statement, int column) {
	sqlite3 *database = sqlite3_db_handle(statement);
	if (database == NULL) return nil;
	const unsigned char *bytes = sqlite3_column_text(statement, column);
	if (bytes == NULL) {
		if (sqlite3_errcode(database) == SQLITE_NOMEM) return nil;
		int length = sqlite3_column_bytes(statement, column);
		if (sqlite3_errcode(database) == SQLITE_NOMEM || length < 0) return nil;
		return length == 0 ? @"" : nil;
	}
	int length = sqlite3_column_bytes(statement, column);
	if (length < 0) return nil;
	if (length == 0) {
		if (sqlite3_errcode(database) == SQLITE_NOMEM) return nil;
		return @"";
	}
#if !__APPLE__
	if (!MADSQLiteBytesAreValidUTF8(bytes, (NSUInteger)length)) return nil;
#endif
	return [[NSString alloc] initWithBytes: bytes length: (NSUInteger)length encoding: NSUTF8StringEncoding];
}


//  The LSASC collation: the collation +sortDescriptionForColumnType:ascending:
//  selects for a text MADDataType, and the same test the report formatter uses
//  for string group keys (MADReportFormatter
//  +compareValue:withValue:forDataType:) and the in-memory sorts use as their
//  descriptor's selector.  All three route through the one defined order
//  (MADStringOrderedCompareUTF8): case-fold, then UTF-8 code-point order,
//  identical on Apple and GNUstep -- the name stays, the platform's localized
//  order is no longer what it means.  Key equality and row order have to
//  agree, or group boundaries land in the wrong place.
int compare_string_utf8_localized_asc_collation(void *__unused data, int len1, const void *arg1, int len2, const void *arg2) {
	return (int)MADStringOrderedCompareUTF8(arg1, (NSUInteger)abs(len1), arg2, (NSUInteger)abs(len2));
}

/// Numeric order for the exact decimal TEXT stored in cache columns.  Values are
/// canonical decimal strings; malformed legacy text falls back to byte order.
int compare_decimal_collation(void *__unused data, int len1, const void *arg1, int len2, const void *arg2) {
	return MADDecimalBytesCompare(arg1, len1, arg2, len2);
}

static NSInteger MADSQLiteDecimalScaleForCanonical(NSString *canonical) {
	NSRange dot = [canonical rangeOfString:@"."];
	if (dot.location == NSNotFound) return 0;
	return (NSInteger)(canonical.length - dot.location - 1);
}

// The input reader is shared by SUM/AVG/MIN/MAX.  Canonicalize first and only
// run the non-finite scan when canonicalization refuses a value: a valid
// exact decimal cannot contain the letters NaN/Infinity, so the success path
// skips one full UTF-8 pass while the failure message stays the same.
static BOOL MADSQLiteDecimalAggregateValue(sqlite3_value *value,
										   NSString **outCanonical,
										   NSString **outFailure) {
	if (outFailure != NULL) *outFailure = nil;
	int type = sqlite3_value_type(value);
	if (type == SQLITE_INTEGER) {
		if (outCanonical != NULL) {
			*outCanonical = [NSString stringWithFormat:@"%lld", sqlite3_value_int64(value)];
		}
		return YES;
	}
	if (type == SQLITE_FLOAT) {
		double number = sqlite3_value_double(value);
		if (!isfinite(number)) {
			if (outFailure != NULL) *outFailure = @"The non-finite value is not a representable exact decimal.";
			return NO;
		}
		NSString *text = [NSString stringWithFormat:@"%.17g", number];
		NSString *canonical = MADDecimalCanonicalString(text);
		if (canonical == nil) {
			if (outFailure != NULL) *outFailure = @"The floating value is outside the supported exact decimal range.";
			return NO;
		}
		if (outCanonical != NULL) *outCanonical = canonical;
		return YES;
	}
	if (type != SQLITE_TEXT) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	const unsigned char *bytes = sqlite3_value_text(value);
	int byteCount = sqlite3_value_bytes(value);
	if (bytes == NULL) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	NSString *text = [[NSString alloc] initWithBytes:bytes length:(NSUInteger)byteCount encoding:NSUTF8StringEncoding];
	if (text == nil) {
		if (outFailure != NULL) *outFailure = @"The value is not a representable exact decimal.";
		return NO;
	}
	NSString *canonical = MADDecimalCanonicalString(text);
	if (canonical == nil) {
		if (outFailure != NULL) {
			*outFailure = MADDecimalStringIsNonFinite(text)
				? @"The non-finite value is not a representable exact decimal."
				: @"The value is outside the supported exact decimal range.";
		}
		return NO;
	}
	if (outCanonical != NULL) *outCanonical = canonical;
	return YES;
}

static void MADSQLiteDecimalCompareFunc(sqlite3_context *context, int count, sqlite3_value **values) {
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_compare_calls);
	if (count < 2 || sqlite3_value_type(values[0]) == SQLITE_NULL ||
		sqlite3_value_type(values[1]) == SQLITE_NULL) {
		sqlite3_result_null(context);
		return;
	}
	NSString *left = nil;
	NSString *right = nil;
	NSString *failure = nil;
	if (!MADSQLiteDecimalAggregateValue(values[0], &left, &failure) ||
		!MADSQLiteDecimalAggregateValue(values[1], &right, &failure)) {
		sqlite3_result_error(context, (failure ?: @"The value is not a representable exact decimal.").UTF8String, -1);
		return;
	}
	NSComparisonResult comparison = MADDecimalStringCompare(left, right);
	sqlite3_result_int(context, comparison == NSOrderedAscending ? -1 :
							  comparison == NSOrderedDescending ? 1 : 0);
}

/// One accumulator object per SQLite aggregate call: fixed fields instead of a
/// dictionary, a handler reused while the scale is unchanged, and the same
/// exact NSDecimalNumber arithmetic.  SUM/AVG use sum/scale/count/handler;
/// MIN/MAX use best; error is the first refusal message.
@interface MADSQLiteDecimalAccumulator : NSObject {
@public
	NSDecimalNumber *sum;
	NSString *error;
	NSDecimalNumberHandler *handler;
	NSInteger scale;
	unsigned long long count;
	NSString *best;
}
@end

@implementation MADSQLiteDecimalAccumulator
@end

static MADSQLiteDecimalAccumulator *MADSQLiteDecimalAggregateState(sqlite3_context *context) {
	void **slot = sqlite3_aggregate_context(context, (int)sizeof(void *));
	if (slot == NULL) return nil;
	if (*slot == NULL) {
		MADSQLiteDecimalAccumulator *state = [[MADSQLiteDecimalAccumulator alloc] init];
		*slot = (__bridge_retained void *)state;
		return state;
	}
	return (__bridge MADSQLiteDecimalAccumulator *)(*slot);
}

static void MADSQLiteDecimalAggregateFail(MADSQLiteDecimalAccumulator *state, NSString *message) {
	if (state == nil) return;
	if (state->error == nil) {
		state->error = message.length > 0 ? message : NSLocalizedString(@"The exact decimal aggregate is not representable.", @"Error when an exact decimal aggregate has no representable result.");
	}
}

static NSDecimalNumberHandler *MADSQLiteDecimalHandler(NSInteger scale) {
	return [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode: NSRoundPlain
																  scale: (short)scale
													   raiseOnExactness: YES
														raiseOnOverflow: YES
													   raiseOnUnderflow: YES
													  raiseOnDivideByZero: YES];
}

// Magnitudes strictly below 0.5 * 10^(38 - scale) have at most 38-scale
// integer digits, so integerDigits + scale <= 38 and the canonical contract
// cannot be violated.  This is a cheap eligibility gate; anything near the
// boundary, non-finite, or non-numeric takes the exact NSDecimal check.
static const double MADSQLiteDecimalDoubleBounds[39] = {
	5e37, 5e36, 5e35, 5e34, 5e33, 5e32, 5e31, 5e30, 5e29, 5e28,
	5e27, 5e26, 5e25, 5e24, 5e23, 5e22, 5e21, 5e20, 5e19, 5e18,
	5e17, 5e16, 5e15, 5e14, 5e13, 5e12, 5e11, 5e10, 5e9, 5e8,
	5e7, 5e6, 5e5, 5e4, 5e3, 5e2, 5e1, 5.0, 0.5
};

typedef struct {
	NSDecimal zero;
	NSDecimal powers[39];
	NSDecimal negPowers[39];
} MADSQLiteDecimalValidationTables;

static MADSQLiteDecimalValidationTables MADSQLiteDecimalValidation;
static dispatch_once_t MADSQLiteDecimalValidationOnce;

static void MADSQLiteDecimalInitializeValidation(void) {
	dispatch_once(&MADSQLiteDecimalValidationOnce, ^{
		NSDecimal one = [NSDecimalNumber one].decimalValue;
		MADSQLiteDecimalValidation.zero = [NSDecimalNumber zero].decimalValue;
		NSDecimal minusOne;
		NSDecimalSubtract(&minusOne, &MADSQLiteDecimalValidation.zero, &one, NSRoundPlain);
		for (int k = 0; k <= 38; k++) {
			NSDecimalMultiplyByPowerOf10(&MADSQLiteDecimalValidation.powers[k], &one, (short)k, NSRoundPlain);
			NSDecimalMultiplyByPowerOf10(&MADSQLiteDecimalValidation.negPowers[k], &minusOne, (short)k, NSRoundPlain);
		}
	});
}

// Equivalent to MADDecimalCanonicalString(sum.stringValue) != nil for a sum
// produced by the exact handler at fractional scale `scale` (0...38): finite,
// |value| < 10^38, canonical significant digits <= 38 and canonical fraction
// digits <= 38.  With I integer digits and canonical fraction digits F <=
// scale, the canonical check accepts whenever I + scale <= 38; otherwise it
// accepts exactly when rounding to 38 - I fractional digits leaves the value
// unchanged (any fractional non-zero beyond the allowed places would make the
// significant digit count exceed 38).  Uses only the public NSDecimal C API.
static BOOL MADSQLiteDecimalSumRepresentableExact(NSDecimalNumber *sum, NSInteger scale) {
	if (sum == nil || scale < 0 || scale > 38) return NO;
	MADSQLiteDecimalInitializeValidation();
	NSDecimal value = sum.decimalValue;
	if (NSDecimalIsNotANumber(&value)) return NO;
	NSComparisonResult sign = NSDecimalCompare(&value, &MADSQLiteDecimalValidation.zero);
	if (sign == NSOrderedSame) return YES;
	NSInteger integerDigits = 0;
	if (sign == NSOrderedDescending) {
		if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.powers[38]) != NSOrderedAscending) return NO;
		if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.powers[0]) != NSOrderedAscending) {
			NSInteger low = 0, high = 37, found = 0;
			while (low <= high) {
				NSInteger mid = (low + high) / 2;
				if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.powers[mid]) != NSOrderedAscending) {
					found = mid;
					low = mid + 1;
				} else {
					high = mid - 1;
				}
			}
			integerDigits = found + 1;
		}
	} else {
		if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.negPowers[38]) != NSOrderedDescending) return NO;
		if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.negPowers[0]) != NSOrderedDescending) {
			NSInteger low = 0, high = 37, found = 0;
			while (low <= high) {
				NSInteger mid = (low + high) / 2;
				if (NSDecimalCompare(&value, &MADSQLiteDecimalValidation.negPowers[mid]) != NSOrderedDescending) {
					found = mid;
					low = mid + 1;
				} else {
					high = mid - 1;
				}
			}
			integerDigits = found + 1;
		}
	}
	if (integerDigits + scale <= 38) return YES;
	NSInteger allowed = 38 - integerDigits;
	if (allowed < 0) return NO;
	NSDecimal rounded;
	NSDecimalRound(&rounded, &value, allowed, NSRoundPlain);
	return NSDecimalCompare(&rounded, &value) == NSOrderedSame;
}

static inline BOOL MADSQLiteDecimalSumRepresentable(NSDecimalNumber *sum, NSInteger scale) {
	if (sum == nil || scale < 0 || scale > 38) return NO;
	double numeric = sum.doubleValue;
	if (isfinite(numeric) && fabs(numeric) < MADSQLiteDecimalDoubleBounds[scale]) return YES;
	return MADSQLiteDecimalSumRepresentableExact(sum, scale);
}

static void MADSQLiteDecimalSumStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) return;
	if (sqlite3_value_type(values[0]) == SQLITE_NULL) { MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_sum_nulls); return; }
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_sum_steps);
	MADSQLiteDecimalAccumulator *state = MADSQLiteDecimalAggregateState(context);
	if (state == nil || state->error != nil) return;
	NSString *canonical = nil;
	NSString *failure = nil;
	if (!MADSQLiteDecimalAggregateValue(values[0], &canonical, &failure)) {
		MADSQLiteDecimalAggregateFail(state, failure);
		return;
	}
	NSDecimalNumber *number = MADDecimalNumberFromString(canonical);
	if (number == nil) {
		MADSQLiteDecimalAggregateFail(state, @"The value is not a representable exact decimal.");
		return;
	}
	NSInteger rowScale = MADSQLiteDecimalScaleForCanonical(canonical);
	if (state->sum == nil) {
		state->sum = number;
		state->scale = rowScale;
		state->count = 1;
		return;
	}
	NSInteger newScale = MAX(state->scale, rowScale);
	if (state->handler == nil || newScale != state->scale) {
		state->handler = MADSQLiteDecimalHandler(newScale);
	}
	NSDecimalNumber *sum = nil;
	@try {
		sum = [state->sum decimalNumberByAdding: number withBehavior: state->handler];
	} @catch (NSException *exception) {
		MADSQLiteDecimalAggregateFail(state, @"The exact decimal aggregate is outside the supported range.");
		return;
	}
	if (!MADSQLiteDecimalSumRepresentable(sum, newScale)) {
		MADSQLiteDecimalAggregateFail(state, @"The exact decimal aggregate is outside the supported range.");
		return;
	}
	state->sum = sum;
	state->scale = newScale;
	state->count++;
}

static void MADSQLiteDecimalSumFinal(sqlite3_context *context) {
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_sum_final_calls);
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	MADSQLiteDecimalAccumulator *state = (__bridge_transfer MADSQLiteDecimalAccumulator *)(*slot);
	*slot = NULL;
	NSString *error = state->error;
	if (error.length > 0) {
		sqlite3_result_error(context, error.UTF8String, -1);
		return;
	}
	NSDecimalNumber *sum = state->sum;
	if (sum == nil) {
		sqlite3_result_null(context);
		return;
	}
	NSString *text = MADDecimalCanonicalString(sum.stringValue);
	if (text == nil) {
		sqlite3_result_error(context, "The exact decimal aggregate is not representable.", -1);
		return;
	}
	sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
}

// Exact AVG division (BUG-062).  NSDecimalNumber division truncates the
// quotient to 38 significant digits before the final representability check,
// so a near-limit average could be accepted as a silently truncated value.
// The accumulator's sum is already an exact canonical decimal and the count is
// exact, so compute the scale-six half-away-from-zero quotient with fixed
// unsigned decimal limbs and let MADDecimalCanonicalString decide whether the
// rounded result is representable under the existing contract.
#define MADSQLiteDecimalBigLimbs 12

typedef struct {
	uint32_t limbs[MADSQLiteDecimalBigLimbs];
	int count;
} MADSQLiteDecimalBigNumber;

static BOOL MADSQLiteDecimalBigMultiplyAdd(MADSQLiteDecimalBigNumber *value, uint32_t multiplier, uint32_t addend) {
	uint64_t carry = addend;
	for (int index = 0; index < value->count; index++) {
		uint64_t part = (uint64_t)value->limbs[index] * multiplier + carry;
		value->limbs[index] = (uint32_t)(part % 1000000000ULL);
		carry = part / 1000000000ULL;
	}
	while (carry > 0) {
		if (value->count >= MADSQLiteDecimalBigLimbs) return NO;
		value->limbs[value->count++] = (uint32_t)(carry % 1000000000ULL);
		carry /= 1000000000ULL;
	}
	return YES;
}

static BOOL MADSQLiteDecimalBigFromDigits(const char *digits, size_t length, MADSQLiteDecimalBigNumber *value) {
	value->count = 0;
	for (size_t index = 0; index < length; index++) {
		if (digits[index] < '0' || digits[index] > '9') return NO;
		if (!MADSQLiteDecimalBigMultiplyAdd(value, 10, (uint32_t)(digits[index] - '0'))) return NO;
	}
	return YES;
}

static BOOL MADSQLiteDecimalBigMultiplyPowerOfTen(MADSQLiteDecimalBigNumber *value, NSInteger exponent) {
	if (exponent < 0 || exponent > 38) return NO;
	for (NSInteger index = 0; index < exponent; index++) {
		if (!MADSQLiteDecimalBigMultiplyAdd(value, 10, 0)) return NO;
	}
	return YES;
}

static int MADSQLiteDecimalBigCompare(const MADSQLiteDecimalBigNumber *left, const MADSQLiteDecimalBigNumber *right) {
	if (left->count != right->count) return left->count < right->count ? -1 : 1;
	for (int index = left->count - 1; index >= 0; index--) {
		if (left->limbs[index] != right->limbs[index]) {
			return left->limbs[index] < right->limbs[index] ? -1 : 1;
		}
	}
	return 0;
}

// left >= right is required.
static void MADSQLiteDecimalBigSubtract(MADSQLiteDecimalBigNumber *left, const MADSQLiteDecimalBigNumber *right) {
	int64_t borrow = 0;
	for (int index = 0; index < left->count; index++) {
		int64_t part = (int64_t)left->limbs[index] - (index < right->count ? (int64_t)right->limbs[index] : 0) - borrow;
		if (part < 0) {
			part += 1000000000LL;
			borrow = 1;
		} else {
			borrow = 0;
		}
		left->limbs[index] = (uint32_t)part;
	}
	while (left->count > 0 && left->limbs[left->count - 1] == 0) left->count--;
}

static BOOL MADSQLiteDecimalBigMultiplySmall(const MADSQLiteDecimalBigNumber *source, uint32_t factor, MADSQLiteDecimalBigNumber *result) {
	*result = *source;
	if (result->count == 0 || factor == 0) {
		result->count = 0;
		return YES;
	}
	return MADSQLiteDecimalBigMultiplyAdd(result, factor, 0);
}

static void MADSQLiteDecimalBigToString(const MADSQLiteDecimalBigNumber *value, char *buffer, size_t size) {
	if (size == 0) return;
	if (value->count == 0) {
		buffer[0] = '0';
		if (size > 1) buffer[1] = '\0';
		return;
	}
	int written = snprintf(buffer, size, "%u", value->limbs[value->count - 1]);
	if (written < 0 || (size_t)written >= size) return;
	for (int index = value->count - 2; index >= 0; index--) {
		int added = snprintf(buffer + written, size - (size_t)written, "%09u", value->limbs[index]);
		if (added < 0 || (size_t)added >= size - (size_t)written) return;
		written += added;
	}
}

static BOOL MADSQLiteDecimalParseCanonicalDigits(NSString *canonical, BOOL *negative, MADSQLiteDecimalBigNumber *significand, NSInteger *fractionDigits) {
	const char *raw = canonical.UTF8String;
	if (raw == NULL) return NO;
	size_t length = strlen(raw);
	if (length == 0) return NO;
	size_t index = 0;
	BOOL isNegative = NO;
	if (raw[index] == '-') {
		isNegative = YES;
		index++;
	}
	significand->count = 0;
	BOOL seenDigit = NO;
	BOOL seenDot = NO;
	NSInteger scale = 0;
	for (; index < length; index++) {
		char character = raw[index];
		if (character >= '0' && character <= '9') {
			seenDigit = YES;
			if (!MADSQLiteDecimalBigMultiplyAdd(significand, 10, (uint32_t)(character - '0'))) return NO;
			if (seenDot) scale++;
		} else if (character == '.' && !seenDot) {
			seenDot = YES;
		} else {
			return NO;
		}
	}
	if (!seenDigit) return NO;
	if (negative != NULL) *negative = isNegative;
	if (fractionDigits != NULL) *fractionDigits = scale;
	return YES;
}

// Exact sum / count rounded half away from zero at scale six, canonicalized
// through the existing representability contract; nil means refuse.
static NSString *MADSQLiteDecimalRoundedAverage(NSDecimalNumber *sum, unsigned long long count) {
	if (sum == nil || count == 0) return nil;
	NSString *canonicalSum = MADDecimalCanonicalString(sum.stringValue);
	if (canonicalSum == nil) return nil;
	BOOL negative = NO;
	MADSQLiteDecimalBigNumber numerator = {0};
	NSInteger fractionDigits = 0;
	if (!MADSQLiteDecimalParseCanonicalDigits(canonicalSum, &negative, &numerator, &fractionDigits)) return nil;
	if (numerator.count == 0) return @"0";

	char countText[32];
	int countLength = snprintf(countText, sizeof(countText), "%llu", count);
	if (countLength <= 0 || (size_t)countLength >= sizeof(countText)) return nil;
	MADSQLiteDecimalBigNumber denominator = {0};
	if (!MADSQLiteDecimalBigFromDigits(countText, (size_t)countLength, &denominator) || denominator.count == 0) return nil;

	const NSInteger resultScale = 6;
	if (fractionDigits <= resultScale) {
		if (!MADSQLiteDecimalBigMultiplyPowerOfTen(&numerator, resultScale - fractionDigits)) return nil;
	} else {
		if (!MADSQLiteDecimalBigMultiplyPowerOfTen(&denominator, fractionDigits - resultScale)) return nil;
	}

	char numeratorDigits[160];
	MADSQLiteDecimalBigToString(&numerator, numeratorDigits, sizeof(numeratorDigits));
	size_t numeratorLength = strlen(numeratorDigits);

	MADSQLiteDecimalBigNumber quotient = {0};
	MADSQLiteDecimalBigNumber remainder = {0};
	for (size_t index = 0; index < numeratorLength; index++) {
		if (!MADSQLiteDecimalBigMultiplyAdd(&remainder, 10, (uint32_t)(numeratorDigits[index] - '0'))) return nil;
		uint32_t low = 0, high = 9;
		while (low < high) {
			uint32_t middle = (low + high + 1) / 2;
			MADSQLiteDecimalBigNumber product = {0};
			if (!MADSQLiteDecimalBigMultiplySmall(&denominator, middle, &product)) return nil;
			if (MADSQLiteDecimalBigCompare(&product, &remainder) <= 0) low = middle;
			else high = middle - 1;
		}
		MADSQLiteDecimalBigNumber product = {0};
		if (!MADSQLiteDecimalBigMultiplySmall(&denominator, low, &product)) return nil;
		MADSQLiteDecimalBigSubtract(&remainder, &product);
		if (!MADSQLiteDecimalBigMultiplyAdd(&quotient, 10, low)) return nil;
	}
	MADSQLiteDecimalBigNumber twiceRemainder = {0};
	if (!MADSQLiteDecimalBigMultiplySmall(&remainder, 2, &twiceRemainder)) return nil;
	if (MADSQLiteDecimalBigCompare(&twiceRemainder, &denominator) >= 0) {
		if (!MADSQLiteDecimalBigMultiplyAdd(&quotient, 1, 1)) return nil;
	}
	if (quotient.count == 0) return @"0";

	char quotientDigits[160];
	MADSQLiteDecimalBigToString(&quotient, quotientDigits, sizeof(quotientDigits));
	size_t quotientLength = strlen(quotientDigits);
	char integerPart[160];
	char fractionPart[16];
	size_t integerLength = 0;
	size_t fractionLength = 0;
	if (quotientLength <= (size_t)resultScale) {
		integerPart[integerLength++] = '0';
		size_t zeros = (size_t)resultScale - quotientLength;
		for (size_t index = 0; index < zeros; index++) fractionPart[fractionLength++] = '0';
		for (size_t index = 0; index < quotientLength; index++) fractionPart[fractionLength++] = quotientDigits[index];
	} else {
		size_t split = quotientLength - (size_t)resultScale;
		memcpy(integerPart, quotientDigits, split);
		integerLength = split;
		memcpy(fractionPart, quotientDigits + split, (size_t)resultScale);
		fractionLength = (size_t)resultScale;
	}
	while (fractionLength > 0 && fractionPart[fractionLength - 1] == '0') fractionLength--;
	char output[256];
	size_t outputLength = 0;
	if (negative) output[outputLength++] = '-';
	memcpy(output + outputLength, integerPart, integerLength);
	outputLength += integerLength;
	if (fractionLength > 0) {
		output[outputLength++] = '.';
		memcpy(output + outputLength, fractionPart, fractionLength);
		outputLength += fractionLength;
	}
	output[outputLength] = '\0';
	NSString *candidate = [NSString stringWithUTF8String:output];
	if (candidate == nil) return nil;
	return MADDecimalCanonicalString(candidate);
}

static void MADSQLiteDecimalAvgFinal(sqlite3_context *context) {
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_avg_final_calls);
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	MADSQLiteDecimalAccumulator *state = (__bridge_transfer MADSQLiteDecimalAccumulator *)(*slot);
	*slot = NULL;
	NSString *error = state->error;
	if (error.length > 0) {
		sqlite3_result_error(context, error.UTF8String, -1);
		return;
	}
	NSDecimalNumber *sum = state->sum;
	unsigned long long count = state->count;
	if (sum == nil || count == 0) {
		sqlite3_result_null(context);
		return;
	}
	NSString *text = MADSQLiteDecimalRoundedAverage(sum, count);
	if (text == nil) {
		sqlite3_result_error(context, "The exact decimal AVG result is not representable.", -1);
		return;
	}
	sqlite3_result_text(context, text.UTF8String, -1, SQLITE_TRANSIENT);
}

static void MADSQLiteDecimalMinMaxStep(sqlite3_context *context, int count, sqlite3_value **values) {
	if (count < 1) return;
	if (sqlite3_value_type(values[0]) == SQLITE_NULL) { MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_minmax_nulls); return; }
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_minmax_steps);
	MADSQLiteDecimalAccumulator *state = MADSQLiteDecimalAggregateState(context);
	if (state == nil || state->error != nil) return;
	NSString *canonical = nil;
	NSString *failure = nil;
	if (!MADSQLiteDecimalAggregateValue(values[0], &canonical, &failure)) {
		MADSQLiteDecimalAggregateFail(state, failure);
		return;
	}
	NSString *best = state->best;
	if (best == nil) {
		state->best = canonical;
		return;
	}
	BOOL wantMaximum = sqlite3_user_data(context) != NULL;
	NSComparisonResult order = MADDecimalStringCompare(canonical, best);
	if ((wantMaximum && order == NSOrderedDescending) ||
		(!wantMaximum && order == NSOrderedAscending)) {
		state->best = canonical;
	}
}

static void MADSQLiteDecimalMinMaxFinal(sqlite3_context *context) {
	MAD_AGGREGATE_DIAG_INC(MADDiag_decimal_minmax_final_calls);
	void **slot = sqlite3_aggregate_context(context, 0);
	if (slot == NULL || *slot == NULL) {
		sqlite3_result_null(context);
		return;
	}
	MADSQLiteDecimalAccumulator *state = (__bridge_transfer MADSQLiteDecimalAccumulator *)(*slot);
	*slot = NULL;
	NSString *error = state->error;
	if (error.length > 0) {
		sqlite3_result_error(context, error.UTF8String, -1);
		return;
	}
	NSString *best = state->best;
	if (best == nil) {
		sqlite3_result_null(context);
		return;
	}
	sqlite3_result_text(context, best.UTF8String, -1, SQLITE_TRANSIENT);
}

#ifdef MAD_MTDatabaseSqlite3_DEBUG
void sqliteLog(void *, const char*);
void sqliteLog(void *foo, const char* statement) {
	printf("=> %s\n", statement);
}
#endif

/// Polls a cancellation check on its own thread and interrupts the SQLite handle.
/// The shipped SQLite is built with SQLITE_OMIT_PROGRESS_CALLBACK, so the
/// thread-safe -sqlite3_interrupt: entry point is the available in-flight hook;
/// sqlite3_interrupt only signals the running VDBE, and stop joins the thread
/// before the handle is closed.
// SQLite destroys connection-attached functions only when the underlying
// sqlite3 handle is actually closed.  sqlite3_close_v2() returns SQLITE_OK
// immediately when statements, BLOB handles or backups still retain the handle,
// so the active-database registration must follow the connection's real
// lifetime rather than the wrapper method's return.  This token travels as the
// user-data pointer of a private function registered on every managed file
// connection; SQLite invokes its destructor at actual connection destruction
// (and also on a failed sqlite3_create_function_v2() registration).  The token
// keeps the registration alive until then and releases it exactly once.
@interface MADDatabaseSqlite3ActiveRegistration : NSObject
@property (nonatomic, copy, readonly) NSURL *databaseURL;
@end
@implementation MADDatabaseSqlite3ActiveRegistration
- (instancetype)initWithDatabaseURL:(NSURL *)databaseURL {
	if (self = [super init]) {
		_databaseURL = [databaseURL copy];
	}
	return self;
}
- (void)dealloc {
	if (_databaseURL != nil) {
		[MADPrivateStorage unregisterActiveDatabaseAtURL: _databaseURL];
	}
}
@end

static void MADDatabaseSqlite3ActiveRegistrationNoop(sqlite3_context *context, int argc, sqlite3_value **argv) {
	(void)argc;
	(void)argv;
	sqlite3_result_null(context);
}

static void MADDatabaseSqlite3ActiveRegistrationDestroyed(void *pointer) {
	if (pointer == NULL) return;
	@autoreleasepool {
		MADDatabaseSqlite3ActiveRegistration *registration =
			(__bridge_transfer MADDatabaseSqlite3ActiveRegistration *)pointer;
		(void)registration;
	}
}

// The caller has already registered `databaseURL` as active.  On return with
// *outConsumed == YES, ownership of that registration has transferred to
// SQLite (even when registration failed, because sqlite3_create_function_v2()
// invokes the destructor on failure); the caller must not unregister it again.
static BOOL MADDatabaseSqlite3AttachActiveRegistration(sqlite3 *database,
													 NSURL *databaseURL,
													 BOOL *outConsumed) {
	if (outConsumed != NULL) *outConsumed = NO;
	if (database == NULL || databaseURL == nil) return NO;
	MADDatabaseSqlite3ActiveRegistration *registration =
		[[MADDatabaseSqlite3ActiveRegistration alloc] initWithDatabaseURL:databaseURL];
	if (registration == nil) return NO;
	void *pointer = (__bridge_retained void *)registration;
	if (outConsumed != NULL) *outConsumed = YES;
	int result = sqlite3_create_function_v2(database,
											 "__mad_active_database_registration__",
											 0,
											 SQLITE_UTF8,
											 pointer,
											 MADDatabaseSqlite3ActiveRegistrationNoop,
											 NULL,
											 NULL,
											 MADDatabaseSqlite3ActiveRegistrationDestroyed);
	if (result != SQLITE_OK) {
		os_log_error(GetSqlite3Log(), "Error: could not register active-database lifetime tracker (%d).", result);
		return NO;
	}
	return YES;
}

// Verified-result connections reserve an admission from the live owner before
// SQLite sees a URI.  The admission must stay held until SQLite actually
// destroys the connection, so the same SQLite function-destructor mechanism
// tracks deferred close_v2 lifetime (including outstanding stepped statements).
@interface MADDatabaseSqlite3VerifiedAdmissionToken : NSObject
@property (nonatomic, strong, readonly) id<MADVerifiedConnectionAdmission> admission;
@end
@implementation MADDatabaseSqlite3VerifiedAdmissionToken
- (instancetype)initWithAdmission:(id<MADVerifiedConnectionAdmission>)admission {
	if (self = [super init]) {
		_admission = admission;
	}
	return self;
}
- (void)dealloc {
	[_admission admissionDidDestroy];
}
@end

static void MADDatabaseSqlite3VerifiedAdmissionNoop(sqlite3_context *context, int argc, sqlite3_value **argv) {
	(void)argc;
	(void)argv;
	sqlite3_result_null(context);
}

static void MADDatabaseSqlite3VerifiedAdmissionDestroyed(void *pointer) {
	if (pointer == NULL) return;
	@autoreleasepool {
		MADDatabaseSqlite3VerifiedAdmissionToken *token =
			(__bridge_transfer MADDatabaseSqlite3VerifiedAdmissionToken *)pointer;
		(void)token;
	}
}

// The admission's lifetime is transferred to SQLite; on failure
// sqlite3_create_function_v2() invokes the destructor itself.
static BOOL MADDatabaseSqlite3AttachVerifiedAdmission(sqlite3 *database,
													  id<MADVerifiedConnectionAdmission> admission,
													  BOOL *outConsumed) {
	if (outConsumed != NULL) *outConsumed = NO;
	if (database == NULL || admission == nil) return NO;
	MADDatabaseSqlite3VerifiedAdmissionToken *token =
		[[MADDatabaseSqlite3VerifiedAdmissionToken alloc] initWithAdmission: admission];
	if (token == nil) return NO;
	void *pointer = (__bridge_retained void *)token;
	if (outConsumed != NULL) *outConsumed = YES;
	int result = sqlite3_create_function_v2(database,
											 "__mad_verified_connection_lifetime__",
											 0,
											 SQLITE_UTF8,
											 pointer,
											 MADDatabaseSqlite3VerifiedAdmissionNoop,
											 NULL,
											 NULL,
											 MADDatabaseSqlite3VerifiedAdmissionDestroyed);
	if (result != SQLITE_OK) {
		os_log_error(GetSqlite3Log(), "Error: could not attach verified connection lifetime tracker (%d).", result);
		return NO;
	}
	return YES;
}

// Close the wrapper's handle without ever finalizing statements owned by other
// live consumers.  sqlite3_close() reports SQLITE_BUSY while any statement,
// BLOB handle or backup still retains the connection; sqlite3_close_v2() then
// marks it a zombie so SQLite itself closes it when the last resource is
// released.  The attached registration token releases the active-database
// registration at that actual close.  A non-BUSY close error leaves the handle
// owned by the caller so a retry remains possible.
static BOOL MADDatabaseSqlite3CloseHandle(sqlite3 **slot, NSString *path) {
	if (slot == NULL || *slot == NULL) return YES;
	sqlite3 *database = *slot;
	int closeResult = sqlite3_close(database);
	if (closeResult == SQLITE_BUSY) {
		int deferredResult = sqlite3_close_v2(database);
		if (deferredResult == SQLITE_OK) {
			os_log_debug(GetSqlite3Log(), "Deferred SQLite close while resources remain outstanding: %@", path ?: @"");
			*slot = NULL;
			return YES;
		}
		os_log_error(GetSqlite3Log(), "Error: sqlite3_close_v2 failed (%d) after SQLITE_BUSY: %@", deferredResult, path ?: @"");
		return NO;
	}
	if (closeResult != SQLITE_OK) {
		os_log_error(GetSqlite3Log(), "Error: sqlite3_close failed (%d): %@", closeResult, path ?: @"");
		return NO;
	}
	*slot = NULL;
	return YES;
}

// Finalize only the statement owned by this wrapper.  The two SQLite calls are
// evaluated sequentially (SQLITE_OK is zero, so never combine them with &&).
// sqlite3_finalize() is called even when clearing bindings reports an error.
static void MADDatabaseSqlite3FinalizeOwnedBulkStatement(sqlite3_stmt **slot) {
	if (slot == NULL || *slot == NULL) return;
	sqlite3_stmt *statement = *slot;
	*slot = NULL;
	int clearResult = sqlite3_clear_bindings(statement);
	if (clearResult != SQLITE_OK) {
		os_log_error(GetSqlite3Log(), "Error: failed to clear bulk statement bindings (%d).", clearResult);
	}
	int finalizeResult = sqlite3_finalize(statement);
	if (finalizeResult != SQLITE_OK) {
		os_log_error(GetSqlite3Log(), "Error: failed to finalize bulk statement (%d).", finalizeResult);
	}
}

@interface MADDatabaseSqlite3InterruptMonitor : NSObject {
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

@implementation MADDatabaseSqlite3InterruptMonitor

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
	// The interrupt must be armed before the statement starts: a detached
	// thread may not be scheduled immediately, and an unstarted monitor used to
	// leave a long sqlite3_step running until the statement finished naturally.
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

@interface MADDatabaseSqlite3 ()

@property (nonatomic, strong) MADDatabaseConnection <MADDatabaseConnectionsPropertiesURL> *databaseConnection;
- (BOOL)queryCancellationRequested;
- (BOOL)startQueryCancellationMonitor;
- (void)stopQueryCancellationMonitor;

@end

/// Reads the precision and scale SQLite keeps in a declared type such as
/// `NUMERIC(10,2)` or `NVARCHAR(70)`.  SQLite does not enforce them, but they are
/// what the author declared, and the report formatter uses the scale to decide how
/// many fraction digits a decimal value prints with.  A type with no parenthesized
/// arguments leaves both zero.
static void MADDatabaseSqlite3ParseTypeWidthScale(NSString *typeText, int64_t *outWidth, int16_t *outDecimals) {
	if (outWidth != NULL) *outWidth = 0;
	if (outDecimals != NULL) *outDecimals = 0;
	if (typeText.length == 0) return;
	NSRange open = [typeText rangeOfString:@"("];
	if (open.location == NSNotFound) return;
	NSRange close = [typeText rangeOfString:@")"
								   options:0
									 range:NSMakeRange(open.location + 1, typeText.length - open.location - 1)];
	if (close.location == NSNotFound) return;
	NSString *inside = [typeText substringWithRange:NSMakeRange(open.location + 1,
																close.location - open.location - 1)];
	NSArray<NSString *> *parts = [inside componentsSeparatedByString:@","];
	if (outWidth != NULL && parts.count > 0) {
		*outWidth = MAX((int64_t)0, (int64_t)parts[0].integerValue);
	}
	if (outDecimals != NULL && parts.count > 1) {
		NSInteger scale = parts[1].integerValue;
		if (scale < 0) scale = 0;
		if (scale > INT16_MAX) scale = INT16_MAX;
		*outDecimals = (int16_t)scale;
	}
}

@implementation MADDatabaseSqlite3 {
	BOOL _isOpen;
	sqlite3_stmt *_bulkStatement;
	BOOL (^_queryCancellationCheck)(void);
	MADDatabaseSqlite3InterruptMonitor *_queryCancellationMonitor;
}

@dynamic databaseConnection;

+ (NSString *)imageIconName {
	return @"MADImageSqlite3";
}

+ (NSString *)driverName {
	return @"Sqlite 3";
}

//Converting native type to affinity type
// using http://www.sqlite.org/datatype3.html

+ (MADDataType)dataTypeForNativeType:(NSString *)nativeType {
	
	NSString *lowerCaseString = nativeType.lowercaseString;
	// The cache declares exact decimal columns as "TEXT COLLATE MAD_DECIMAL" so
	// SQLite keeps their text affinity; they are Decimal, not String.
	if (lowerCaseString.length > 0 && [lowerCaseString rangeOfString:@"mad_decimal"].location != NSNotFound) {
		return MADDataTypeDecimal;
	}
	
	BOOL isInteger = [lowerCaseString rangeOfString:@"int"].location != NSNotFound;
	BOOL isText = NO;
	BOOL isNone = NO;
	BOOL isReal = NO;
	if (!isInteger) {
		isText = [lowerCaseString rangeOfString:@"char"].location != NSNotFound ||
					[lowerCaseString rangeOfString:@"clob"].location != NSNotFound ||
					[lowerCaseString rangeOfString:@"text"].location != NSNotFound;
		if (!isText) {
			isNone = lowerCaseString.length == 0 ||
						[lowerCaseString rangeOfString:@"blob"].location != NSNotFound;
			
			if (!isNone) {
				isReal = [lowerCaseString rangeOfString:@"real"].location != NSNotFound ||
					[lowerCaseString rangeOfString:@"floa"].location != NSNotFound ||
					[lowerCaseString rangeOfString:@"doub"].location != NSNotFound;
			}

		}
	}
	
	MADDataType result;
	if (isInteger) {
		result = MADDataTypeInteger;
	} else if (isText) {
		result = MADDataTypeString;
	} else if (isNone) {
		result = MADDataTypeBlob;
	} else if (isReal) {
		result = MADDataTypeDouble;
	} else {
		result = MADDataTypeNumber;
	}
	return result;
}

+ (MADDataType)dataTypeForAffentyType:(int)affentyType {
	switch (affentyType) {
		case SQLITE_INTEGER: return MADDataTypeInteger;
		case SQLITE_FLOAT: return MADDataTypeDouble;
		case SQLITE_BLOB: return MADDataTypeBlob;
		case SQLITE_NULL: case SQLITE3_TEXT: default: return MADDataTypeString;
	}
}

+ (NSString *)collationForColumnType:(MADDataType)columnType {
	if (columnType == MADDataTypeDecimal) {
		return @"COLLATE MAD_DECIMAL";
	}
	NSString *nativeTypeDescription = [MADDatabaseSqlite3 sqlite3NativeType:columnType];
	if ([nativeTypeDescription isEqualToString:@"TEXT"]) {
		return @"COLLATE LSASC";
	}
	return nil;
}

+ (NSString *)sortDescriptionForColumnType:(MADDataType)columnType
								 ascending:(BOOL)ascending {
	NSString *collation = [MADDatabaseSqlite3 collationForColumnType:columnType];
	if (collation != nil) {
		return [NSString stringWithFormat:@"%@ %@", collation, ascending ? @"ASC" : @"DESC"];
	}
	return ascending ? @"ASC" : @"DESC";
}

+ (MADDataType)dataTypeForNativeTypeNumeric:(MADDataType)dataType {
	MADDataType result;
	switch (dataType) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum:
			result = MADDataTypeInteger;
			break;
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeGeometry:
			result = MADDataTypeString;
			break;
		case MADDataTypeImage:
		case MADDataTypeBlob: {
			
			result = MADDataTypeBlob;
			break;
		}
		case MADDataTypeFloat:
			result = MADDataTypeFloat;
			break;
		case MADDataTypeDouble:
			result = MADDataTypeDouble;
			break;
		case MADDataTypeDecimal:
		case MADDataTypeNumber:
			result = MADDataTypeDecimal;
			break;
		case MADDataTypeUnknown:
		default:
			result = MADDataTypeString;
			break;
	}
	return result;
}

- (void *)databaseHandle {
	return _database;
}

- (instancetype)init {
	if (self = [super init]) {
		_database = NULL;
		_bulkStatement = NULL;
		_isOpen = NO;
	}
	return self;
}

- (BOOL)queryCancellationRequested {
	BOOL (^check)(void) = _queryCancellationCheck;
	return check != nil && check();
}

- (BOOL)startQueryCancellationMonitor {
	[self stopQueryCancellationMonitor];
	if (_database == NULL || _queryCancellationCheck == nil) return YES;
	__weak MADDatabaseSqlite3 *weakSelf = self;
	_queryCancellationMonitor = [[MADDatabaseSqlite3InterruptMonitor alloc] initWithHandle: (sqlite3 *)_database
																					check: ^BOOL {
		MADDatabaseSqlite3 *strongSelf = weakSelf;
		return strongSelf != nil && [strongSelf queryCancellationRequested];
	}];
	if (![_queryCancellationMonitor start]) {
		_queryCancellationMonitor = nil;
		return NO;
	}
	return YES;
}

- (void)stopQueryCancellationMonitor {
	if (_queryCancellationMonitor != nil) {
		[_queryCancellationMonitor stop];
		_queryCancellationMonitor = nil;
	}
}

- (void)setQueryCancellationCheck:(nullable BOOL (^)(void))check {
	[self stopQueryCancellationMonitor];
	_queryCancellationCheck = [check copy];
	if (_database != NULL && _queryCancellationCheck != nil) {
		if (![self startQueryCancellationMonitor]) {
			os_log_error(GetSqlite3Log(), "Error: the query cancellation monitor could not be started.");
		}
	}
}


- (void)openDatabase {
	[self openDatabaseWithFlags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE |
									SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX];
}

- (BOOL)openDatabaseReadOnlyWithError:(NSError * __autoreleasing *)outError {
	return [self openDatabaseWithFlags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX error: outError];
}

- (BOOL)openDatabaseWithFlags:(int)flags error:(NSError * __autoreleasing *)outError {
	if (_isOpen && _database != NULL) {
		return YES;
	}
	if (_database != NULL) {
		// A previous close reported a non-BUSY error and retained the handle for
		// a later retry.  Never overwrite that owned handle with a fresh open.
		NSString *pendingPath = self.databaseConnection.databaseUrl.path;
		if (!MADDatabaseSqlite3CloseHandle(&_database, pendingPath)) {
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSFilePathErrorKey: pendingPath ?: @"",
			}];
			os_log_error(GetSqlite3Log(), "Error: %@", error);
			if (outError != NULL) {
				*outError = error;
			}
			return NO;
		}
		_isOpen = NO;
	}
	NSString *pathString = self.databaseConnection.databaseUrl.path;
	if (pathString.length == 0) {
		NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorFileNotFound
										 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"Database file could not be found.", @"Database file could not be found."),
			NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"No SQLite database file path is configured for this report.", @"No SQLite database file path is configured for this report."),
		}];
		os_log_error(GetSqlite3Log(), "Error: %@", error);
		if (outError != NULL) {
			*outError = error;
		}
		return NO;
	}

	id<MADVerifiedConnectionBinding> verifiedBinding = nil;
	if ([self.databaseConnection isKindOfClass:[MADDatabaseConnectionSqlite3 class]]) {
		verifiedBinding = ((MADDatabaseConnectionSqlite3 *)self.databaseConnection).verifiedBinding;
	}
	id<MADVerifiedConnectionAdmission> verifiedAdmission = nil;
	if (verifiedBinding != nil) {
		NSError *admissionError = nil;
		verifiedAdmission = [verifiedBinding admitWithError:&admissionError];
		if (verifiedAdmission == nil) {
			NSString *reason = admissionError.localizedDescription ?: @"The verified result connection admission was refused.";
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: pathString,
				NSUnderlyingErrorKey: admissionError ?: (id)[NSNull null],
			}];
			os_log_error(GetSqlite3Log(), "Error: %@", error);
			if (outError != NULL) *outError = error;
			return NO;
		}
		pathString = verifiedAdmission.boundDatabaseURL.path ?: pathString;
		MADVerifiedRowAccessRunTestInterlock(@"verified_open_after_admission");
		NSError *preOpenValidationError = nil;
		if (![verifiedAdmission admissionValidateBeforeOpenWithError:&preOpenValidationError]) {
			[verifiedAdmission admissionDidFail];
			NSString *reason = preOpenValidationError.localizedDescription ?: @"The verified result connection admission is no longer valid.";
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: pathString,
				NSUnderlyingErrorKey: preOpenValidationError ?: (id)[NSNull null],
			}];
			os_log_error(GetSqlite3Log(), "Error: %@", error);
			if (outError != NULL) *outError = error;
			return NO;
		}
		if (MADVerifiedRowAccessConsumeForcedVerifiedOpenFailure()) {
			[verifiedAdmission admissionDidFail];
			NSString *reason = @"The verified SQLite connection open failed.";
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: pathString,
			}];
			if (outError != NULL) *outError = error;
			return NO;
		}
	}
	NSURL *databaseURL = verifiedAdmission != nil ? verifiedAdmission.boundDatabaseURL : self.databaseConnection.databaseUrl;
	BOOL tracksActiveDatabase = verifiedAdmission == nil && pathString.length > 0 &&
		![pathString isEqualToString: @":memory:"] &&
		![pathString hasPrefix: @":"] &&
		![pathString hasPrefix: @"file:"] &&
		databaseURL != nil;
	BOOL registeredActiveDatabase = NO;
	if (tracksActiveDatabase) {
		NSError *registrationError = nil;
		if (![MADPrivateStorage registerActiveDatabaseAtURL: databaseURL error: &registrationError]) {
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: registrationError.localizedDescription ?: @"The database is in use by a verified result.",
				NSFilePathErrorKey: pathString,
				NSUnderlyingErrorKey: registrationError ?: (id)[NSNull null],
			}];
			os_log_error(GetSqlite3Log(), "Error: %@", error);
			if (outError != NULL) *outError = error;
			return NO;
		}
		registeredActiveDatabase = YES;
	}
	if (verifiedAdmission != nil) {
		MADVerifiedRowAccessRunTestInterlock(@"verified_sqlite_open");
	}
	NSString *openFilename = verifiedAdmission != nil ? verifiedAdmission.sqliteFilename : pathString;
	const char *path = MADFileSystemSQLitePath(openFilename);
	int openFlags = verifiedAdmission != nil
		? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI)
		: flags;
	int sqlite3_open = sqlite3_open_v2(path, ((struct sqlite3 **)&_database), openFlags, NULL);
	BOOL databaseOpen = (sqlite3_open == SQLITE_OK && _database != NULL);
	if (!databaseOpen && verifiedAdmission != nil) {
		[verifiedAdmission admissionDidFail];
	}
	BOOL verificationAdmissionConsumed = NO;
	if (databaseOpen && verifiedAdmission != nil) {
		if (!MADDatabaseSqlite3AttachVerifiedAdmission((sqlite3 *)_database, verifiedAdmission, &verificationAdmissionConsumed)) {
			[verifiedAdmission admissionDidFail];
			databaseOpen = NO;
		} else if (![verifiedAdmission admissionDidOpen]) {
			databaseOpen = NO;
		}
	}
	BOOL registrationConsumed = NO;
	if (databaseOpen && tracksActiveDatabase) {
		if (!MADDatabaseSqlite3AttachActiveRegistration((sqlite3 *)_database, databaseURL, &registrationConsumed)) {
			databaseOpen = NO;
		}
	}
	if (databaseOpen) {
		databaseOpen = sqlite3_extended_result_codes((struct sqlite3 *)_database, YES) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to extend result codes: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_collation_v2((struct sqlite3 *)_database, "LSASC",
									SQLITE_UTF8, (struct sqlite3 *)_database,
									compare_string_utf8_localized_asc_collation, NULL) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create collation: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_collation_v2((struct sqlite3 *)_database, "MAD_DECIMAL",
									SQLITE_UTF8, NULL,
									compare_decimal_collation, NULL) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create decimal collation: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_function((struct sqlite3 *)_database, "mad_decimal_sum", 1,
									SQLITE_UTF8, NULL, NULL,
									MADSQLiteDecimalSumStep, MADSQLiteDecimalSumFinal) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create mad_decimal_sum: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_function((struct sqlite3 *)_database, "mad_decimal_avg", 1,
									SQLITE_UTF8, NULL, NULL,
									MADSQLiteDecimalSumStep, MADSQLiteDecimalAvgFinal) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create mad_decimal_avg: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_function((struct sqlite3 *)_database, "mad_decimal_min", 1,
									SQLITE_UTF8, (void *)0, NULL,
									MADSQLiteDecimalMinMaxStep, MADSQLiteDecimalMinMaxFinal) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create mad_decimal_min: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_function((struct sqlite3 *)_database, "mad_decimal_max", 1,
									SQLITE_UTF8, (void *)1, NULL,
									MADSQLiteDecimalMinMaxStep, MADSQLiteDecimalMinMaxFinal) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create mad_decimal_max: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		databaseOpen = sqlite3_create_function((struct sqlite3 *)_database, "mad_decimal_compare", 2,
									SQLITE_UTF8, NULL, MADSQLiteDecimalCompareFunc, NULL, NULL) == SQLITE_OK;
		NSAssert(databaseOpen, @"Error: failed to create mad_decimal_compare: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg((struct sqlite3 *)_database));
		
#ifdef MAD_MTDatabaseSqlite3_DEBUG
#warning Tracing enabled
		sqlite3_trace((struct sqlite3 *)_database, sqliteLog, NULL);
#endif
		if (![self startQueryCancellationMonitor]) {
			if (_database != NULL) {
				MADDatabaseSqlite3CloseHandle(&_database, pathString);
			}
			_isOpen = NO;
			NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorConnectFailed
											 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The query cancellation monitor could not be started.", @"The query cancellation monitor could not be started."),
				NSFilePathErrorKey: pathString,
			}];
			os_log_error(GetSqlite3Log(), "Error: %@", error);
			if (outError != NULL) {
				*outError = error;
			}
			return NO;
		}
		_isOpen = YES;
		return YES;
	} else {
		const char *errStr = _database != NULL ? sqlite3_errmsg((struct sqlite3 *)_database) : "unable to open database file";
		NSString *failureReason = [NSString stringWithFormat:@"%s (%@)", errStr ?: "unable to open database file", pathString];
		if (_database != NULL) {
			MADDatabaseSqlite3CloseHandle(&_database, pathString);
		}
		_isOpen = NO;
		if (verifiedAdmission != nil && !verificationAdmissionConsumed) {
			[verifiedAdmission admissionDidFail];
		}
		if (registeredActiveDatabase && !registrationConsumed) {
			[MADPrivateStorage unregisterActiveDatabaseAtURL: databaseURL];
		}
		NSError *error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorConnectFailed
										 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
			NSLocalizedFailureReasonErrorKey: failureReason,
			NSFilePathErrorKey: pathString,
		}];
		os_log_error(GetSqlite3Log(), "Error: %@", error);
		if (outError != NULL) {
			*outError = error;
		}
		return NO;
	}
}

- (void)openDatabaseWithFlags:(int)flags {
	[self openDatabaseWithFlags:flags error:NULL];
}

- (void)closeDatabaseConnectionIfOpen {
	MADDatabaseSqlite3FinalizeOwnedBulkStatement(&_bulkStatement);
	if (_database != NULL) {
		[self stopQueryCancellationMonitor];
		NSString *path = self.databaseConnection.databaseUrl.path;
		if (MADDatabaseSqlite3CloseHandle(&_database, path)) {
			_isOpen = NO;
		} else if (_queryCancellationCheck != nil) {
			// The handle remains owned and registered for a later retry.
			(void)[self startQueryCancellationMonitor];
		}
	} else {
		_isOpen = NO;
	}
}

/// SQLite owns one connection in this object, and `-executeSQL:`/`-connectWithConnection:`
/// reopen it on demand, so closing after a query is safe.  This is what the composed
/// refresh relies on after each leaf: without it the source file stays open until the
/// plan deallocs, which locks the file on Windows and keeps the handle alive elsewhere.
/// Idempotent: a second close sees no database and does nothing.
- (void)closeConnection:(id)__unused process {
	[self closeDatabaseConnectionIfOpen];
}

- (void)dealloc {
	MADDatabaseSqlite3FinalizeOwnedBulkStatement(&_bulkStatement);
	if (_database != NULL) {
		[self stopQueryCancellationMonitor];
		sqlite3 *handle = _database;
		_database = NULL;
		int closeResult = sqlite3_close(handle);
		if (closeResult == SQLITE_BUSY) {
			int deferredResult = sqlite3_close_v2(handle);
			if (deferredResult != SQLITE_OK) {
				os_log_error(GetSqlite3Log(), "Error: sqlite3_close_v2 failed (%d) during dealloc; active registration remains until the connection closes.", deferredResult);
			}
		} else if (closeResult != SQLITE_OK) {
			os_log_error(GetSqlite3Log(), "Error: sqlite3_close failed (%d) during dealloc.", closeResult);
		}
		// The SQLite function destructor releases the active-database
		// registration when the connection is actually destroyed.
	}
}

- (id)connectWithConnection:(MADDatabaseConnection *)connection
				 credentals:(MADCredential *__unused)credentals
			connectionError:(NSError * __autoreleasing *)error {
	if (connection != nil && [connection conformsToProtocol:@protocol(MADDatabaseConnectionsPropertiesURL)]) {
		NSURL *newURL = ((MADDatabaseConnection <MADDatabaseConnectionsPropertiesURL> *)connection).databaseUrl;
		NSURL *curURL = self.databaseConnection.databaseUrl;
		if (curURL == nil || (newURL != nil && ![curURL isEqual:newURL])) {
			[self closeDatabaseConnectionIfOpen];
		}
		self.databaseConnection = (MADDatabaseConnection <MADDatabaseConnectionsPropertiesURL> *)connection;
	}

	NSString *filePath = self.databaseConnection.databaseUrl.path;
	// A configured SQLite source is user property (BUG-112): inspecting it
	// never removes, truncates, recreates or replaces it, and metadata
	// failures are reported instead of being mistaken for an empty file.
	unsigned long long sourceByteLength = 0;
	NSString *metadataFailure = nil;
	MADSQLiteSourceFileState sourceState = MADSQLiteInspectSourceFile(filePath, &sourceByteLength, &metadataFailure);
	if (sourceState != MADSQLiteSourceFileStateReadable) {
		[self closeDatabaseConnectionIfOpen];
		NSError *sourceError = nil;
		if (sourceState == MADSQLiteSourceFileStateMissing) {
			NSString *fileName = filePath.lastPathComponent.length > 0 ? filePath.lastPathComponent : @"SQLite database";
			NSString *desc = [NSString stringWithFormat:@"Database file “%@” could not be found.", fileName];
			NSString *reason = filePath.length > 0
				? [NSString stringWithFormat:@"No SQLite database file exists at %@.", filePath]
				: @"No SQLite database file path is configured for this report.";
			sourceError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												code:MADDatabaseSqlite3ErrorFileNotFound
											userInfo:@{
				NSLocalizedDescriptionKey: desc,
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: filePath ?: @"",
			}];
		} else if (sourceState == MADSQLiteSourceFileStateEmpty) {
			NSString *fileName = filePath.lastPathComponent.length > 0 ? filePath.lastPathComponent : @"SQLite database";
			NSString *desc = [NSString stringWithFormat:@"Database file “%@” is empty.", fileName];
			NSString *reason = [NSString stringWithFormat:@"The SQLite database file at %@ is 0 bytes long; the file was left in place.", filePath];
			sourceError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												code:MADDatabaseSqlite3ErrorFileEmpty
											userInfo:@{
				NSLocalizedDescriptionKey: desc,
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: filePath ?: @"",
			}];
		} else {
			NSString *reason = nil;
			if (sourceState == MADSQLiteSourceFileStateNotRegular) {
				reason = filePath.length > 0
					? [NSString stringWithFormat:@"The SQLite source path %@ is not a regular file.", filePath]
					: @"The SQLite source path is not a regular file.";
			} else {
				reason = filePath.length > 0
					? [NSString stringWithFormat:@"The metadata of the SQLite source file at %@ could not be read%@.", filePath,
						metadataFailure.length > 0 ? [NSString stringWithFormat:@" (%@)", metadataFailure] : @""]
					: @"The metadata of the SQLite source file could not be read.";
			}
			sourceError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												code:MADDatabaseSqlite3ErrorConnectFailed
											userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Connect Failed", @"Connect Failed"),
				NSLocalizedFailureReasonErrorKey: reason,
				NSFilePathErrorKey: filePath ?: @"",
			}];
		}
		os_log_error(GetSqlite3Log(), "Error: %@", sourceError);
		if (error != NULL) {
			*error = sourceError;
		}
		return nil;
	}

	NSError *openErr = nil;
	BOOL opened = [self openDatabaseWithFlags:(SQLITE_OPEN_READWRITE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
										error:&openErr];
	if (!opened) {
		openErr = nil;
		opened = [self openDatabaseWithFlags:(SQLITE_OPEN_READONLY | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
									   error:&openErr];
	}
	if (!opened) {
		if (error != NULL) {
			*error = openErr;
		}
		return nil;
	}

	// The open handle lives on the driver; the callers that take a connection
	// object (the create-document chain among them) treat a nil return as a
	// failed connection, so hand back the driver itself as the handle.
	return self;
}

- (BOOL)ensureConnectedWithError:(NSError * __autoreleasing *)error {
	if (_isOpen && _database != NULL) {
		return YES;
	}
	return [self connectWithConnection:self.databaseConnection credentals:nil connectionError:error] != nil;
}

- (BOOL)tableExist:(NSString *)tablename {
	if (![self ensureConnectedWithError:NULL]) {
		return NO;
	}
	BOOL exist = NO;
	sqlite3_stmt *statement = NULL;
	const char *queryc = "SELECT count(tbl_name) FROM sqlite_master WHERE type = 'table' AND name = ?;";
	if (sqlite3_prepare_v2(_database, queryc, -1, &statement, NULL) == SQLITE_OK) {
		const char *t = tablename.UTF8String;
		int bind_result = sqlite3_bind_text(statement, 1, t, (int)strlen(t), SQLITE_STATIC);
		NSAssert(bind_result == SQLITE_OK, @"Error: '%s, %s'.", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
		if (sqlite3_step(statement) == SQLITE_ROW) {
			exist = sqlite3_column_int(statement, 0) == 1;
		}
	}
	sqlite3_clear_bindings(statement);
	sqlite3_finalize(statement);
	return exist;
}

- (void)getTables:(void (^)(BOOL success, NSError *error, NSArray <MADDatabaseTable *> *tables))completion {
	NSError *connErr = nil;
	if (![self ensureConnectedWithError:&connErr]) {
		if (completion) completion(NO, connErr, @[]);
		return;
	}
	NSMutableArray <MADDatabaseTable *> *result = [[NSMutableArray alloc] init];
	BOOL success = NO;
	sqlite3_stmt *statement = NULL;
	NSString *queryStart = @"SELECT tbl_name FROM main.sqlite_master WHERE type IN ('table','view');";
	char *sql = sqlite3_mprintf("%s", queryStart.UTF8String);

	if (sqlite3_prepare_v2(_database, sql, -1, &statement, NULL) == SQLITE_OK) {
		success = YES;
		while (sqlite3_step(statement) == SQLITE_ROW) {
			
			const unsigned char *resultString = sqlite3_column_text(statement, 0);
			NSString *tableName = @((char *)resultString);
			
			MADDatabaseTable *databaseTable;
			databaseTable = [[MADDatabaseTable alloc] initWithTableName: tableName];
			[result addObject:databaseTable];
		}
	}
	sqlite3_finalize(statement);
	sqlite3_free(sql);
	completion(success, nil, result);
}

static void MADSqlite3LogMalformedBinding(MADDatabaseDataBinding *databinding, NSError *error) {
	os_log_error(GetSqlite3Log(), "%s: refusing to bind column %lu: %@",
				 __PRETTY_FUNCTION__, (unsigned long)databinding.columnNumber,
				 error.localizedFailureReason ?: error.localizedDescription);
}

//  Binding is where a column's declared MADDataType becomes a storage class.
//  MADDatabaseDataBinding validates canonical values and defines the one class
//  per resolved type (number -> NSNumber, string/epoch -> NSString or finite
//  NSNumber, blob -> NSData, decimal -> canonical text or recognized non-finite
//  text, null -> nil/NSNull).  A binding that bypasses those validating
//  initializers is refused in both Debug and Release before any sqlite3_bind
//  call: never a fabricated SQL NULL and never an assertion-only guard.
- (BOOL)bindStatement:(void ** /* sqlite3_stmt ** */)statement withBindings:(MADDatabaseDataBinding *)databinding {
	if (databinding == nil) {
		os_log_error(GetSqlite3Log(), "%s: refusing to bind a missing binding", __PRETTY_FUNCTION__);
		return NO;
	}
	NSError *validationError = [databinding canonicalValidationError];
	if (validationError != nil) {
		MADSqlite3LogMalformedBinding(databinding, validationError);
		return NO;
	}
	id value = databinding.value;
	if (value == nil || [value isKindOfClass:[NSNull class]]) {
		int sqlite3_bind_result = sqlite3_bind_null(*statement, (int)databinding.columnNumber);
		if (sqlite3_bind_result != SQLITE_OK) {
			os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
		}
		return sqlite3_bind_result == SQLITE_OK;
	}
	switch (databinding.datatype) {
		case MADDataTypeBlob: {
			if ([value isKindOfClass:[NSData class]]) {
				NSData *data = (NSData *)value;
				NSUInteger length = data.length;
				if (length > (NSUInteger)INT_MAX) return NO;
				const void *bytes = length > 0 ? data.bytes : NULL;
				if (length > 0 && bytes == NULL) return NO;
				const void *safeBytes = length > 0 ? bytes : (const void *)"";
				int sqlite3_bind_result = sqlite3_bind_blob(*statement, (int)databinding.columnNumber,
														   safeBytes, (int)length, SQLITE_TRANSIENT);
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			}
			break;
		}
		case MADDataTypeInteger: {
			if ([value isKindOfClass:[NSNumber class]]) {
				int sqlite3_bind_result = sqlite3_bind_int64(*statement, (int)databinding.columnNumber, ((NSNumber *)value).longLongValue);
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			}
			break;
		}
		case MADDataTypeDecimal: {
			if ([value isKindOfClass:[NSString class]]) {
				int sqlite3_bind_result = MADSQLiteBindUTF8Text(*statement, (int)databinding.columnNumber,
															   (NSString *)value);
				if (sqlite3_bind_result < 0) return NO;
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			}
			break;
		}
		case MADDataTypeString: {
			if ([value isKindOfClass:[NSString class]]) {
				int sqlite3_bind_result = MADSQLiteBindUTF8Text(*statement, (int)databinding.columnNumber,
															   (NSString *)value);
				if (sqlite3_bind_result < 0) return NO;
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			} else if ([value isKindOfClass:[NSNumber class]]) {
				double epoch = ((NSNumber *)value).doubleValue;
				if (!isfinite(epoch)) return NO;
				int sqlite3_bind_result = sqlite3_bind_double(*statement, (int)databinding.columnNumber, epoch);
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			}
			break;
		}
		case MADDataTypeFloat:
		case MADDataTypeDouble: {
			if ([value isKindOfClass:[NSNumber class]]) {
				double numeric = ((NSNumber *)value).doubleValue;
				if (!isfinite(numeric)) return NO;
				int sqlite3_bind_result = sqlite3_bind_double(*statement, (int)databinding.columnNumber, numeric);
				if (sqlite3_bind_result != SQLITE_OK) {
					os_log_error(GetSqlite3Log(), "%s Error: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				}
				return sqlite3_bind_result == SQLITE_OK;
			}
			break;
		}
		case MADDataTypeNull: {
			// canonicalValidationError allows only nil/NSNull here; handled above.
			break;
		}
		default:
			break;
	}
	NSError *unexpected = [databinding canonicalValidationError];
	if (unexpected != nil) {
		MADSqlite3LogMalformedBinding(databinding, unexpected);
	} else {
		os_log_error(GetSqlite3Log(), "%s: refusing to bind column %lu: value cannot be bound as %@",
					 __PRETTY_FUNCTION__, (unsigned long)databinding.columnNumber,
					 NSStringFromMADDataType(databinding.datatype));
	}
	return NO;
}
- (void)executeQueryWithSql:(NSString *)queryString
		queryBinaryBindings:(NSArray *)queryBinaryBindings
			 queryFieldKeys:(NSArray *)queryFieldKeys
			 transactionSet:(BOOL)queryPartOfTransactionSet {
	BOOL success = YES;

	if (queryString.length > 0) {
		
		sqlite3_stmt *statement = NULL;
		char *sql = sqlite3_mprintf("%s", queryString.UTF8String);
		
		if (statement == NULL) {
			int prepare_result = sqlite3_prepare_v2(_database, sql, -1, &statement, NULL);
			NSAssert(prepare_result == SQLITE_OK, @"ExecuteQueryWithSql failed (%s).", (char *)sqlite3_errmsg(_database));
			success = prepare_result == SQLITE_OK;
		}

		if (queryBinaryBindings.count > 0 && success) {
			for (MADDatabaseDataBinding *databinding in queryBinaryBindings) {
				if (![self bindStatement:(void **)&statement withBindings:databinding]) {
					success = NO;
					os_log_error(GetSqlite3Log(), "%s: bind failed: %s", __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
					break;
				}
			}
		}

		if (!success) {
			if (statement != NULL) sqlite3_finalize(statement);
			sqlite3_free(sql);
			return;
		}
		int step_result = sqlite3_step(statement);
		NSAssert(Sqlite3StepResultOK(step_result), @"sqlite3_step failed (%s).", (char *)sqlite3_errmsg(_database));
		sqlite3_clear_bindings(statement);
		step_result = sqlite3_finalize(statement);
		NSAssert(step_result == SQLITE_OK, @"sqlite3_finalize failed (%s).", (char *)sqlite3_errmsg(_database));
		statement = NULL;
		sqlite3_free(sql);
		sql = NULL;
	}
}

- (BOOL)bindParameter:(MADDatabaseParameter *)parameter
		  toStatement:(sqlite3_stmt *)statement
				index:(int)index
				error:(NSError * __autoreleasing *)error {
	int result = SQLITE_MISUSE;
	NSError *failure = nil;
	if (parameter == nil) {
		failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
									  code: MADDatabaseSqlite3ErrorExecuteFailed
								  userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
			NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat: @"The parameter at position %d is missing.", index],
		}];
	} else if (parameter.isNull) {
		result = sqlite3_bind_null(statement, index);
	} else switch (parameter.kind) {
		case MADDatabaseParameterKindInteger: {
			NSNumber *number = parameter.value;
			result = sqlite3_bind_int64(statement, index, [number longLongValue]);
			break;
		}
		case MADDatabaseParameterKindBoolean: {
			NSNumber *number = parameter.value;
			result = sqlite3_bind_int(statement, index, [number boolValue] ? 1 : 0);
			break;
		}
		case MADDatabaseParameterKindDecimal:
		case MADDatabaseParameterKindText:
		case MADDatabaseParameterKindDate:
		case MADDatabaseParameterKindTime:
		case MADDatabaseParameterKindTimestamp:
		case MADDatabaseParameterKindTimestamptz: {
			NSString *text = parameter.value;
			BOOL validText = [text isKindOfClass: [NSString class]] &&
				[text rangeOfString: @"\0"].location == NSNotFound;
			NSUInteger byteLength = validText ? [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding] : 0;
			const char *bytes = validText ? text.UTF8String : NULL;
			if (!validText || (text.length > 0 && (byteLength == 0 || bytes == NULL)) ||
				byteLength > (NSUInteger)INT_MAX) {
				failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											  code: MADDatabaseSqlite3ErrorExecuteFailed
										  userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
					NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat: @"The parameter at position %d is not representable as UTF-8 text.", index],
				}];
				break;
			}
			result = sqlite3_bind_text(statement, index, bytes ?: "", (int)byteLength, SQLITE_TRANSIENT);
			break;
		}
	}
	if (failure == nil && result != SQLITE_OK) {
		const char *message = sqlite3_errmsg(_database);
		failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
									  code: MADDatabaseSqlite3ErrorExecuteFailed
								  userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
			NSLocalizedFailureReasonErrorKey: message != NULL ? [NSString stringWithUTF8String: message] ?: @"" : @"",
		}];
	}
	if (failure != nil) {
		if (error != NULL) *error = failure;
		return NO;
	}
	return YES;
}

- (BOOL)executeSQL:(NSString *)sql
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
		 withError:(NSError * __autoreleasing *)outError {
	NSError *error = nil;
	BOOL result = [self executeSQL: sql
						 fieldKeys: fieldKeys
					  onConnection: dbconn
				   intoResultTable: dataTable
					transactionSet: NO
					returnsResults: YES
					binaryBindings: nil
					  parameters: nil
						 withError: &error];
	if (error != nil) {
		os_log_error(GetSqlite3Log(), "Error: %s", error.localizedDescription.UTF8String);
		if (outError != NULL) {
			*outError = error;
		}
	}
	return result;
}

- (BOOL)executeSQL:(NSString *)sql
	withParameters:(NSArray<MADDatabaseParameter *> *)parameters
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
		 withError:(NSError * __autoreleasing *)outError {
	NSError *error = nil;
	BOOL result = [self executeSQL: sql
						 fieldKeys: fieldKeys
					  onConnection: dbconn
				   intoResultTable: dataTable
					transactionSet: NO
					returnsResults: YES
					binaryBindings: nil
					  parameters: parameters
						 withError: &error];
	if (error != nil) {
		os_log_error(GetSqlite3Log(), "Error: %s", error.localizedDescription.UTF8String);
		if (outError != NULL) {
			*outError = error;
		}
	}
	return result;
}

- (BOOL)executeSQL:(NSString *)sql
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
	transactionSet:(BOOL)partOfTransactionSet
	returnsResults:(BOOL)returnsResults
	binaryBindings:(NSArray *)binaryBindings
		 withError:(NSError * __autoreleasing *)resultError {
	return [self executeSQL:sql
				 fieldKeys:fieldKeys
			  onConnection:dbconn
		   intoResultTable:dataTable
			transactionSet:partOfTransactionSet
			returnsResults:returnsResults
			binaryBindings:binaryBindings
			  parameters:nil
				 withError:resultError];
}

- (BOOL)executeSQL:(NSString *)sql
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id __unused)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
	transactionSet:(BOOL)partOfTransactionSet
	returnsResults:(BOOL)returnsResults
	binaryBindings:(NSArray *)binaryBindings
	  parameters:(nullable NSArray<MADDatabaseParameter *> *)parameters
		 withError:(NSError * __autoreleasing *)resultError {
	if (![self ensureConnectedWithError:resultError]) {
		return NO;
	}
	if (_queryCancellationCheck != nil && _queryCancellationMonitor == nil) {
		if (resultError != NULL) {
			*resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											   code:MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Error", @"Error"),
				NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The query cancellation monitor could not be started.", @"The query cancellation monitor could not be started."),
			}];
		}
		return NO;
	}
	BOOL success = NO;
	BOOL preparedThisCall = NO;
	sqlite3_stmt *statement = partOfTransactionSet ? _bulkStatement : NULL;
	char *errorMessage = NULL;
	NSError *validationError = nil;
	char *csql = sqlite3_mprintf("%s", sql.UTF8String);

	if (statement == NULL) {
		preparedThisCall = YES;
		if (sqlite3_prepare_v2(_database, csql, -1, &statement, NULL) != SQLITE_OK) {
			success = NO;
		} else {
			success = YES;
		}
	} else {
		// A reused bulk statement is prepared: this call succeeds until a bind,
		// step or reset reports otherwise.
		success = YES;
	}

	// sqlite3_prepare_v2 answers SQLITE_OK with a NULL statement for empty or
	// comment-only SQL -- a freshly created document whose query has no tables yet.
	// There is nothing to step; the result is an empty, valid table, not a
	// SQLITE_MISUSE that would otherwise surface as "not an error".
	if (statement == NULL && success) {
		NSUInteger suppliedCount = parameters.count + binaryBindings.count;
		if (suppliedCount == 0) {
			sqlite3_free(csql);
			return YES;
		}
		validationError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											  code: MADDatabaseSqlite3ErrorExecuteFailed
										  userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
			NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat: @"The query has no parameter placeholders for %lu bound values.",
											   (unsigned long)suppliedCount],
		}];
		success = NO;
	}

	if (parameters != nil && success) {
		int placeholderCount = sqlite3_bind_parameter_count(statement);
		if ((NSUInteger)placeholderCount != parameters.count) {
			validationError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
												  code: MADDatabaseSqlite3ErrorExecuteFailed
											  userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
				NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat: @"The query has %d parameter placeholders for %lu bound values.",
												   placeholderCount, (unsigned long)parameters.count],
			}];
			success = NO;
		} else {
			for (NSUInteger index = 0; index < parameters.count; index++) {
				NSError *parameterError = nil;
				if (![self bindParameter: parameters[index]
							 toStatement: statement
								   index: (int)index + 1
								   error: &parameterError]) {
					success = NO;
					validationError = parameterError;
					break;
				}
			}
		}
	}

	if (parameters == nil && success) {
		int placeholderCount = sqlite3_bind_parameter_count(statement);
		NSUInteger bindingsCount = binaryBindings.count;
		if ((placeholderCount > 0 || bindingsCount > 0) &&
			(NSUInteger)placeholderCount != bindingsCount) {
			success = NO;
			validationError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
													code:MADDatabaseSqlite3ErrorExecuteFailed
												userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
				NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
					@"The query has %d parameter placeholders for %lu bound values.",
					placeholderCount, (unsigned long)bindingsCount],
			}];
		}
	}

	if (binaryBindings.count > 0 && success) {
		for (MADDatabaseDataBinding *databinding in binaryBindings) {
			NSError *bindingError = databinding.error;
			if (bindingError != nil) {
				success = NO;
				validationError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
													  code:MADDatabaseSqlite3ErrorValueUnrepresentable
												  userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query result is not a representable decimal.", @"Error when an exact decimal query result cannot be represented."),
					NSLocalizedFailureReasonErrorKey: bindingError.localizedFailureReason ?: bindingError.localizedDescription ?: @"",
					NSUnderlyingErrorKey: bindingError,
				}];
				break;
			}
			if (![self bindStatement:(void **)&statement withBindings:databinding]) {
				success = NO;
				NSError *pairingError = [databinding canonicalValidationError];
				if (pairingError != nil) {
					validationError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
														   code:MADDatabaseSqlite3ErrorValueUnrepresentable
													   userInfo:@{
						NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when a query parameter cannot be bound."),
						NSLocalizedFailureReasonErrorKey: pairingError.localizedFailureReason ?: pairingError.localizedDescription ?: @"",
						NSUnderlyingErrorKey: pairingError,
					}];
				} else {
					validationError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
														   code:MADDatabaseSqlite3ErrorExecuteFailed
													   userInfo:@{
						NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when an aggregate or select query fails to bind its parameters."),
						NSLocalizedFailureReasonErrorKey: [NSString stringWithUTF8String:sqlite3_errmsg(_database)] ?: @"",
					}];
				}
				break;
			}
		}
	}

	if (returnsResults && success) {
		int numberOfColumns = sqlite3_column_count(statement);
		numberOfColumns = numberOfColumns >= 0 ? numberOfColumns : 0;

		// The projection and the statement must agree before the destination is
		// touched: a mismatch used to read past fieldKeys and clear the previous
		// result on the way out.
		if ((NSUInteger)numberOfColumns != fieldKeys.count) {
			validationError = [NSError errorWithDomain: NSStringFromClass([self class])
												  code: 4785
											  userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query's projection does not match its result.",
															  @"Projection/statement column mismatch."),
				NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
					@"The projection has %lu field keys but the statement returns %d columns.",
					(unsigned long)fieldKeys.count, numberOfColumns],
			}];
			success = NO;
		} else {
			// One step distinguishes a zero-row success (SQLITE_DONE) from a row
			// source and from a step error.  The first row is also the only source
			// of a runtime type for an untyped expression.
			int stepResult = sqlite3_step(statement);
			if (stepResult != SQLITE_ROW && stepResult != SQLITE_DONE) {
				success = NO;
			} else if ([self queryCancellationRequested]) {
				success = NO;
			} else {
				[self prepareResultTable: dataTable
							   statement: statement
							  fieldKeys: fieldKeys
						 numberOfColumns: numberOfColumns
								  hasRow: (stepResult == SQLITE_ROW)];

				BOOL tableStorageFailed = NO;
				if ([dataTable isKindOfClass:[MADDataTableFast class]]) {
					NSError *storageFailure = ((MADDataTableFast *)dataTable).storageError;
					if (storageFailure != nil) {
						success = NO;
						validationError = storageFailure;
						tableStorageFailed = YES;
					}
				}
				if (!tableStorageFailed && numberOfColumns > 0) {
					[dataTable beginBulkInsert];
					if ([dataTable isKindOfClass:[MADDataTableFast class]]) {
						NSError *storageFailure = ((MADDataTableFast *)dataTable).storageError;
						if (storageFailure != nil) {
							success = NO;
							validationError = storageFailure;
							tableStorageFailed = YES;
						}
					}
				}

				// A MADDataTableFast result receives values in columnKeys order directly.
				// prepareResultTable cleared and re-added the columns in fieldKeys order,
				// so the row array matches the destination columns without a dictionary
				// built and re-read for every row.  Any other order falls back to the
				// field-key dictionary contract.
				BOOL useRowArray = NO;
				if ([dataTable isKindOfClass:[MADDataTableFast class]] &&
					dataTable.columnKeys.count == (NSUInteger)numberOfColumns) {
					useRowArray = YES;
					NSDictionary<NSString *, MADDataColumn *> *tableColumns = dataTable.columns;
					for (int colCtr = 0; colCtr < numberOfColumns; colCtr++) {
						NSString *fieldKey = fieldKeys[(NSUInteger)colCtr];
						MADDataColumn *column = tableColumns[dataTable.columnKeys[(NSUInteger)colCtr]];
						if (fieldKey == nil || column == nil || ![column.fieldName isEqualToString: fieldKey]) {
							useRowArray = NO;
							break;
						}
					}
				}

				NSUInteger rowCounter = 0;
				while (!tableStorageFailed && stepResult == SQLITE_ROW) {
					BOOL stopRowLoop = NO;
					@autoreleasepool {
						if ([self queryCancellationRequested]) {
							success = NO;
							stopRowLoop = YES;
						} else {
							[self readRow:rowCounter];

							id resultsForRow = nil;
							NSError *rowValueError = nil;
							if (useRowArray) {
								NSMutableArray *rowValues = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)numberOfColumns];
								for (int colCtr = 0; colCtr < numberOfColumns; colCtr++) {
									NSString *fieldKey = fieldKeys[(NSUInteger)colCtr];
									if (fieldKey != nil) {
										id value = [MADDatabaseSqlite3 databaseResultValue:statement
																			 columnNumber:colCtr
																				dataType:MADDataTypeUnknown
																				   error:&rowValueError];
										if (value == nil) {
											if (rowValueError == nil) {
												rowValueError = MADSQLiteValueConversionError(
													NSLocalizedString(@"The query result could not be read.", @"Failure reason when a stored result value cannot be extracted."));
											}
											break;
										}
										[rowValues addObject:value];
									} else {
										os_log_error(GetSqlite3Log(), "Error: %s at %s", "Field Key is nil.", __PRETTY_FUNCTION__);
										[rowValues addObject:[NSNull null]];
									}
								}
								if (rowValueError == nil) resultsForRow = rowValues;
							} else {
								NSMutableDictionary *rowDictionary = [[NSMutableDictionary alloc] initWithCapacity:(NSUInteger)numberOfColumns];
								for (int colCtr = 0; colCtr < numberOfColumns; colCtr++) {
									NSString *fieldKey = fieldKeys[(NSUInteger)colCtr];
									if (fieldKey != nil) {
										id value = [MADDatabaseSqlite3 databaseResultValue:statement
																			 columnNumber:colCtr
																				dataType:MADDataTypeUnknown
																				   error:&rowValueError];
										if (value == nil) {
											if (rowValueError == nil) {
												rowValueError = MADSQLiteValueConversionError(
													NSLocalizedString(@"The query result could not be read.", @"Failure reason when a stored result value cannot be extracted."));
											}
											break;
										}
										rowDictionary[fieldKey] = value;
									} else {
										os_log_error(GetSqlite3Log(), "Error: %s at %s", "Field Key is nil.", __PRETTY_FUNCTION__);
									}
								}
								if (rowValueError == nil) resultsForRow = rowDictionary;
							}

							if (rowValueError != nil) {
								success = NO;
								validationError = MADSQLiteRowAcquisitionError(rowValueError);
								stopRowLoop = YES;
							} else {
								BOOL insertFailed = NO;
								NSError *rowInsertError = nil;
								if (useRowArray) {
									insertFailed = ![(id <MADDataTableWriting>)dataTable addRow:(NSArray *)resultsForRow
																							error:&rowInsertError];
								} else if ([dataTable respondsToSelector:@selector(addRowWithDataForFieldKeys:error:)]) {
									insertFailed = ![(id <MADDataTableWriting>)dataTable addRowWithDataForFieldKeys:(NSDictionary *)resultsForRow
																												error:&rowInsertError];
								} else {
									[dataTable addRowWithDataForFieldKeys:(NSDictionary *)resultsForRow];
								}
								if (insertFailed) {
									success = NO;
									validationError = MADSQLiteRowAcquisitionError(rowInsertError);
									stopRowLoop = YES;
								} else {
									rowCounter++;
								}
							}
						}
					}
					if (stopRowLoop) break;
					stepResult = sqlite3_step(statement);
				}

				if (!tableStorageFailed && numberOfColumns > 0) {
					[dataTable endBulkInsert];
				}
				if (!tableStorageFailed && [dataTable isKindOfClass:[MADDataTableFast class]]) {
					NSError *storageFailure = ((MADDataTableFast *)dataTable).storageError;
					if (storageFailure != nil) {
						success = NO;
						validationError = storageFailure;
					}
				}

				if (!tableStorageFailed && stepResult != SQLITE_DONE) {
					success = NO;
				}
			}
		}
	}
	
	if (!returnsResults && success) {
		int result = sqlite3_step(statement);
		bool resultOK = (result == SQLITE_OK) || (result == SQLITE_ROW) || (result == SQLITE_DONE);
		if (!resultOK) {
			success = NO;
			os_log_error(GetSqlite3Log(), "Error: %s", (char *)sqlite3_errmsg(_database));
		}
	}
	
	if (!partOfTransactionSet) {
		if (statement != NULL) {
			sqlite3_clear_bindings(statement);
			int finalizeResult = sqlite3_finalize(statement);
			if (finalizeResult != SQLITE_OK) {
				os_log_error(GetSqlite3Log(), "%s: finalize failed: %s",
							 __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
				success = NO;
			}
		}
	} else {
		BOOL resetOK = NO;
		if (statement != NULL) {
			if (!success) sqlite3_clear_bindings(statement);
			int resetResult = sqlite3_reset(statement);
			resetOK = (resetResult == SQLITE_OK);
			if (!resetOK) {
				os_log_error(GetSqlite3Log(), "%s: reset failed: %s",
							 __PRETTY_FUNCTION__, sqlite3_errmsg(_database));
			}
		}
		_bulkStatement = statement;
		// Keep any prepare, bind or step failure recorded above; a clean call
		// succeeds when the reset does.
		success = success && resetOK;
	}

	if (!success) {
		errorMessage = (char *)sqlite3_errmsg(_database);
		os_log_error(GetSqlite3Log(), "%s: %s", __PRETTY_FUNCTION__, errorMessage);
	}

	if (!success && resultError != NULL) {
		*resultError = validationError ?: [NSError errorWithDomain:NSStringFromClass([self class])
															  code:4784 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"Error", @"Error"),
			NSLocalizedFailureReasonErrorKey: [NSString stringWithCString:sqlite3_errmsg(_database) encoding:NSUTF8StringEncoding] ?: @"",
		}];
	}

	sqlite3_free(csql);
	return success;
}

/// Resolve one result column's MAD type.  A non-NULL value keeps the runtime
/// affinity the old code used, so existing results and exports do not change.
/// SQLite's declared type for the *current* statement then fills the gap: a typed
/// column whose first value is NULL keeps its declared type, and an empty result
/// keeps a real type instead of the first-row answer that does not exist.  The
/// previous materialization's cached type is the last resort -- a projection that
/// reuses an output key for a different declared type must not keep the old type.
/// With neither, the runtime affinity is SQLITE_NULL, which has always mapped to
/// String; that is the defined fallback for an untyped empty expression.
- (MADDataType)dataTypeForStatement:(sqlite3_stmt *)statement
					   columnNumber:(int)columnNumber
						  fieldName:(NSString *)fieldName
						 knownTypes:(NSDictionary<NSString *, NSNumber *> *)knownTypes {
	// The declared type is the schema contract and outranks the first row's
	// storage class.  SQLite stores 40.00 in a NUMERIC(12,2) column as integer
	// 40 and 1234.50 as real 1234.5; judging by the first value would call the
	// column INTEGER and reject the later real.  It would also erase a declared
	// INTEGER behind a NULL first value or a stale cached projection.
	const char *declared = sqlite3_column_decltype(statement, columnNumber);
	if (declared != NULL) {
		NSString *nativeType = [[NSString alloc] initWithCString:declared encoding:NSUTF8StringEncoding];
		if (nativeType.length > 0) {
			MADDataType declaredType = [MADDatabaseSqlite3 dataTypeForNativeType:nativeType];
			if (declaredType != MADDataTypeUnknown) return declaredType;
		}
	}

	// An expression has no declared type; its runtime affinity is the only
	// evidence when a row exists.
	int runtimeAffinity = sqlite3_column_type(statement, columnNumber);
	if (runtimeAffinity != SQLITE_NULL) {
		return [MADDatabaseSqlite3 dataTypeForAffentyType:runtimeAffinity];
	}

	NSNumber *known = knownTypes[fieldName];
	if (known != nil) return (MADDataType)known.integerValue;

	return [MADDatabaseSqlite3 dataTypeForAffentyType:runtimeAffinity];
}

/// Create the result columns before any row is written, so a zero-row success
/// still leaves a real table behind, and clear the previous result only after the
/// projection has been validated.
- (void)prepareResultTable:(id <MADDataTableWriting>)dataTable
				 statement:(sqlite3_stmt *)statement
				fieldKeys:(NSArray *)fieldKeys
		   numberOfColumns:(int)numberOfColumns
					hasRow:(BOOL)hasRow {
	// The previous materialization's column types are the projection's known MAD
	// types; capture them before removeAllObjects drops the columns.
	NSMutableDictionary<NSString *, NSNumber *> *knownTypes =
		[NSMutableDictionary dictionaryWithCapacity:dataTable.columns.count];
	for (MADDataColumn *column in dataTable.columns.allValues) {
		NSString *identifier = column.identifier ?: column.fieldName;
		if (identifier != nil) {
			knownTypes[identifier] = @(column.type);
		}
	}

	[dataTable removeAllObjects];
	if ([dataTable isKindOfClass:[MADDataTableFast class]] &&
		((MADDataTableFast *)dataTable).storageError != nil) {
		return;
	}

	for (int columnCounter = 0; columnCounter < numberOfColumns; columnCounter++) {
		NSString *fieldName = fieldKeys[(NSUInteger)columnCounter];
		MADDataColumn *dataColumn = [[MADDataColumn alloc] initWithIdentifier:fieldName];

		const char *columnName = sqlite3_column_name(statement, columnCounter);
		NSAssert(columnName != NULL, @"%s at %s", sqlite3_errmsg(_database), __PRETTY_FUNCTION__);

		const char *tableName = sqlite3_column_table_name(statement, columnCounter);
		const char *databaseName = sqlite3_column_database_name(statement, columnCounter);

		int pNotNull = 0;
		int pPrimaryKey = 0;
		int pAutoinc = 0;

		if (tableName != NULL && columnName != NULL) {
			int sqlite3_metadata = sqlite3_table_column_metadata(_database, databaseName, tableName, columnName,
																 NULL, NULL, &pNotNull, &pPrimaryKey, &pAutoinc);
			if (sqlite3_metadata != SQLITE_OK) {
				const char *errName = NULL;
				const char *errMsg = NULL;
				mad_sqlite3Err(sqlite3_metadata, &errName, &errMsg);
				os_log_error(GetSqlite3Log(), "Error: %s at %s", errMsg, __PRETTY_FUNCTION__);
			}
		}

		dataColumn.nativeType = hasRow ? (int16_t)sqlite3_column_type(statement, columnCounter) : 0;
		dataColumn.type = [self dataTypeForStatement:statement
										columnNumber:columnCounter
										   fieldName:fieldName
										  knownTypes:knownTypes];
		const char *declaredType = sqlite3_column_decltype(statement, columnCounter);
		if (declaredType != NULL) {
			NSString *nativeType = [[NSString alloc] initWithCString:declaredType encoding:NSUTF8StringEncoding];
			int64_t declaredWidth = 0;
			int16_t declaredScale = 0;
			MADDatabaseSqlite3ParseTypeWidthScale(nativeType, &declaredWidth, &declaredScale);
			if (dataColumn.type == MADDataTypeNumber || dataColumn.type == MADDataTypeDecimal) {
				// The column's dataPercision field carries the declared scale in this
				// codebase; the authoring preview and MySQL fetcher use the same field.
				dataColumn.dataPercision = declaredScale;
			}
		}
		// Keep the metadata the driver has always written; the zero-row work is
		// about the type, not the flags.
		dataColumn.primaryKey = pPrimaryKey ? NO : pPrimaryKey;
		dataColumn.autoIncrement = pAutoinc ? NO : pAutoinc;
		dataColumn.notNull = pNotNull ? NO : pNotNull;
		[dataTable addColumn:dataColumn];
	}
}

- (BOOL)attachReadOnlyDatabaseAtURL:(NSURL *)url
							asName:(NSString *)name
							 error:(NSError * __autoreleasing *)error {
	NSString *path = url.path;
	if (path.length == 0 || name.length == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
										  code: MADDatabaseSqlite3ErrorFileNotFound
									  userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The database file could not be attached.", @"Error attaching a read-only database."),
			}];
		}
		return NO;
	}

	// mode=ro makes the attached file read-only at the file level; the connection
	// must carry SQLITE_OPEN_URI for the URI to be parsed rather than taken as a
	// literal file name.  Percent-encode the path so URI-reserved characters (? # %
	// and anything non-ASCII) cannot misparse the URI, double any embedded single
	// quote for the SQL literal, and quote the alias so a name like "main" or a
	// name with a space cannot break the statement.
	NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
	[allowed addCharactersInString: @"-._~/"];
	NSString *encodedPath = [path stringByAddingPercentEncodingWithAllowedCharacters: allowed];
	if (encodedPath.length == 0) encodedPath = path;
	NSString *uri = [NSString stringWithFormat:@"file:%@?mode=ro", encodedPath];
	NSString *escaped = [uri stringByReplacingOccurrencesOfString:@"'" withString:@"''"];
	NSString *quotedName = [NSString stringWithFormat:@"\"%@\"", [name stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
	NSString *sql = [NSString stringWithFormat:@"ATTACH DATABASE '%@' AS %@", escaped, quotedName];
	return [self executeSQL: sql
				  fieldKeys: @[]
			   onConnection: nil
			intoResultTable: nil
			 transactionSet: NO
			 returnsResults: NO
			 binaryBindings: nil
				  withError: error];
}

- (BOOL)executeQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
	   withDataTable:(id <MADDataTableWriting>)dataTable
			andError:(NSError * __autoreleasing *)error {
	BOOL status = NO;
	NSError *sqlError = NULL;
	NSString *sqlResult = [query getSql:self error:&sqlError];
	NSString *queryString = [[NSString alloc] initWithString: sqlResult];
	
	NSAssert(sqlError == NULL, @"Error %@", @"Could not create query string.");

	if (queryString.length > 0) {
		
		NSError *executeError = NULL;
		status = [self executeSQL: queryString
						fieldKeys: [query conformsToProtocol:@protocol(MADQueryFieldKeysProtocol)] ? ((MADQuery <MADQueryFieldKeysProtocol> *)query).fieldKeys : nil
					 onConnection: nil
				  intoResultTable: dataTable
				   transactionSet: query.partOfTransactionSet
				   returnsResults: query.returnsResults
				   binaryBindings: [query conformsToProtocol:@protocol(MADQueryDataBindingProtocol)] ? query.binaryBindings : nil
						withError: &executeError];
		if (executeError != nil) {
			os_log_error(GetSqlite3Log(), "Error: %@", executeError.localizedDescription);
			if (error != NULL) {
				*error = executeError;
			}
		}
	}
	
	return status;
}

- (BOOL)executeQuery:(MADQuery *)query withError:(NSError * __autoreleasing *)error {
	id <MADDatabaseResultsProtocol> delegate = self.delegate;

	MADDataTable *dataTable = nil;
	if ([query conformsToProtocol:@protocol(MADQueryDataTableProtocol)] &&
		((MADQuery <MADQueryDataTableProtocol> *)query).dataTable != nil) {
		dataTable = ((MADQuery <MADQueryDataTableProtocol> *)query).dataTable;
	} else if ([delegate respondsToSelector:@selector(dataTableForQuery:)]) {
		dataTable = [delegate dataTableForQuery:query];
	}

	return [self executeQuery:query withDataTable:dataTable andError:error];
}

+ (id <NSCopying>)object: (void * /* sqlite3_stmt * */)statement
		 forColumnNumber: (int)columnCounter
				withType: (MADDataType)type {
	id <NSCopying> columnValue;
	switch (type) {

		case MADDataTypeLong:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;

		case MADDataTypeLongLong:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;

		case MADDataTypeInt24:
		case MADDataTypeInteger:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;

		case MADDataTypeShort:
			columnValue = [[NSNumber alloc] initWithInt:sqlite3_column_int(statement, columnCounter)];
			break;

		case MADDataTypeImage:
		case MADDataTypeBlob: {
			columnValue = MADSQLiteResultData(statement, columnCounter) ?: [NSNull null];
			break;
		}

		case MADDataTypeFloat:
			columnValue = [[NSNumber alloc] initWithDouble: sqlite3_column_double(statement, columnCounter)];
			break;

		case MADDataTypeNumber:
		case MADDataTypeDouble:
			columnValue = [[NSNumber alloc] initWithDouble: sqlite3_column_double(statement, columnCounter)];
			break;

		case MADDataTypeDecimal:
			// Exact decimal storage is TEXT; a cast through sqlite3_column_double
			// would lose digits (and turn huge values into infinity).  Use the
			// declared-type reader so canonical text becomes NSDecimalNumber and
			// legacy numeric storage stays NSNumber.
			columnValue = [self databaseResultValue:statement
									   columnNumber:columnCounter
										   dataType:MADDataTypeDecimal];
			break;

		case MADDataTypeBit:
		case MADDataTypeVarChar:
		case MADDataTypeString:
		case MADDataTypeEnum:
		case MADDataTypeYear:
		case MADDataTypeSet: {
			columnValue = MADSQLiteResultText(statement, columnCounter) ?: [NSNull null];
			break;
		}

		case MADDataTypeUnknown:
		case MADDataTypeNull: {
			columnValue = [NSNull null];
			break;
		}

		case MADDataTypeTimeStamp:
		case MADDataTypeTime:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeGeometry:
		default: {
			//NSAssert(NO, @"Type is not expected...  Should really be encapsulated in MADDatabaseSqlite3: %lu", (unsigned long)type);
			if (sqlite3_column_type(statement, columnCounter) == SQLITE3_TEXT) {
				columnValue = MADSQLiteResultText(statement, columnCounter) ?: [NSNull null];
			}
			break;
		}
	}
	return columnValue;
}

- (NSString *)identifier {
	return self.databaseConnection.identifier;
}

+ (MADSafeQueryField *)newSafeQueryField:(NSString *)fieldName andTable:(NSString *)tableName {
	id result = [[NSString alloc] initWithFormat:MADDatabaseSqlite3SafeFormatField, tableName, fieldName];
	return result;
}
- (NSString *)queryKey:(NSString *)fieldName table:(NSString *)tableName {
	MADSafeQueryField * result = [MADDatabaseSqlite3 newSafeQueryField:fieldName andTable:tableName];
	return result;
}

+ (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName {
	NSString *escaped = [fieldOrTableName stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	id result = [[NSString alloc] initWithFormat:MADDatabaseSqlite3SafeFormatIdentifier, escaped];
	return result;
}

- (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName {
	NSString *escaped = [fieldOrTableName stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	id result = [[NSString alloc] initWithFormat:MADDatabaseSqlite3SafeFormatIdentifier, escaped];
	return result;
}

- (NSString *)tableAliasConnector {
	return @" ";
}

- (void)beginBulkInsert {
	int size_of_wal_log;
	int number_of_checkpointed_frames;
	int	wal = sqlite3_wal_checkpoint_v2(_database, NULL, SQLITE_CHECKPOINT_RESTART, &size_of_wal_log, &number_of_checkpointed_frames);
	NSAssert(wal == SQLITE_OK, @"sqlite3_wal_checkpoint_v2 returned %d at %s.", wal, __PRETTY_FUNCTION__);

	dispatch_semaphore_t s0 = dispatch_semaphore_create(0);
	[self getTables:^(BOOL __unused success, NSError *__unused error, NSArray *tables) {
		
		MADQuery *dropTable;
		BOOL successQuery = NO;
		for (MADDatabaseTable *table in tables) {
			dropTable = [[MADQueryCacheDeleteAllFromTable alloc] initWithTableName:table.name];
			successQuery = [self executeQuery:dropTable withError:nil];
			NSAssert(successQuery, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);
		}
		
	    dispatch_semaphore_signal(s0);
	}];
	dispatch_semaphore_wait(s0, DISPATCH_TIME_FOREVER);
	//dispatch_release(s0);
	
	BOOL success = NO;
	NSError *errorQuerySyncMode = NULL;
	MADQuery *querySyncMode = [[MADQueryCacheSyncOff alloc] init];
	success = [self executeQuery:querySyncMode withError:&errorQuerySyncMode];
	NSAssert(success, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);

	NSError *errorQueryJournalMode = NULL;
	MADQuery *queryJournalMode = [[MADQueryCacheJournalModeOverride alloc] init];
	success = [self executeQuery:queryJournalMode withError:&errorQueryJournalMode];
	NSAssert(success, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);

	char *err = 0;
	sqlite3_exec((sqlite3 *)self->_database, "PRAGMA journal_mode = MEMORY", NULL, NULL, &err);

	NSError *errorQueryCacheBeginTransaction = NULL;
	MADQuery *query = [[MADQueryCacheBeginTransaction alloc] init];
	success = [self executeQuery:query withError:&errorQueryCacheBeginTransaction];
	NSAssert(success, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);

}

- (void)endBulkInsert {
	BOOL success = NO;

	NSError *errorCacheEndTransaction = NULL;
	MADQuery *query = [[MADQueryCacheEndTransaction alloc] init];
	success = [self executeQuery:query withError:&errorCacheEndTransaction];
	NSAssert(success, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);

	NSError * __autoreleasing errorQuerySyncMode = NULL;
	MADQuery *querySyncMode = [[MADQueryCacheSyncDefault alloc] init];
	success = [self executeQuery:querySyncMode withError:&errorQuerySyncMode];
	NSAssert(success, @"%s at %s", sqlite3_errmsg((sqlite3 *)self->_database), __PRETTY_FUNCTION__);

	
	 //NSError * __autoreleasing errorJournalMode = NULL;
	 //MADQuery *queryJournalMode = [[MADQuery alloc] initWithQueryType:MADQueryTypeCacheJournalModeDefault object:@{}];
	 //[queryJournalMode performQueryWithDatabase:self withError:&errorJournalMode];
	
	MADDatabaseSqlite3FinalizeOwnedBulkStatement(&_bulkStatement);
	[self stopQueryCancellationMonitor];
	if (_database != NULL) {
		NSString *path = self.databaseConnection.databaseUrl.path;
		if (MADDatabaseSqlite3CloseHandle(&_database, path)) {
			_isOpen = NO;
		} else if (_queryCancellationCheck != nil) {
			(void)[self startQueryCancellationMonitor];
		}
	} else {
		_isOpen = NO;
	}
}

#pragma mark -
#pragma mark Reading Tables

- (void)enumerateTablesFromConnection:(id __unused)process
						   usingBlock:(void (^)(MADDatabaseTable *obj, NSUInteger index, BOOL *stop))block
						   completion:(void (^)(BOOL, NSError *, NSArray *))completion {
	NSError *connErr = nil;
	if (![self ensureConnectedWithError:&connErr]) {
		if (completion) completion(NO, connErr, @[]);
		return;
	}
	NSMutableArray *result = [[NSMutableArray alloc] init];
	BOOL success = NO;
	sqlite3_stmt *statement = NULL;
	char *sql = sqlite3_mprintf("SELECT tbl_name FROM main.sqlite_master WHERE type IN ('table','view');");
	if (sqlite3_prepare_v2(_database, sql, -1, &statement, NULL) == SQLITE_OK) {
		success = YES;
		BOOL stop = NO;
		NSUInteger counter = 0;
		while (sqlite3_step(statement) == SQLITE_ROW) {
			
			const char *resultString = (char *)sqlite3_column_text(statement, 0);
			NSString *readName = [[NSString alloc] initWithCString: resultString
														  encoding: NSUTF8StringEncoding];

			MADDatabaseTable *databaseTable = [[MADDatabaseTable alloc] initWithTableName: readName];
			[result addObject:databaseTable];
			block(databaseTable, counter, &stop);

			if (stop) break;
			counter++;
		}
	}
	sqlite3_finalize(statement);
	sqlite3_clear_bindings(statement);
	sqlite3_free(sql);
	if (completion) completion(success, nil, result);
	
}

- (void)getTablesFromConnection:(id __unused)process
					 completion:(void (^)(BOOL, NSError *, NSArray *))completion {
	[self getTables:^(BOOL success, NSError *error, NSArray *tables) {
		if (error != nil) {
			os_log_error(GetSqlite3Log(), "Error: %@", error.localizedDescription);
		}
		if (completion) completion(success, error, tables);
	}];
}

- (NSArray <MADDatabaseTable *> *)getTablesFromConnection:(id __unused)dbconn
												   error:(NSError *__autoreleasing *)error {
	if (![self ensureConnectedWithError:error]) {
		return nil;
	}
	NSMutableArray *result = [[NSMutableArray alloc] init];
	sqlite3_stmt *statement = NULL;
	char *sql = sqlite3_mprintf("SELECT tbl_name FROM main.sqlite_master WHERE type IN ('table','view');");
	
	if (sqlite3_prepare_v2(_database, sql, -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {
			
			const char *resultString = (const char *)sqlite3_column_text(statement, 0);
			NSString *readName = [[NSString alloc] initWithCString: resultString
														  encoding: NSUTF8StringEncoding];
			
			MADDatabaseTable *databaseTable = [[MADDatabaseTable alloc] initWithTableName: readName];
			[result addObject:databaseTable];
		}
	}
	sqlite3_finalize(statement);
	sqlite3_free(sql);
	return result;
}

#pragma mark -
#pragma mark Reading Fields

- (NSArray <MADDatabaseField *> *)fieldsForTable: (NSString *)tableName
									  connection: (id __unused)process
										   error: (NSError * __autoreleasing *)error {
	if (![self ensureConnectedWithError:error]) {
		return nil;
	}
	NSMutableArray * __autoreleasing result = [[NSMutableArray alloc] init];
	sqlite3_stmt *statement = NULL;
	BOOL isView = NO;
	sqlite3_stmt *kindStatement = NULL;
	char *kindSQL = sqlite3_mprintf("SELECT type FROM main.sqlite_master WHERE name = %Q;", tableName.UTF8String);
	if (kindSQL != NULL && sqlite3_prepare_v2(_database, kindSQL, -1, &kindStatement, NULL) == SQLITE_OK) {
		if (sqlite3_step(kindStatement) == SQLITE_ROW) {
			const char *kindText = (const char *)sqlite3_column_text(kindStatement, 0);
			isView = kindText != NULL && strcmp(kindText, "view") == 0;
		}
	}
	sqlite3_finalize(kindStatement);
	sqlite3_free(kindSQL);
	// table_info columns: cid, name, type, notnull, dflt_value, pk.
	NSString *query = [[NSString alloc] initWithFormat:@"PRAGMA table_info(\"%@\");", tableName];
	if (sqlite3_prepare_v2(_database, query.UTF8String, -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {

			const char *nameText = (const char *)sqlite3_column_text(statement, 1);
			if (nameText == NULL) continue;
			MADDatabaseField *databaseField = [[MADDatabaseField alloc] initWithName:
											   [[NSString alloc] initWithCString:nameText
																		encoding:NSUTF8StringEncoding]];

			const char *typeText = (const char *)sqlite3_column_text(statement, 2);
			NSString *nativeType = typeText != NULL ?
				[[NSString alloc] initWithCString:typeText encoding:NSUTF8StringEncoding] : @"";
			// A view expression has no declared type; keep its type unknown so
			// catalog-aware binding does not misclassify it as binary.
			if (isView && nativeType.length == 0) {
				databaseField.fieldType = MADDataTypeUnknown;
			} else {
				databaseField.fieldType = [MADDatabaseSqlite3 dataTypeForNativeType:nativeType];
			}
			// Keep the declared precision/scale (`NUMERIC(10,2)`, `NVARCHAR(70)`): the
			// report formatter uses the scale as the default fraction count, so without
			// it a DECIMAL column printed as an integer.
			int64_t declaredWidth = 0;
			int16_t declaredDecimals = 0;
			MADDatabaseSqlite3ParseTypeWidthScale(nativeType, &declaredWidth, &declaredDecimals);
			databaseField.width = declaredWidth;
			databaseField.decimals = declaredDecimals;
			databaseField.primaryKey = sqlite3_column_int(statement, 5) != 0;
			[result addObject:databaseField];
		}
	} else {
		os_log_error(GetSqlite3Log(), "Error: %s", sqlite3_errmsg(_database));
		if (error != NULL) {
			*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:4784 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Error", @"Error"),
				NSLocalizedFailureReasonErrorKey: [NSString stringWithCString:sqlite3_errmsg(_database) encoding:NSUTF8StringEncoding] ?: @"",
			}];
		}
	}
	sqlite3_finalize(statement);
	return result;
}

void mad_sqlite3Err(int rc, const char **errName, const char **errMsg) {
	*errName = 0;
	*errMsg = "unknown error";
	int i;
	for(i=0; i<2 && *errName==0; i++, rc &= 0xff){
		switch( rc ){
			case SQLITE_OK:
				*errName = "SQLITE_OK";
				*errMsg = "not an error";
				break;
			case SQLITE_ERROR:
				*errName = "SQLITE_ERROR";
				*errMsg = "SQL logic error or missing database";
				break;
			case SQLITE_INTERNAL:
				*errName = "SQLITE_INTERNAL";
				break;
			case SQLITE_PERM:
				*errName = "SQLITE_PERM";
				*errMsg = "access permission denied";
				break;
			case SQLITE_ABORT:
				*errName = "SQLITE_ABORT";
				*errMsg = "callback requested query abort";
				break;
			case SQLITE_ABORT_ROLLBACK:
				*errName = "SQLITE_ABORT_ROLLBACK";
				*errMsg = "abort due to ROLLBACK";
				break;
			case SQLITE_BUSY:
				*errName = "SQLITE_BUSY";
				*errMsg = "database is locked";
				break;
			case SQLITE_BUSY_RECOVERY:
				*errName = "SQLITE_BUSY_RECOVERY";
				break;
			case SQLITE_BUSY_SNAPSHOT:
				*errName = "SQLITE_BUSY_SNAPSHOT";
				break;
			case SQLITE_LOCKED:
				*errName = "SQLITE_LOCKED";
				*errMsg = "database table is locked";
				break;
			case SQLITE_LOCKED_SHAREDCACHE:
				*errName = "SQLITE_LOCKED_SHAREDCACHE";
				break;
			case SQLITE_NOMEM:
				*errName = "SQLITE_NOMEM";
				*errMsg = "out of memory";
				break;
			case SQLITE_READONLY:
				*errName = "SQLITE_READONLY";
				*errMsg = "attempt to write a readonly database";
				break;
			case SQLITE_READONLY_RECOVERY:
				*errName = "SQLITE_READONLY_RECOVERY";
				break;
			case SQLITE_READONLY_CANTLOCK:
				*errName = "SQLITE_READONLY_CANTLOCK";
				break;
			case SQLITE_READONLY_ROLLBACK:
				*errName = "SQLITE_READONLY_ROLLBACK";
				break;
			case SQLITE_READONLY_DBMOVED:
				*errName = "SQLITE_READONLY_DBMOVED";
				break;
			case SQLITE_INTERRUPT:
				*errName = "SQLITE_INTERRUPT";
				*errMsg = "interrupted";
				break;
			case SQLITE_IOERR:
				*errName = "SQLITE_IOERR";
				*errMsg = "disk I/O error";
				break;
			case SQLITE_IOERR_READ:
				*errName = "SQLITE_IOERR_READ";
				break;
			case SQLITE_IOERR_SHORT_READ:
				*errName = "SQLITE_IOERR_SHORT_READ";
				break;
			case SQLITE_IOERR_WRITE:
				*errName = "SQLITE_IOERR_WRITE";
				break;
			case SQLITE_IOERR_FSYNC:
				*errName = "SQLITE_IOERR_FSYNC";
				break;
			case SQLITE_IOERR_DIR_FSYNC:
				*errName = "SQLITE_IOERR_DIR_FSYNC";
				break;
			case SQLITE_IOERR_TRUNCATE:
				*errName = "SQLITE_IOERR_TRUNCATE";
				break;
			case SQLITE_IOERR_FSTAT:
				*errName = "SQLITE_IOERR_FSTAT";
				break;
			case SQLITE_IOERR_UNLOCK:
				*errName = "SQLITE_IOERR_UNLOCK";
				break;
			case SQLITE_IOERR_RDLOCK:
				*errName = "SQLITE_IOERR_RDLOCK";
				break;
			case SQLITE_IOERR_DELETE:
				*errName = "SQLITE_IOERR_DELETE";
				break;
			case SQLITE_IOERR_NOMEM:
				*errName = "SQLITE_IOERR_NOMEM";
				break;
			case SQLITE_IOERR_ACCESS:
				*errName = "SQLITE_IOERR_ACCESS";
				break;
			case SQLITE_IOERR_CHECKRESERVEDLOCK:
				*errName = "SQLITE_IOERR_CHECKRESERVEDLOCK";
				break;
			case SQLITE_IOERR_LOCK:
				*errName = "SQLITE_IOERR_LOCK";
				break;
			case SQLITE_IOERR_CLOSE:
				*errName = "SQLITE_IOERR_CLOSE";
				break;
			case SQLITE_IOERR_DIR_CLOSE:
				*errName = "SQLITE_IOERR_DIR_CLOSE";
				break;
			case SQLITE_IOERR_SHMOPEN:
				*errName = "SQLITE_IOERR_SHMOPEN";
				break;
			case SQLITE_IOERR_SHMSIZE:
				*errName = "SQLITE_IOERR_SHMSIZE";
				break;
			case SQLITE_IOERR_SHMLOCK:
				*errName = "SQLITE_IOERR_SHMLOCK";
				break;
			case SQLITE_IOERR_SHMMAP:
				*errName = "SQLITE_IOERR_SHMMAP";
				break;
			case SQLITE_IOERR_SEEK:
				*errName = "SQLITE_IOERR_SEEK";
				break;
			case SQLITE_IOERR_DELETE_NOENT:
				*errName = "SQLITE_IOERR_DELETE_NOENT";
				break;
			case SQLITE_IOERR_MMAP:
				*errName = "SQLITE_IOERR_MMAP";
				break;
			case SQLITE_IOERR_GETTEMPPATH:
				*errName = "SQLITE_IOERR_GETTEMPPATH";
				break;
			case SQLITE_IOERR_CONVPATH:
				*errName = "SQLITE_IOERR_CONVPATH";
				break;
			case SQLITE_CORRUPT:
				*errName = "SQLITE_CORRUPT";
				*errMsg = "database disk image is malformed";
				break;
			case SQLITE_CORRUPT_VTAB:
				*errName = "SQLITE_CORRUPT_VTAB";
				break;
			case SQLITE_NOTFOUND:
				*errName = "SQLITE_NOTFOUND";
				*errMsg = "unknown operation";
				break;
			case SQLITE_FULL:
				*errName = "SQLITE_FULL";
				*errMsg = "database or disk is full";
				break;
			case SQLITE_CANTOPEN:
				*errName = "SQLITE_CANTOPEN";
				*errMsg = "unable to open database file";
				break;
			case SQLITE_CANTOPEN_NOTEMPDIR:
				*errName = "SQLITE_CANTOPEN_NOTEMPDIR";
				break;
			case SQLITE_CANTOPEN_ISDIR:
				*errName = "SQLITE_CANTOPEN_ISDIR";
				break;
			case SQLITE_CANTOPEN_FULLPATH:
				*errName = "SQLITE_CANTOPEN_FULLPATH";
				break;
			case SQLITE_CANTOPEN_CONVPATH:
				*errName = "SQLITE_CANTOPEN_CONVPATH";
				break;
			case SQLITE_PROTOCOL:
				*errName = "SQLITE_PROTOCOL";
				*errMsg = "locking protocol";
				break;
			case SQLITE_EMPTY:
				*errName = "SQLITE_EMPTY";
				*errMsg = "table contains no data";
				break;
			case SQLITE_SCHEMA:
				*errName = "SQLITE_SCHEMA";
				*errMsg = "database schema has changed";
				break;
			case SQLITE_TOOBIG:
				*errName = "SQLITE_TOOBIG";
				*errMsg = "string or blob too big";
				break;
			case SQLITE_CONSTRAINT:
				*errName = "SQLITE_CONSTRAINT";
				*errMsg = "constraint failed";
				break;
			case SQLITE_CONSTRAINT_UNIQUE:
				*errName = "SQLITE_CONSTRAINT_UNIQUE";
				break;
			case SQLITE_CONSTRAINT_TRIGGER:
				*errName = "SQLITE_CONSTRAINT_TRIGGER";
				break;
			case SQLITE_CONSTRAINT_FOREIGNKEY:
				*errName = "SQLITE_CONSTRAINT_FOREIGNKEY";
				break;
			case SQLITE_CONSTRAINT_CHECK:
				*errName = "SQLITE_CONSTRAINT_CHECK";
				break;
			case SQLITE_CONSTRAINT_PRIMARYKEY:
				*errName = "SQLITE_CONSTRAINT_PRIMARYKEY";
				break;
			case SQLITE_CONSTRAINT_NOTNULL:
				*errName = "SQLITE_CONSTRAINT_NOTNULL";
				break;
			case SQLITE_CONSTRAINT_COMMITHOOK:
				*errName = "SQLITE_CONSTRAINT_COMMITHOOK";
				break;
			case SQLITE_CONSTRAINT_VTAB:
				*errName = "SQLITE_CONSTRAINT_VTAB";
				break;
			case SQLITE_CONSTRAINT_FUNCTION:
				*errName = "SQLITE_CONSTRAINT_FUNCTION";
				break;
			case SQLITE_CONSTRAINT_ROWID:
				*errName = "SQLITE_CONSTRAINT_ROWID";
				break;
			case SQLITE_MISMATCH:
				*errName = "SQLITE_MISMATCH";
				*errMsg = "datatype mismatch";
				break;
			case SQLITE_MISUSE:
				*errName = "SQLITE_MISUSE";
				*errMsg = "library routine called out of sequence";
				break;
			case SQLITE_NOLFS:
				*errName = "SQLITE_NOLFS";
				*errMsg = "large file support is disabled";
				break;
			case SQLITE_AUTH:
				*errName = "SQLITE_AUTH";
				*errMsg = "authorization denied";
				break;
			case SQLITE_FORMAT:
				*errName = "SQLITE_FORMAT";
				*errMsg = "auxiliary database format error";
				break;
			case SQLITE_RANGE:
				*errName = "SQLITE_RANGE";
				*errMsg = "bind or column index out of range";
				break;
			case SQLITE_NOTADB:
				*errName = "SQLITE_NOTADB";
				*errMsg = "file is encrypted or is not a database";
				break;
			case SQLITE_ROW:
				*errName = "SQLITE_ROW";
				break;
			case SQLITE_NOTICE:
				*errName = "SQLITE_NOTICE";
				break;
			case SQLITE_NOTICE_RECOVER_WAL:
				*errName = "SQLITE_NOTICE_RECOVER_WAL";
				break;
			case SQLITE_NOTICE_RECOVER_ROLLBACK:
				*errName = "SQLITE_NOTICE_RECOVER_ROLLBACK";
				break;
			case SQLITE_WARNING:
				*errName = "SQLITE_WARNING";
				break;
			case SQLITE_WARNING_AUTOINDEX:
				*errName = "SQLITE_WARNING_AUTOINDEX";
				break;
			case SQLITE_DONE:
				*errName = "SQLITE_DONE";
				break;
			default:
				*errName = "SQLITE_UNKNOWN(%d)";
				break;
		}
	}
	
}

static NSError *MADSQLiteValueConversionError(NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The result value could not be converted.", @"Error when a stored result cell cannot be converted to a value.");
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorValueUnrepresentable
						   userInfo:info];
}

static NSError *MADSQLiteRowAcquisitionError(NSError *underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The query could not run.", @"Error when an aggregate or select query fails while stepping.");
	NSString *reason = underlying.localizedFailureReason ?: underlying.localizedDescription;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	NSInteger errorCode = MADDatabaseSqlite3ErrorExecuteFailed;
	if ([underlying.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
		underlying.code == MADDatabaseSqlite3ErrorValueUnrepresentable) {
		errorCode = MADDatabaseSqlite3ErrorValueUnrepresentable;
	}
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain code:errorCode userInfo:info];
}

// Storage classes a logical result column can legitimately hold in a published
// cache row.  SQL NULL is always allowed.  Number is dynamic (SQLite NUMERIC
// stores INTEGER or REAL); Decimal keeps exact canonical TEXT and also accepts
// legacy numeric storage; binary is BLOB; strings and temporal epochs are TEXT;
// integer-family types are INTEGER.
static BOOL MADSQLiteStorageClassMatchesLogicalType(int storageClass, MADDataType dataType) {
	if (storageClass == SQLITE_NULL) return YES;
	switch (dataType) {
		case MADDataTypeUnknown:
		case MADDataTypeNull:
			return YES;
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum:
			return storageClass == SQLITE_INTEGER;
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
			// The date family is an epoch number; current caches store it through
			// a TEXT-affinity column while historical representations may keep a
			// numeric storage class.
			return storageClass == SQLITE_TEXT || storageClass == SQLITE_FLOAT || storageClass == SQLITE_INTEGER;
		case MADDataTypeSet:
		case MADDataTypeYear:
		case MADDataTypeString:
		case MADDataTypeVarChar:
			return storageClass == SQLITE_TEXT;
		case MADDataTypeGeometry:
			return storageClass == SQLITE_TEXT || storageClass == SQLITE_BLOB;
		case MADDataTypeImage:
		case MADDataTypeBlob:
			return storageClass == SQLITE_BLOB;
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			return storageClass == SQLITE_FLOAT || storageClass == SQLITE_INTEGER;
		case MADDataTypeDecimal:
			return storageClass == SQLITE_TEXT || storageClass == SQLITE_INTEGER || storageClass == SQLITE_FLOAT;
		case MADDataTypeNumber:
			return storageClass == SQLITE_INTEGER || storageClass == SQLITE_FLOAT;
	}
	return YES;
}

static NSError *MADSQLiteRowDatabaseIntegrityError(NSInteger code, NSString *description, NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain code:code userInfo:info];
}

static BOOL MADSQLitePragmaInteger(sqlite3 *database, const char *sql, sqlite3_int64 *outValue, NSString **outReason) {
	if (outValue != NULL) *outValue = 0;
	if (database == NULL) {
		if (outReason != NULL) *outReason = NSLocalizedString(@"The row database is not open.", @"Integrity check failure when the database handle is null.");
		return NO;
	}
	sqlite3_stmt *statement = NULL;
	int prepareResult = sqlite3_prepare_v2(database, sql, -1, &statement, NULL);
	if (prepareResult != SQLITE_OK || statement == NULL) {
		if (outReason != NULL) *outReason = [NSString stringWithUTF8String: sqlite3_errmsg(database)] ?: @"";
		if (statement != NULL) sqlite3_finalize(statement);
		return NO;
	}
	int stepResult = sqlite3_step(statement);
	BOOL ok = NO;
	if (stepResult == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_INTEGER) {
		if (outValue != NULL) *outValue = sqlite3_column_int64(statement, 0);
		ok = YES;
	} else if (outReason != NULL) {
		const char *message = sqlite3_errmsg(database);
		*outReason = (message != NULL) ? [NSString stringWithUTF8String: message] : @"";
	}
	int finalizeResult = sqlite3_finalize(statement);
	if (ok && finalizeResult != SQLITE_OK) {
		if (outReason != NULL) {
			const char *message = sqlite3_errmsg(database);
			*outReason = (message != NULL) ? [NSString stringWithUTF8String: message] : @"";
		}
		ok = NO;
	}
	return ok;
}

static NSString *MADSQLiteNormalizedDeclaredType(NSString *raw) {
	if (raw.length == 0) return @"";
	NSArray<NSString *> *parts = [raw componentsSeparatedByCharactersInSet:
		[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	NSMutableArray<NSString *> *kept = [NSMutableArray arrayWithCapacity:parts.count];
	for (NSString *part in parts) {
		if (part.length > 0) [kept addObject:part];
	}
	return [[kept componentsJoinedByString:@" "] uppercaseString];
}

// The SQLite declared-type strings each logical MAD type can have in a
// published row database.  The current writer emits the first entry; the rest
// are supported historical canonical representations (for example Decimal was
// stored as NUMERIC before exact decimal text storage landed, and as TEXT with
// the MAD_DECIMAL collation before the declared type carried the marker).
// Anything else contradicts the logical type and is refused.
static NSArray<NSString *> *MADSQLiteAllowedDeclaredTypes(MADDataType type) {
	switch (type) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum:
			return @[@"INTEGER"];
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeGeometry:
		case MADDataTypeUnknown:
		case MADDataTypeNull:
		default:
			return @[@"TEXT"];
		case MADDataTypeImage:
		case MADDataTypeBlob:
			return @[@"NONE", @"BLOB", @""];
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			return @[@"REAL"];
		case MADDataTypeDecimal:
			return @[@"TEXT MAD_DECIMAL", @"TEXT", @"NUMERIC"];
		case MADDataTypeNumber:
			return @[@"NUMERIC"];
	}
}

+ (BOOL)verifyResultTableSchema:(void *)databaseHandle
					  tableName:(NSString *)tableName
					columnNames:(NSArray<NSString *> *)columnNames
			 logicalColumnTypes:(NSArray<NSNumber *> *)logicalColumnTypes
						  error:(NSError * __autoreleasing *)error {
	sqlite3 *database = (sqlite3 *)databaseHandle;
	NSString *description = NSLocalizedString(@"The saved result's column structure does not match its column map. Refresh the report to rebuild it.",
		@"Error when a published row database's table or columns disagree with the saved column map.");
	if (database == NULL || tableName.length == 0) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
			description, NSLocalizedString(@"The row database is not open.", @"Integrity check failure when the database handle is null."));
		return NO;
	}
	if (columnNames.count != logicalColumnTypes.count) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
			description, NSLocalizedString(@"The column map's column list and type list disagree.", @"Failure reason when a column map's names and logical types have different lengths."));
		return NO;
	}
	// table_xinfo includes generated and hidden columns that table_info omits.
	// MAD result tables must contain only ordinary stored columns in map order.
	char *pragmaSQL = sqlite3_mprintf("PRAGMA table_xinfo(\"%w\");", tableName.UTF8String);
	if (pragmaSQL == NULL) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			description, NSLocalizedString(@"The result table schema could not be read.", @"Failure reason when the schema query cannot be allocated."));
		return NO;
	}
	sqlite3_stmt *statement = NULL;
	MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindSchema);
	int prepareResult = sqlite3_prepare_v2(database, pragmaSQL, -1, &statement, NULL);
	sqlite3_free(pragmaSQL);
	if (prepareResult != SQLITE_OK || statement == NULL) {
		const char *message = sqlite3_errmsg(database);
		NSString *reason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
		if (statement != NULL) sqlite3_finalize(statement);
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed, description, reason);
		return NO;
	}
	NSMutableArray<NSString *> *actualNames = [NSMutableArray array];
	NSMutableArray<NSString *> *actualTypes = [NSMutableArray array];
	NSMutableArray<NSNumber *> *actualHidden = [NSMutableArray array];
	BOOL readOK = YES;
	NSString *readReason = nil;
	int columnCount = sqlite3_column_count(statement);
	if (columnCount < 7) {
		sqlite3_finalize(statement);
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			description, NSLocalizedString(@"The result table schema did not report column visibility.", @"Failure reason when SQLite cannot report generated or hidden columns."));
		return NO;
	}
	int stepResult = SQLITE_ROW;
	while ((stepResult = sqlite3_step(statement)) == SQLITE_ROW) {
		const unsigned char *nameBytes = sqlite3_column_text(statement, 1);
		int nameLength = sqlite3_column_bytes(statement, 1);
		const unsigned char *typeBytes = sqlite3_column_text(statement, 2);
		int typeLength = sqlite3_column_bytes(statement, 2);
		int hidden = sqlite3_column_int(statement, 6);
		if (nameBytes == NULL || nameLength < 0) {
			readOK = NO;
			readReason = NSLocalizedString(@"The result table schema returned an unreadable column name.", @"Failure reason when SQLite cannot decode a column name from the schema.");
			break;
		}
		NSString *name = [[NSString alloc] initWithBytes: nameBytes length: (NSUInteger)nameLength encoding: NSUTF8StringEncoding];
		if (name == nil) {
			readOK = NO;
			readReason = NSLocalizedString(@"The result table schema returned an invalid column name.", @"Failure reason when a SQLite column name is not valid UTF-8.");
			break;
		}
		NSString *declared = @"";
		if (typeBytes != NULL && typeLength > 0) {
			declared = [[NSString alloc] initWithBytes: typeBytes length: (NSUInteger)typeLength encoding: NSUTF8StringEncoding];
			if (declared == nil) {
				readOK = NO;
				readReason = NSLocalizedString(@"The result table schema returned an invalid declared type.", @"Failure reason when a SQLite column's declared type is not valid UTF-8.");
				break;
			}
		}
		[actualNames addObject: name];
		[actualTypes addObject: declared];
		[actualHidden addObject: @(hidden)];
	}
	if (readOK && stepResult != SQLITE_DONE) {
		const char *message = sqlite3_errmsg(database);
		readReason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
		readOK = NO;
	}
	int finalizeResult = sqlite3_finalize(statement);
	if (readOK && finalizeResult != SQLITE_OK) {
		const char *message = sqlite3_errmsg(database);
		readReason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
		readOK = NO;
	}
	if (!readOK) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result table schema cannot be read from SQLite."),
			readReason);
		return NO;
	}
	if (actualNames.count == 0) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result table schema cannot be read from SQLite."),
			[NSString stringWithFormat: @"no such table: %@", tableName]);
		return NO;
	}
	// The expected result object must be an ordinary rowid table.  Views,
	// virtual and shadow tables, and WITHOUT ROWID tables all fail the
	// unqualified `WHERE rowid = ?` / `SELECT ..., rowid` reads MAD uses.
	NSString *objectType = nil;
	BOOL withoutRowID = NO;
	BOOL tableKindKnown = NO;
	BOOL tableListUnsupported = NO;
	{
		sqlite3_stmt *kindStatement = NULL;
		MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindSchema);
		int kindPrepare = sqlite3_prepare_v2(database,
			"SELECT type, wr FROM pragma_table_list WHERE schema = 'main' AND name = ?1;", -1, &kindStatement, NULL);
		if (kindPrepare == SQLITE_OK && kindStatement != NULL) {
			sqlite3_bind_text(kindStatement, 1, tableName.UTF8String, -1, SQLITE_TRANSIENT);
			int kindStep = sqlite3_step(kindStatement);
			if (kindStep == SQLITE_ROW) {
				const unsigned char *typeBytes = sqlite3_column_text(kindStatement, 0);
				int typeLength = sqlite3_column_bytes(kindStatement, 0);
				if (typeBytes != NULL && typeLength > 0) {
					objectType = [[NSString alloc] initWithBytes: typeBytes length: (NSUInteger)typeLength encoding: NSUTF8StringEncoding];
				}
				withoutRowID = sqlite3_column_int(kindStatement, 1) != 0;
				tableKindKnown = objectType != nil;
			}
			int kindFinalize = sqlite3_finalize(kindStatement);
			if ((kindStep != SQLITE_ROW && kindStep != SQLITE_DONE) || kindFinalize != SQLITE_OK) {
				if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
					description, NSLocalizedString(@"The result table identity could not be verified.", @"Failure reason when the SQLite schema cannot be queried for the result table."));
				return NO;
			}
		} else {
			if (kindStatement != NULL) sqlite3_finalize(kindStatement);
			tableListUnsupported = YES;
		}
	}
	if (tableListUnsupported) {
		// SQLite before 3.37 has no table_list; the shipped runtime is 3.53.3,
		// but keep a conservative fallback that still refuses views and tables
		// without an implicit rowid.
		sqlite3_stmt *typeStatement = NULL;
		MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindSchema);
		if (sqlite3_prepare_v2(database, "SELECT type FROM sqlite_master WHERE name = ?1 AND type IN ('table','view');", -1, &typeStatement, NULL) != SQLITE_OK ||
			typeStatement == NULL) {
			if (typeStatement != NULL) sqlite3_finalize(typeStatement);
			if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
				description, NSLocalizedString(@"The result table identity could not be verified.", @"Failure reason when the SQLite schema cannot be queried for the result table."));
			return NO;
		}
		sqlite3_bind_text(typeStatement, 1, tableName.UTF8String, -1, SQLITE_TRANSIENT);
		int typeStep = sqlite3_step(typeStatement);
		if (typeStep == SQLITE_ROW) {
			const unsigned char *typeBytes = sqlite3_column_text(typeStatement, 0);
			int typeLength = sqlite3_column_bytes(typeStatement, 0);
			if (typeBytes != NULL && typeLength > 0) {
				objectType = [[NSString alloc] initWithBytes: typeBytes length: (NSUInteger)typeLength encoding: NSUTF8StringEncoding];
			}
		}
		int typeFinalize = sqlite3_finalize(typeStatement);
		if ((typeStep != SQLITE_ROW && typeStep != SQLITE_DONE) || typeFinalize != SQLITE_OK) {
			if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
				description, NSLocalizedString(@"The result table identity could not be verified.", @"Failure reason when the SQLite schema cannot be queried for the result table."));
			return NO;
		}
		tableKindKnown = objectType != nil;
		if ([objectType isEqualToString: @"table"]) {
			char *rowidSQL = sqlite3_mprintf("SELECT rowid FROM \"%w\" LIMIT 0;", tableName.UTF8String);
			sqlite3_stmt *rowidStatement = NULL;
			if (rowidSQL != NULL) MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindSchema);
			BOOL rowidOK = rowidSQL != NULL &&
				sqlite3_prepare_v2(database, rowidSQL, -1, &rowidStatement, NULL) == SQLITE_OK &&
				rowidStatement != NULL;
			if (rowidStatement != NULL) sqlite3_finalize(rowidStatement);
			sqlite3_free(rowidSQL);
			if (!rowidOK) withoutRowID = YES;
		}
	}
	if (!tableKindKnown || ![objectType isEqualToString: @"table"]) {
		NSString *reason = nil;
		if ([objectType isEqualToString: @"view"]) {
			reason = [NSString stringWithFormat:
				NSLocalizedString(@"The result object '%@' is not an ordinary table.", @"Failure reason when the expected result table name resolves to a view or other schema object; %@ is the table name."),
				tableName];
		} else if ([objectType isEqualToString: @"virtual"]) {
			reason = [NSString stringWithFormat:
				NSLocalizedString(@"The result object '%@' is not an ordinary table: virtual tables are not supported.", @"Failure reason when the result table name resolves to a virtual table; %@ is the table name."),
				tableName];
		} else if ([objectType isEqualToString: @"shadow"]) {
			reason = [NSString stringWithFormat:
				NSLocalizedString(@"The result object '%@' is not an ordinary table: shadow tables are not supported.", @"Failure reason when the result table name resolves to a virtual table shadow table; %@ is the table name."),
				tableName];
		} else if (objectType.length > 0) {
			reason = [NSString stringWithFormat:
				NSLocalizedString(@"The result object '%1$@' is not an ordinary table (%2$@).", @"Failure reason when the result table name resolves to another schema object kind; %1$@ table name, %2$@ kind."),
				tableName, objectType];
		} else {
			reason = [NSString stringWithFormat:
				NSLocalizedString(@"The result object '%@' is not an ordinary table.", @"Failure reason when the expected result table name resolves to a view or other schema object; %@ is the table name."),
				tableName];
		}
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
			description, reason);
		return NO;
	}
	if (withoutRowID) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
			description,
			[NSString stringWithFormat:
				NSLocalizedString(@"The result object '%@' is not an ordinary table: WITHOUT ROWID tables have no rowid identity.", @"Failure reason when the result table is a WITHOUT ROWID table; %@ is the table name."),
				tableName]);
		return NO;
	}
	for (NSUInteger index = 0; index < actualNames.count; index++) {
		NSInteger hidden = actualHidden[index].integerValue;
		if (hidden == 0) continue;
		NSString *kind = hidden == 1
			? NSLocalizedString(@"hidden column", @"Failure reason when a result table contains a hidden virtual-table column.")
			: (hidden == 2
				? NSLocalizedString(@"generated virtual column", @"Failure reason when a result table contains a generated VIRTUAL column.")
				: (hidden == 3
					? NSLocalizedString(@"generated stored column", @"Failure reason when a result table contains a generated STORED column.")
					: [NSString stringWithFormat: NSLocalizedString(@"hidden column (flag %ld)", @"Failure reason when a result table column reports an unknown hidden flag; %ld is the flag."), (long)hidden]));
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
			description,
			[NSString stringWithFormat:
				NSLocalizedString(@"The result table '%1$@' contains the %2$@ '%3$@'; generated and hidden columns are not part of the published result schema.",
					@"Failure reason when a result table has a generated or hidden column; %1$@ table name, %2$@ column kind, %3$@ column name."),
				tableName, kind, actualNames[index]]);
		return NO;
	}
	// Explicit columns named rowid/_rowid_/oid shadow SQLite's implicit row
	// identity aliases (ascii case-insensitive).  MAD row reads use unqualified
	// rowid/ROWID, so such a physical table cannot address its rows reliably.
	for (NSString *actualName in actualNames) {
		NSString *lower = actualName.lowercaseString;
		if ([lower isEqualToString: @"rowid"] || [lower isEqualToString: @"_rowid_"] || [lower isEqualToString: @"oid"]) {
			if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
				description,
				[NSString stringWithFormat:
					NSLocalizedString(@"The result table '%1$@' defines an explicit column '%2$@' that shadows SQLite's rowid identity; MAD result tables must use the implicit rowid.",
						@"Failure reason when a result table column shadows a SQLite rowid alias; %1$@ table name, %2$@ column name."),
					tableName, actualName]);
			return NO;
		}
	}
	if (actualNames.count != columnNames.count) {
		if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
			description,
			[NSString stringWithFormat:
				NSLocalizedString(@"The result table '%1$@' has %2$lu columns but the column map expects %3$lu.",
					@"Failure reason when the result table's column count disagrees with the column map; %1$@ table name, %2$@ actual count, %3$@ expected count."),
				tableName, (unsigned long)actualNames.count, (unsigned long)columnNames.count]);
		return NO;
	}
	for (NSUInteger index = 0; index < columnNames.count; index++) {
		NSString *expectedName = columnNames[index];
		NSString *actualName = actualNames[index];
		if (![actualName isEqualToString: expectedName]) {
			if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
				description,
				[NSString stringWithFormat:
					NSLocalizedString(@"The result table's column %1$lu is '%2$@' but the column map expects '%3$@'.",
						@"Failure reason when a result table column name or order disagrees with the column map; %1$@ position, %2$@ actual name, %3$@ expected name."),
					(unsigned long)index + 1, actualName, expectedName]);
			return NO;
		}
		MADDataType logicalType = (MADDataType)logicalColumnTypes[index].integerValue;
		NSString *normalizedActual = MADSQLiteNormalizedDeclaredType(actualTypes[index]);
		NSArray<NSString *> *allowed = MADSQLiteAllowedDeclaredTypes(logicalType);
		if (![allowed containsObject: normalizedActual]) {
			if (error != NULL) *error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
				description,
				[NSString stringWithFormat:
					NSLocalizedString(@"The result column '%1$@' is declared as '%2$@' but its logical type %3$@ requires %4$@.",
						@"Failure reason when a result column's declared SQLite type contradicts its logical MAD type; %1$@ column name, %2$@ actual declared type, %3$@ logical type, %4$@ accepted declared types."),
					expectedName, actualTypes[index], NSStringFromMADDataType(logicalType),
					[allowed componentsJoinedByString: @", "]]);
			return NO;
		}
	}
	return YES;
}

+ (BOOL)verifyRowDatabaseFileIntegrity:(void *)databaseHandle
								   url:(NSURL *)fileURL
								 error:(NSError * __autoreleasing *)error {
	sqlite3 *database = (sqlite3 *)databaseHandle;
	NSString *path = fileURL.path;
	if (database == NULL) {
		if (error != NULL) {
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
				NSLocalizedString(@"The saved result could not be read.", @"Error when the result row database cannot be checked."),
				NSLocalizedString(@"The row database is not open.", @"Integrity check failure when the database handle is null."));
		}
		return NO;
	}
	if (path.length == 0) {
		if (error != NULL) {
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorFileNotFound,
				NSLocalizedString(@"The saved result could not be read.", @"Error when the result row database cannot be checked."),
				NSLocalizedString(@"The row database file has no path.", @"Integrity check failure when the database URL has no path."));
		}
		return NO;
	}
	BOOL isRegular = NO;
	unsigned long long fileSize = 0;
	BOOL exists = NO;
#if defined(_WIN32)
	NSDictionary *attributes = MADFileSystemAttributesAtPath(path);
	if (attributes != nil) {
		exists = YES;
		isRegular = [attributes[NSFileType] isEqualToString: NSFileTypeRegular];
		fileSize = [attributes[NSFileSize] unsignedLongLongValue];
	}
#else
	// POSIX verified connections expose a descriptor path (/dev/fd/N or
	// /proc/self/fd/N).  fstat() on that descriptor is thread-safe; pathname
	// stat() on /dev/fd/N is not (macOS intermittently reports EBADF when two
	// threads stat the same /dev/fd node), so parse the descriptor number and
	// fstat it directly.  Ordinary pathnames keep the existing stat semantics.
	const char *cpath = path.fileSystemRepresentation;
	const char *fdDigits = NULL;
	if (cpath != NULL) {
		if (strncmp(cpath, "/dev/fd/", 8) == 0) fdDigits = cpath + 8;
		else if (strncmp(cpath, "/proc/self/fd/", 14) == 0) fdDigits = cpath + 14;
	}
	BOOL usedDescriptor = NO;
	if (fdDigits != NULL && fdDigits[0] >= '0' && fdDigits[0] <= '9') {
		char *end = NULL;
		long descriptor = strtol(fdDigits, &end, 10);
		if (end != NULL && *end == '\0' && descriptor >= 0 && descriptor <= INT_MAX) {
			usedDescriptor = YES;
			struct stat fileStat;
			if (fstat((int)descriptor, &fileStat) == 0) {
				exists = YES;
				isRegular = S_ISREG(fileStat.st_mode);
				fileSize = (unsigned long long)fileStat.st_size;
			}
		}
	}
	if (!usedDescriptor && cpath != NULL) {
		struct stat fileStat;
		if (stat(cpath, &fileStat) == 0) {
			exists = YES;
			isRegular = S_ISREG(fileStat.st_mode);
			fileSize = (unsigned long long)fileStat.st_size;
		}
	}
#endif
	if (!exists) {
		if (error != NULL) {
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorFileNotFound,
				NSLocalizedString(@"The saved result could not be read.", @"Error when the result row database cannot be checked."),
				NSLocalizedString(@"The row database file is missing.", @"Integrity check failure when the row file does not exist."));
		}
		return NO;
	}
	if (!isRegular) {
		if (error != NULL) {
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
				NSLocalizedString(@"The saved result could not be read.", @"Error when the result row database cannot be checked."),
				NSLocalizedString(@"The row database is not a regular file.", @"Integrity check failure when the row path is not a regular file."));
		}
		return NO;
	}
	sqlite3_int64 pageSizeValue = 0;
	sqlite3_int64 pageCountValue = 0;
	NSString *reason = nil;
	MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindFileIntegrity);
	BOOL pageSizeOK = MADSQLitePragmaInteger(database, "PRAGMA page_size;", &pageSizeValue, &reason);
	BOOL pageCountOK = NO;
	if (pageSizeOK) {
		MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindFileIntegrity);
		pageCountOK = MADSQLitePragmaInteger(database, "PRAGMA page_count;", &pageCountValue, &reason);
	}
	if (!pageSizeOK || !pageCountOK) {
		if (error != NULL) {
			NSString *detail = [NSString stringWithFormat:
				NSLocalizedString(@"The row database header could not be read (%@).", @"Integrity check failure with the SQLite header read error."),
				reason.length > 0 ? reason : @"unknown error"];
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
				NSLocalizedString(@"The saved result row database is damaged or incomplete. Refresh the report to rebuild it.", @"Error when the row database header or file size is inconsistent."),
				detail);
		}
		return NO;
	}
	if (pageSizeValue < 512 || pageSizeValue > 65536 || (pageSizeValue & (pageSizeValue - 1)) != 0 || pageCountValue <= 0) {
		if (error != NULL) {
			NSString *detail = [NSString stringWithFormat:
				NSLocalizedString(@"SQLite reported page size %1$lld and %2$lld pages.", @"Integrity check failure detail with the reported page size and page count."),
				(long long)pageSizeValue, (long long)pageCountValue];
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
				NSLocalizedString(@"The saved result row database is damaged or incomplete. Refresh the report to rebuild it.", @"Error when the row database header or file size is inconsistent."),
				detail);
		}
		return NO;
	}
	unsigned long long pageSize = (unsigned long long)pageSizeValue;
	unsigned long long pageCount = (unsigned long long)pageCountValue;
	if (fileSize == 0 || fileSize % pageSize != 0 || fileSize / pageSize != pageCount) {
		if (error != NULL) {
			NSString *detail = [NSString stringWithFormat:
				NSLocalizedString(@"The row database file is %1$llu bytes but SQLite reports %2$llu pages of %3$llu bytes.", @"Integrity check failure detail when the file size disagrees with the SQLite page count."),
				fileSize, pageCount, pageSize];
			*error = MADSQLiteRowDatabaseIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
				NSLocalizedString(@"The saved result row database is damaged or incomplete. Refresh the report to rebuild it.", @"Error when the row database header or file size is inconsistent."),
				detail);
		}
		return NO;
	}
	return YES;
}

//  One column of the current row.  The returned class is the value's only type
//  tag downstream, and it is SQLite's storage class, not the schema's:
//  INTEGER/FLOAT -> NSNumber, TEXT -> NSString, BLOB -> NSData, NULL -> NSNull.
//  SQLite types values, not columns, so this reader can only report what the
//  insert path stored; it cannot guarantee the column's declared class.  The
//  contract (docs/project/registers/BUGS.md) is that the bind path stores one canonical class per
//  declared MADDataType; MADReportFormatter
//  +compareValue:withValue:forDataType: is the consumer that relies on it.
//  The error variant distinguishes a real SQL NULL (NSNull) from a value that
//  could not be decoded; callers that read published result rows use it so a
//  failed conversion is never presented as NULL.
+ (__kindof NSObject <NSCopying, NSSecureCoding> *)databaseResultValue:(void *)statement
														 columnNumber:(int)columnNumber
															 dataType:(MADDataType)dataType
																error:(NSError * __autoreleasing *)error {
	sqlite3_stmt *sqliteStatement = (sqlite3_stmt *)statement;
	if (sqliteStatement == NULL) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
										 code:MADDatabaseSqlite3ErrorExecuteFailed
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The query result could not be read.", @"Error when a result statement is missing.") }];
		}
		return nil;
	}
	int columnCount = sqlite3_column_count(sqliteStatement);
	if (columnNumber < 0 || columnNumber >= columnCount) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
										 code:MADDatabaseSqlite3ErrorExecuteFailed
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The query result could not be read.", @"Error when a result statement is missing."),
				NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
					NSLocalizedString(@"The result column %1$d is outside the %2$d returned columns.", @"Failure reason when a result column index is out of range."),
					columnNumber, columnCount] }];
		}
		return nil;
	}
	__kindof NSObject <NSCopying, NSSecureCoding> *raw = nil;
	int storageClass = sqlite3_column_type(sqliteStatement, columnNumber);
	switch (storageClass) { //http://www.sqlite.org/c3ref/c_blob.html
		case SQLITE_INTEGER:
			raw = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(sqliteStatement, columnNumber)];
			break;
		case SQLITE_FLOAT:
			raw = [[NSNumber alloc] initWithDouble: sqlite3_column_double(sqliteStatement, columnNumber)];
			break;
		case SQLITE_BLOB: {
			NSData *data = MADSQLiteResultData(sqliteStatement, columnNumber);
			if (data == nil) {
				if (error != NULL) *error = MADSQLiteValueConversionError(
					NSLocalizedString(@"The stored binary value could not be read.", @"Failure reason when a stored result blob cannot be read."));
				return nil;
			}
			raw = data;
			break;
		}
		case SQLITE_NULL:
			raw = [NSNull null];
			break;
		case SQLITE3_TEXT: {
			NSString *text = MADSQLiteResultText(sqliteStatement, columnNumber);
			if (text == nil) {
				sqlite3 *database = sqlite3_db_handle(sqliteStatement);
				BOOL memoryFailure = (database != NULL && sqlite3_errcode(database) == SQLITE_NOMEM);
				if (error != NULL) *error = MADSQLiteValueConversionError(
					memoryFailure
					? NSLocalizedString(@"The query result could not be read.", @"Failure reason when a stored result text value cannot be extracted.")
					: NSLocalizedString(@"The stored text value is not valid UTF-8.", @"Failure reason when stored result text cannot be decoded."));
				return nil;
			}
			raw = text;
			break;
		}
		default:
			if (error != NULL) *error = MADSQLiteValueConversionError(
				NSLocalizedString(@"The stored value has an unsupported storage class.", @"Failure reason when a SQLite result cell has an unknown storage type."));
			return nil;
	}
	if (dataType == MADDataTypeDecimal &&
		[raw isKindOfClass:[NSString class]]) {
		NSString *text = (NSString *)raw;
		if (!MADDecimalStringIsNonFinite(text)) {
			NSDecimalNumber *number = MADDecimalNumberFromString(text);
			if (number != nil) return number;
		}
	}
	if (!MADSQLiteStorageClassMatchesLogicalType(storageClass, dataType)) {
		if (error != NULL) *error = MADSQLiteValueConversionError(
			NSLocalizedString(@"The stored value's SQLite storage type does not match the result column's logical type.",
				@"Failure reason when a stored cell's SQLite storage class contradicts the logical result column type."));
		return nil;
	}
	return raw;
}

+ (__kindof NSObject <NSCopying, NSSecureCoding> *)databaseResultValue:(void *)statement columnNumber:(int)columnNumber dataType:(MADDataType)dataType {
	return [self databaseResultValue:statement columnNumber:columnNumber dataType:dataType error:NULL];
}

+ (__kindof NSObject <NSCopying, NSSecureCoding> *)databaseResultValue:(void *)statement columnNumber:(int)columnNumber {
	return [self databaseResultValue:statement columnNumber:columnNumber dataType:MADDataTypeUnknown error:NULL];
}

+ (NSObject <NSCopying, NSSecureCoding> *)databaseResultValueCast: (void * /* sqlite3_stmt * */)statement
												  forColumnNumber: (int)columnCounter
														 withType: (MADDataType)type {
	id columnValue;
	switch (type) {
			
		case MADDataTypeLong:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;
			
		case MADDataTypeLongLong:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;
			
		case MADDataTypeInt24:
		case MADDataTypeInteger:
			columnValue = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnCounter)];
			break;
			
		case MADDataTypeShort:
			columnValue = [[NSNumber alloc] initWithInt:sqlite3_column_int(statement, columnCounter)];
			break;
			
		case MADDataTypeImage:
		case MADDataTypeBlob: {
			columnValue = MADSQLiteResultData(statement, columnCounter) ?: [NSNull null];
			break;
		}
			
		case MADDataTypeFloat:
			columnValue = [[NSNumber alloc] initWithDouble: sqlite3_column_double(statement, columnCounter)];
			break;
			
		case MADDataTypeNumber:
		case MADDataTypeDouble:
			columnValue = [[NSNumber alloc] initWithDouble: sqlite3_column_double(statement, columnCounter)];
			break;

		case MADDataTypeDecimal:
			columnValue = [self databaseResultValue:statement
									   columnNumber:columnCounter
										   dataType:MADDataTypeDecimal];
			break;

		case MADDataTypeBit:
		case MADDataTypeVarChar:
		case MADDataTypeString:
		case MADDataTypeEnum:
		case MADDataTypeYear:
		case MADDataTypeSet: {
			columnValue = MADSQLiteResultText(statement, columnCounter) ?: [NSNull null];
			break;
		}
			
		case MADDataTypeUnknown:
		case MADDataTypeNull: {
			columnValue = [NSNull null];
			break;
		}
			
		case MADDataTypeTimeStamp:
		case MADDataTypeTime:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeGeometry:
		default: {
			//NSAssert(NO, @"Type is not expected...  Should really be encapsulated in MADDatabaseSqlite3: %lu", (unsigned long)type);
			if (sqlite3_column_type(statement, columnCounter) == SQLITE3_TEXT) {
				columnValue = MADSQLiteResultText(statement, columnCounter) ?: [NSNull null];
			}
			break;
		}
	}
	return columnValue;
}

+ (NSString *)sqlite3NativeType:(MADDataType)dataType {
	id columnAffinity;
	switch (dataType) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeEnum:
			columnAffinity = @"INTEGER";
			break;
		case MADDataTypeSet:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
		case MADDataTypeYear:
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeGeometry:
			columnAffinity = @"TEXT";
			break;
		case MADDataTypeImage:
		case MADDataTypeBlob:
			columnAffinity = @"NONE";
			break;
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			columnAffinity = @"REAL";
			break;
		case MADDataTypeDecimal:
			columnAffinity = @"TEXT MAD_DECIMAL COLLATE MAD_DECIMAL";
			break;
		case MADDataTypeNumber:
			columnAffinity = @"NUMERIC";
			break;
		case MADDataTypeUnknown:
		default:
			columnAffinity = @"TEXT";
			break;
	}
	return columnAffinity;
}

+ (BOOL)checkpointStoreAtURL:(NSURL *)storeURL {
	sqlite3 *database = NULL;
	NSString *storePath = storeURL.path;
	if (storePath.length > 0 &&
		![MADPrivateStorage registerActiveDatabaseAtURL: storeURL error: NULL]) {
		return NO;
	}
	if (sqlite3_open_v2(MADFileSystemSQLitePath(storePath), &database,
						SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
		if (database) sqlite3_close(database);
		if (storePath.length > 0) [MADPrivateStorage unregisterActiveDatabaseAtURL: storeURL];
		return NO;
	}

	sqlite3_busy_timeout(database, 5000);

	BOOL checkpointed = NO;
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, "PRAGMA wal_checkpoint(TRUNCATE);", -1, &statement, NULL) == SQLITE_OK) {
		// The result row's first column is 0 when the checkpoint completed and the WAL
		// was reset; it is 1 when another connection still held the database.
		if (sqlite3_step(statement) == SQLITE_ROW) {
			checkpointed = (sqlite3_column_int(statement, 0) == 0);
		}
		sqlite3_finalize(statement);
	}

	sqlite3_close(database);
	if (storePath.length > 0) [MADPrivateStorage unregisterActiveDatabaseAtURL: storeURL];
	return checkpointed;
}


+ (BOOL)copyDatabaseAtURL:(NSURL *)sourceURL
					toURL:(NSURL *)destinationURL
				  durable:(BOOL)durable
					error:(NSError * __autoreleasing *)error {
	if (sourceURL == nil || destinationURL == nil || !sourceURL.isFileURL || !destinationURL.isFileURL) {
		if (error) *error = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorConnectFailed
										   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The result database could not be copied.", @"Error when source or destination database URL is missing.") }];
		return NO;
	}
	NSString *sourcePath = sourceURL.path;
	if (sourcePath.length == 0) {
		if (error) *error = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorFileNotFound
										   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The result database could not be copied.", @"Error when the source database path is missing.") }];
		return NO;
	}
	if (![MADPrivateStorage registerActiveDatabaseAtURL: sourceURL error: error]) {
		return NO;
	}
	BOOL ok = [MADPrivateStorage writePrivateFileAtURL: destinationURL
											  durable: durable
												error: error
											   writer: ^BOOL(NSURL *temporaryURL, NSError * __autoreleasing *writerError) {
		sqlite3 *sourceDatabase = NULL;
		int openSource = sqlite3_open_v2(MADFileSystemSQLitePath(sourcePath), &sourceDatabase,
										 SQLITE_OPEN_READONLY, NULL);
		if (openSource != SQLITE_OK || sourceDatabase == NULL) {
			NSString *reason = sourceDatabase != NULL
				? [NSString stringWithUTF8String: sqlite3_errmsg(sourceDatabase)] : @"open failed";
			if (sourceDatabase != NULL) sqlite3_close(sourceDatabase);
			if (writerError) *writerError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
															   code: MADDatabaseSqlite3ErrorConnectFailed
														   userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The result database could not be copied.", @"Error when the source database cannot be opened for backup."),
				NSLocalizedFailureReasonErrorKey: reason ?: @"" }];
			return NO;
		}
		sqlite3_busy_timeout(sourceDatabase, 5000);
		sqlite3 *destinationDatabase = NULL;
		int openDestination = sqlite3_open_v2(MADFileSystemSQLitePath(temporaryURL.path), &destinationDatabase,
											  SQLITE_OPEN_READWRITE, NULL);
		if (openDestination != SQLITE_OK || destinationDatabase == NULL) {
			NSString *reason = destinationDatabase != NULL
				? [NSString stringWithUTF8String: sqlite3_errmsg(destinationDatabase)] : @"open failed";
			if (destinationDatabase != NULL) sqlite3_close(destinationDatabase);
			sqlite3_close(sourceDatabase);
			if (writerError) *writerError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
															   code: MADDatabaseSqlite3ErrorConnectFailed
														   userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The result database could not be copied.", @"Error when the private temporary database cannot be opened for backup."),
				NSLocalizedFailureReasonErrorKey: reason ?: @"" }];
			return NO;
		}
		sqlite3_busy_timeout(destinationDatabase, 5000);
		sqlite3_backup *backup = sqlite3_backup_init(destinationDatabase, "main", sourceDatabase, "main");
		BOOL success = NO;
		NSString *failureReason = nil;
		if (backup == NULL) {
			const char *message = sqlite3_errmsg(destinationDatabase);
			failureReason = message != NULL ? [NSString stringWithUTF8String: message] : @"backup initialization failed";
		} else {
			int stepResult = SQLITE_OK;
			int attempts = 0;
			do {
				stepResult = sqlite3_backup_step(backup, -1);
				if (stepResult == SQLITE_BUSY || stepResult == SQLITE_LOCKED) {
					sqlite3_sleep(10);
				}
				attempts++;
			} while ((stepResult == SQLITE_OK || stepResult == SQLITE_BUSY || stepResult == SQLITE_LOCKED) &&
					 attempts < 3000);
			int finishResult = sqlite3_backup_finish(backup);
			if (stepResult == SQLITE_DONE && finishResult == SQLITE_OK) {
				success = YES;
			} else {
				const char *message = sqlite3_errmsg(destinationDatabase);
				failureReason = message != NULL ? [NSString stringWithUTF8String: message] : @"backup failed";
			}
		}
		int closeDestination = sqlite3_close(destinationDatabase);
		int closeSource = sqlite3_close(sourceDatabase);
		if (success && (closeDestination != SQLITE_OK || closeSource != SQLITE_OK)) {
			success = NO;
			failureReason = @"database close failed after backup";
		}
		if (!success && writerError) {
			*writerError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The result database could not be copied.", @"Error when SQLite backup cannot complete."),
				NSLocalizedFailureReasonErrorKey: failureReason ?: @"" }];
		}
		return success;
	}];
	[MADPrivateStorage unregisterActiveDatabaseAtURL: sourceURL];
	return ok;
}
@end
