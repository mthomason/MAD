//
#import <Foundation/NSException.h>
//  MADDataTableFast.m
//  MAD
//
//  Created by Michael Thomason on 4/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>
#include <math.h>
#include <limits.h>
#import <MADFoundation/madlib.h>
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADApplicationProtocol.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataProtocol.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADAggregateDiagnostics.h>

#import <MADDataStructures/MADIndex.h>
#import <Foundation/NSIndexSet.h>
#import <Foundation/NSValue.h>
#import <dispatch/dispatch.h>

#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#import <MADSqlite3/sqlite3.h>
#import <MADSqlite3/MADQueryCacheDeleteAllFromTable.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADQuery.h>

#import <MADSqlite3/MADQueryCacheSelectLimitOffsetParamaters.h>

#import <MADSqlite3/MADQuerySelectItemsForGroup.h>
#import <MADSqlite3/MADQueryCacheIndexCreate.h>
#import <MADSqlite3/MADQueryCacheSelectLimitOffset.h>
#import <MADSqlite3/MADQueryCacheAddRow.h>
#import <MADSqlite3/MADQueryCacheIndexDrop.h>
#import <MADSqlite3/MADQueryCacheAddColumn.h>
#import <MADSqlite3/MADQueryCacheVacuum.h>
#import <MADSqlite3/MADQueryCacheDropTable.h>
#import <MADSqlite3/MADQueryCacheSelectRowId.h>
#import <MADSqlite3/MADQueryCacheSelectRowIds.h>

#import <MADSqlite3/MADQueryCacheAddRowParameters.h>
#import <MADSqlite3/MADQuerySelectParameters.h>
#import <MADSqlite3/MADQueryCacheIndexDropParameters.h>
#import <MADSqlite3/MADQueryCacheIndexCreateParameters.h>
#import <MADSqlite3/MADQueryParameters.h>

#import <MADSqlite3/MADDataTableObjectEnumerator.h>
#import <MADSqlite3/MADDataTableSingleColumnEnumerator.h>

#import <Foundation/NSNull.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSData.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>
#import <Foundation/NSKeyValueCoding.h>
#import <Foundation/NSKeyedArchiver.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSValue.h>

#import <MADFoundation/madlog.h>
#import <dispatch/dispatch.h>
#import <stdio.h>
#include <string.h>

static NSError *MADTableVerifiedFailure(NSInteger code, NSString *message) {
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message }];
}

static const char * MADQueueBulkAdd = "com.everydayapps.mad.cache.fast";
static os_log_t mlog;

// Windows GNUstep Clang does not capture method self in outlined @finally
// bodies; unlock through a captured lock local and a C helper.
static void MADVerifiedUnlockOperationLock(NSRecursiveLock *lock) {
	if (lock != nil) [lock unlock];
}

@interface MADDataTableStructuralObservation ()
@property (nonatomic, readwrite, copy, nullable) NSNumber *declaredRowCount;
@property (nonatomic, readwrite, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readwrite, assign) BOOL databaseFileIntegrityVerified;
@property (nonatomic, readwrite, assign) BOOL tableSchemaVerified;
@property (nonatomic, readwrite, assign) BOOL structurallyConsistent;
@property (nonatomic, readwrite, copy, nullable) NSString *failureReason;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@property (nonatomic, readwrite, assign) NSInteger failureSQLiteCode;
- (instancetype)initMADStructuralObservation;
@end

@implementation MADDataTableStructuralObservation
- (instancetype)initMADStructuralObservation {
	if (self = [super init]) {
		_declaredRowCount = nil;
		_observedRowCount = nil;
		_databaseFileIntegrityVerified = NO;
		_tableSchemaVerified = NO;
		_structurallyConsistent = NO;
		_failureReason = nil;
		_failureError = nil;
		_failureSQLiteCode = 0;
	}
	return self;
}
@end

@interface MADDataTableFast () <MADQueryParametersStandardProtocol, MADQueryParametersColumnKeysProtocol, MADQueryParametersColumnMetaProtocol, MADQueryParametersColumnDataProtocol>

#if __APPLE__
@property (nonatomic, readwrite, strong) dispatch_queue_t queueBulkAdd;
#else
// Dispatch objects are plain C pointers off Apple (os/object.h declines ObjC
// support outside Darwin), so ARC cannot own one.
@property (nonatomic, readwrite, assign) dispatch_queue_t queueBulkAdd;
#endif

@property (nonatomic, readwrite, strong) MADDatabaseSqlite3 *databaseForInserts;
@property (nonatomic, readwrite, strong) MADDatabaseSqlite3 *databaseForSelects;
// Engine-internal verified-result state (R1.0D2B).  When verifiedBinding is
// non-nil it was issued by the live verified-result owner for this exact entry,
// map and row URL; every SQLite connection and enumerator is acquired through
// that binding and no cache pathname is opened for this table's row database.
@property (nonatomic, readwrite, strong, nullable) id<MADVerifiedTableBinding> verifiedBinding;
// Engine-internal (R1.0D5), operation-scoped: set only through
// -adoptFreshEpochForVerifiedEntryGeneration: for the verified entry this table
// is bound to.  A verified full-stream enumerator then reuses the fresh
// whole-entry verification epoch established by the verified-result delivery
// for the current render operation instead of hashing the row file again.
@property (nonatomic, assign) BOOL verifiedStreamReusesFreshEpoch;
@property (nonatomic, readwrite, strong, nullable) id<MADVerifiedRowLease> verifiedTableLease;
@property (nonatomic, readwrite, strong, nullable) NSRecursiveLock *verifiedOperationLock;
@property (nonatomic, readwrite, copy, nullable) NSError *storageError;
// YES when the cache plist carried a legacy absolute row database location.
// Such a location is validated read-only and never tightened.
@property (nonatomic, assign) BOOL historicalAbsoluteRowURL;

@property (nonatomic, readwrite, strong) MADQueryCacheAddRow *bulkInsertQuery;
@property (nonatomic, readwrite, strong) NSMutableArray <MADDatabaseDataBinding *> *binaryBindings;

@property (nonatomic, readwrite, strong, nullable) NSURL *urlFastCache;
// Set by -initWithId:cacheDirectory: when a caller (a test, say) supplies the cache
// directory itself.  Until then the URL is resolved from the cache delegate.
@property (nonatomic, readwrite, strong, nullable) NSURL *cacheDirectory;
@property (nonatomic, readwrite, strong) NSMutableIndexSet *groupKeyIndexes;
@property (nonatomic, readwrite, strong) MADIndex *lastDataForCacheId;

@property (nonatomic, readwrite, strong) id rowDataLastInserted;

@property (nonatomic, readwrite, assign) BOOL bulkInsertLoop;
@property (nonatomic, readwrite, assign) BOOL sortDescriptorsSet;
// YES once this table has loaded an existing cache/retained generation.  Its
// row database is opened WITHOUT SQLITE_OPEN_CREATE (read-only) so a missing or
// pruned row file fails cleanly instead of creating an empty database.
@property (nonatomic, readwrite, assign) BOOL readOnlyCache;
// Legacy version-1 receipts may describe a zero-row result whose row file is
// an empty (never-materialized) SQLite file.  Only loadWithPlist enables this
// allowance, and only while the plist's row counter is zero.
@property (nonatomic, assign) BOOL allowEmptyZeroRowRowFile;

// Closes both SQLite connections and finalizes the prepared statements.  Does
// not touch storageError.  Used by reopen/load before any state transition and
// by public -closeConnections.
- (void)detachConnections;
- (BOOL)lockForVerifiedOperation;
- (void)unlockVerifiedOperation:(BOOL)locked;
- (void)clearVerifiedState;
- (void)handleVerifiedLeaseInvalidation;
- (BOOL)reopenVerifiedConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)outError;
- (BOOL)prepareVerifiedAccessWithFreshContentVerification:(BOOL)fresh
													error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)canReadVerifiedLockedWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)loadPlistInternal:(nonnull NSDictionary *)plist
	  structuralObservation:(MADDataTableStructuralObservation * _Nullable)observation
					error:(NSError * _Nullable __autoreleasing * _Nullable)outError;
- (BOOL)recountRowsWithObservation:(MADDataTableStructuralObservation * _Nullable)observation
					 observedCount:(NSUInteger * _Nullable)outCount
							 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (nullable id<MADVerifiedRowLease>)newVerifiedLeaseWithFreshContentVerification:(BOOL)fresh
																		   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
// YES (and fills error when supplied) when the table is in a stored failure
// state; error-aware readers/writers call this before touching SQLite.
- (BOOL)reportStorageError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)recordStorageFailure:(NSError * _Nullable)error;

// The row insert itself.  -addRow:error: runs this under queueBulkAdd so a running
// bulk insert cannot race -endBulkInsert's teardown of the prepared statement.
- (bool)insertRow:(NSArray<id> *)row error:(NSError * __autoreleasing *)error;
// Column metadata resolved once per bulk insert so the per-row bind loop does not
// hash a column key and dictionary lookup twice for every cell.
- (NSArray<MADDataColumn *> *)resolvedBulkColumns;
// Asks the cache file how many rows it actually holds.  Returns NO and fills
// `error` when the file is structurally inconsistent, the expected result table
// cannot be queried, or SQLite fails while counting; `outCount` is written only
// on success.  A successful zero count is reported as YES with 0.
- (BOOL)recountRowsWithError:(NSError * _Nullable __autoreleasing *)error
			   observedCount:(NSUInteger *)outCount;

// The directory this table's cache file belongs in: whichever one the caller set,
// else the cache delegate's, else the application group's cache directory.
- (NSURL *)cacheDirectoryURL;
// Turns what a cache plist or keyed archive stored into this table's cache URL.  A
// file name is resolved against -cacheDirectoryURL; a legacy absolute URL is kept
// only while the directory it names still exists.  nil asks -urlFastCache to build
// one.  See the note in -loadWithPlist:error:.
- (NSURL *)cacheUrlForStoredValue:(nullable NSString *)stored;

@end

// Bind a value that is already in the canonical class for its column's declared
// type.  The full MADDatabaseDataBinding path still owns decimal canonicalisation,
// date parsing, coercion and violation logging; this only skips constructing a
// binding object per cell for the common, already-canonical cases.  `handled` is
// NO when the caller must use that full path.
static int MADDataTableFastBindCanonicalValue(id value,
											  MADDataType declaredType,
											  sqlite3_stmt *statement,
											  int columnNumber,
											  BOOL *handled) {
	if (handled != NULL) *handled = NO;
	if (value == nil || [value isKindOfClass:[NSNull class]]) {
		if (handled != NULL) *handled = YES;
		return sqlite3_bind_null(statement, columnNumber);
	}
	if ([value isKindOfClass:[NSNumber class]]) {
		NSNumber *number = (NSNumber *)value;
		switch (declaredType) {
			case MADDataTypeBit:
			case MADDataTypeInteger:
			case MADDataTypeShort:
			case MADDataTypeLong:
			case MADDataTypeLongLong:
			case MADDataTypeInt24:
			case MADDataTypeEnum: {
				// Exact integral NSNumbers bind directly.  NSDecimalNumber, fractional
				// or out-of-range values and unknown subclasses fall to the validated
				// MADDatabaseDataBinding path, which refuses what cannot be represented.
				const char *type = number.objCType;
				if (type == NULL) return SQLITE_OK;
				switch (type[0]) {
					case 'c': case 's': case 'i': case 'l': case 'q': {
						if (handled != NULL) *handled = YES;
						return sqlite3_bind_int64(statement, columnNumber, number.longLongValue);
					}
					case 'B': {
						long long integral = number.longLongValue;
						if (integral != 0 && integral != 1) return SQLITE_OK;
						if (handled != NULL) *handled = YES;
						return sqlite3_bind_int64(statement, columnNumber, integral);
					}
					case 'C': case 'S': case 'I': case 'L': case 'Q': {
						unsigned long long unsignedValue = number.unsignedLongLongValue;
						if (unsignedValue > (unsigned long long)LLONG_MAX) return SQLITE_OK;
						if (handled != NULL) *handled = YES;
						return sqlite3_bind_int64(statement, columnNumber, (sqlite3_int64)unsignedValue);
					}
					case 'f': case 'd': {
						if ([number isKindOfClass:[NSDecimalNumber class]]) return SQLITE_OK;
						double numeric = number.doubleValue;
						if (!isfinite(numeric) || trunc(numeric) != numeric ||
							numeric < -9223372036854775808.0 || numeric >= 9223372036854775808.0) {
							return SQLITE_OK;
						}
						if (handled != NULL) *handled = YES;
						return sqlite3_bind_int64(statement, columnNumber, (sqlite3_int64)numeric);
					}
					default:
						return SQLITE_OK;
				}
			}
			case MADDataTypeFloat:
			case MADDataTypeDouble:
			case MADDataTypeNumber: {
				double numeric = number.doubleValue;
				if (!isfinite(numeric) || (numeric == 0.0 && signbit(numeric))) return SQLITE_OK;
				if (handled != NULL) *handled = YES;
				return sqlite3_bind_double(statement, columnNumber, numeric);
			}
			default:
				return SQLITE_OK;
		}
	}
	if ([value isKindOfClass:[NSString class]]) {
		switch (declaredType) {
			// Date, DateTime, Time and TimeStamp are parsed to an epoch by
			// MADDatabaseDataBinding; only the plain text types take this path.
			case MADDataTypeString:
			case MADDataTypeVarChar:
			case MADDataTypeGeometry:
			case MADDataTypeSet:
			case MADDataTypeYear: {
				NSString *text = (NSString *)value;
				NSUInteger units = text.length;
				if (units == 0) {
					if (handled != NULL) *handled = YES;
					return sqlite3_bind_text(statement, columnNumber, "", 0, SQLITE_TRANSIENT);
				}
				// Short ASCII text needs one copy and no strlen: its UTF-16 code units are
				// its exact UTF-8 bytes.  Non-ASCII and long text take the exact encoder
				// below, which preserves embedded NULs and refuses invalid UTF-8.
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
						if (handled != NULL) *handled = YES;
						return sqlite3_bind_text(statement, columnNumber, asciiBytes,
												 (int)units, SQLITE_TRANSIENT);
					}
				}
				NSUInteger byteLength = [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
				if (byteLength == 0 || byteLength > (NSUInteger)INT_MAX) return SQLITE_OK;
				const char *utf8 = text.UTF8String;
				if (utf8 == NULL) return SQLITE_OK;
				if (handled != NULL) *handled = YES;
				return sqlite3_bind_text(statement, columnNumber, utf8,
										 (int)byteLength, SQLITE_TRANSIENT);
			}
			default:
				return SQLITE_OK;
		}
	}
	if ([value isKindOfClass:[NSData class]]) {
		if (declaredType == MADDataTypeBlob || declaredType == MADDataTypeImage) {
			NSData *data = (NSData *)value;
			NSUInteger length = data.length;
			if (length > (NSUInteger)INT_MAX) return SQLITE_OK;
			const void *bytes = data.bytes;
			if (length > 0 && bytes == NULL) return SQLITE_OK;
			const void *safeBytes = length > 0 ? bytes : (const void *)"";
			if (handled != NULL) *handled = YES;
			return sqlite3_bind_blob(statement, columnNumber, safeBytes,
									 (int)length, SQLITE_TRANSIENT);
		}
	}
	return SQLITE_OK;
}
static BOOL MADDataTableFastValueIsUnrepresentable(MADResult *value, MADDataType dataType) {
	if (value == nil) return YES;
	if (dataType == MADDataTypeDecimal && [value isKindOfClass:[NSString class]]) return YES;
	if ([value isKindOfClass:[NSNumber class]]) {
		// NSDecimalNumber values from the cache are built only from finite decimal
		// text; skip the expensive double conversion that would also overflow
		// valid large decades.
		if ([value isKindOfClass:[NSDecimalNumber class]]) return NO;
		const char *type = [(NSNumber *)value objCType];
		if (type != NULL && (type[0] == 'd' || type[0] == 'f')) {
			double numeric = [(NSNumber *)value doubleValue];
			if (!isfinite(numeric)) return YES;
		}
	}
	return NO;
}

static NSError *MADDataTableFastColumnRepresentationError(NSString *columnIdentifier) {
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorValueUnrepresentable
						   userInfo:@{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted."),
		NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
			NSLocalizedString(@"The value for column '%@' could not be converted.", @"Failure reason naming the column whose group-key value could not be represented."),
			columnIdentifier ?: @"?"],
	}];
}

static NSError *MADDataTableFastBindingError(NSError *underlying, NSString *columnIdentifier) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted.");
	NSString *reason = underlying.localizedFailureReason ?: underlying.localizedDescription;
	if (columnIdentifier.length > 0) {
		NSString *prefix = [NSString stringWithFormat:
			NSLocalizedString(@"The value for column '%@' could not be converted.", @"Failure reason naming the column whose group-key value could not be represented."),
			columnIdentifier];
		info[NSLocalizedFailureReasonErrorKey] = reason.length > 0 ? [prefix stringByAppendingFormat:@" %@", reason] : prefix;
	} else if (reason.length > 0) {
		info[NSLocalizedFailureReasonErrorKey] = reason;
	}
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorValueUnrepresentable
						   userInfo:info];
}

static NSError *MADDataTableFastBindingErrorFromError(NSError *error) {
	if (![error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] ||
		error.code != MADDatabaseSqlite3ErrorValueUnrepresentable) {
		return nil;
	}
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	if ([underlying.domain isEqualToString:MADDatabaseDataBindingErrorDomain]) {
		return underlying;
	}
	if ([underlying.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
		underlying.code == MADDatabaseSqlite3ErrorValueUnrepresentable) {
		NSError *nested = underlying.userInfo[NSUnderlyingErrorKey];
		if ([nested.domain isEqualToString:MADDatabaseDataBindingErrorDomain]) {
			return nested;
		}
	}
	return nil;
}

// SQLite row ids are signed 64-bit values.  Project the rowid as an explicit
// column and read it from a validated position: SQLite answers 0 for an
// out-of-range column, and earlier int boxing truncated anything beyond 32 bits.
static NSNumber * _Nullable MADDataTableFastRowIDValue(sqlite3_stmt *statement, int columnIndex) {
	if (statement == NULL) return nil;
	int columnCount = sqlite3_column_count(statement);
	if (columnIndex < 0 || columnIndex >= columnCount) return nil;
	return [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(statement, columnIndex)];
}

static NSError *MADDataTableFastUnexpectedColumnLayoutError(NSString *detail) {
	os_log_error(mlog, "[MADDataTableFast] unexpected result column layout: %@", detail ?: @"?");
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorExecuteFailed
						   userInfo:@{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted.") }];
}

static NSError *MADDataTableFastResultIntegrityError(NSInteger code, NSString *description, NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain code:code userInfo:info];
}

static NSError *MADDataTableFastColumnReadError(NSError *underlying, NSString *columnIdentifier) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = underlying.localizedDescription
		?: NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted.");
	NSString *reason = underlying.localizedFailureReason;
	NSString *prefix = [NSString stringWithFormat:
		NSLocalizedString(@"The value for column '%@' could not be converted.", @"Failure reason naming the column whose group-key value could not be represented."),
		columnIdentifier ?: @"?"];
	if (reason.length > 0 && ![reason isEqualToString: prefix]) {
		info[NSLocalizedFailureReasonErrorKey] = [NSString stringWithFormat:@"%@ %@", prefix, reason];
	} else if (reason.length > 0) {
		info[NSLocalizedFailureReasonErrorKey] = reason;
	} else {
		info[NSLocalizedFailureReasonErrorKey] = prefix;
	}
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorValueUnrepresentable
						   userInfo:info];
}

@implementation MADDataTableFast {
	sqlite3_stmt *_statementInsert;
	NSArray<MADDataColumn *> *_bulkInsertColumns;
	// Prepared, parameterized select per column ("SELECT c<name> FROM t<tag> WHERE
	// rowid = ?"), reused across -dataForRow:column:error: calls so a page draw pays
	// one prepare per column instead of one per cell.  Finalized on dealloc and
	// dropped whenever the connection or the table is rebuilt.
	NSMutableDictionary<NSString *, NSValue *> *_selectStatementsByColumn;
	dispatch_once_t _verifiedOperationLockOnce;
}

- (void)prepareForReadOnlyCache {
	self.readOnlyCache = YES;
}

+ (void)initialize {
	if (self == [MADDataTableFast self]) {
		NSString *name = NSStringFromClass([MADDataTableFast class]);
		mlog = os_log_create("com.mad", name.UTF8String);
		os_log_debug(mlog, "%@ logging initialized.", name);
	}
}

+ (NSString *)keyUrlFastCache { return NSStringFromSelector(@selector(urlFastCache)); }
+ (NSString *)keyTag { return NSStringFromSelector(@selector(tag)); }
+ (NSString *)keyBulkInsertLoop { return NSStringFromSelector(@selector(bulkInsertLoop)); }
+ (NSString *)keySortDescriptorsSet { return NSStringFromSelector(@selector(sortDescriptorsSet)); }
+ (NSString *)keyGroupKeys { return NSStringFromSelector(@selector(groupKeyIndexes)); }
+ (NSString *)keyColumns { return NSStringFromSelector(@selector(columns)); }

+ (NSDictionary *)newQueryDefinitionSelect: (NSArray *)columnKeys
								 tableName: (NSString *)tableName
						   sortDescriptors: (NSArray *)sortDescriptors {
	NSNumber *keyColumnKeys = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersColumnKeys];
	NSNumber *keyTableName = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersTableNames];
	NSNumber *keySortDescriptors = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersSortDesc];
	NSDictionary *definition = [[NSDictionary alloc] initWithObjectsAndKeys:
								columnKeys, keyColumnKeys,
								tableName, keyTableName,
								sortDescriptors, keySortDescriptors,
								nil];
	return definition;
}

+ (NSDictionary *)newQueryDefinitionSelect:(NSDictionary *)queryDefinationSelect
								 withLimit:(NSUInteger)limit
								 andOffset:(NSUInteger)offset
								 dropRowid:(BOOL)droprowid {
	NSMutableDictionary *queryDefination = [[NSMutableDictionary alloc] initWithDictionary:queryDefinationSelect];
	NSNumber *limitw = [[NSNumber alloc] initWithUnsignedInteger: limit];
	NSNumber *offsetw = [[NSNumber alloc] initWithUnsignedInteger: offset];
	NSNumber *keyLimit = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersLimit];
	NSNumber *keyOffset = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersOffset];
	queryDefination[keyLimit] = limitw;
	queryDefination[keyOffset] = offsetw;
	if (droprowid) {
		NSNumber *keyDropRow = [[NSNumber alloc] initWithShort: MADQueryCacheSelectLimitOffsetParamatersDropRowid];
		queryDefination[keyDropRow] = @YES;
	}
	return  queryDefination;
	
}

+ (NSDictionary *)newQueryDefinitionSelect:(NSDictionary *)queryDefinationSelect
								 withLimit:(NSUInteger)limit
								 andOffset:(NSUInteger)offset {
	return [self newQueryDefinitionSelect:queryDefinationSelect withLimit:limit
								andOffset:offset
								dropRowid:NO];
}

- (void)dealloc {
	if (_verifiedBinding != nil) {
		[self detachConnections];
	}
	if (_statementInsert) {
		sqlite3_finalize(_statementInsert);
		_statementInsert = NULL;
	}
	[self invalidateSelectStatementCache];
}

- (instancetype)initWithId:(NSUInteger)objectId {
	return [self initWithId:objectId fromCache:YES];
}

- (instancetype)initWithId:(NSUInteger)objectId cacheDirectory:(NSURL *)cacheDirectory {
	return [self initWithId:objectId cacheFileIdentifier:nil cacheDirectory:cacheDirectory];
}

- (instancetype)initWithId:(NSUInteger)objectId
		cacheFileIdentifier:(NSString *)cacheFileIdentifier
			 cacheDirectory:(NSURL *)cacheDirectory {
	if (self = [self initWithId:objectId fromCache:YES]) {
		_cacheFileIdentifier = [cacheFileIdentifier copy];
		self.cacheDirectory = cacheDirectory;
		if (cacheDirectory != nil) {
			[self reopenDbConnection];
		}
	}
	return self;
}

- (instancetype)initWithId:(NSUInteger)objectId fromCache:(BOOL)fromCache {
	if (self = [super initWithId:objectId fromCache:fromCache]) {
		
		dispatch_queue_t queue = dispatch_queue_create(MADQueueBulkAdd, DISPATCH_QUEUE_SERIAL);
		self.queueBulkAdd = queue;
		
		_bulkInsertLoop = NO;
		self.tag = objectId;
		_sortDescriptorsSet = NO;
		
		NSMutableIndexSet *groupKeyIndexes = [[NSMutableIndexSet alloc] init];
		self.groupKeyIndexes = groupKeyIndexes;
	}
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [super initWithCoder:decoder]) {
		
		dispatch_queue_t queue = dispatch_queue_create(MADQueueBulkAdd, DISPATCH_QUEUE_SERIAL);
		self.queueBulkAdd = queue;
		
		NSString *storedCache = [decoder decodeObjectForKey: [MADDataTableFast keyUrlFastCache]];
		self.urlFastCache = [self cacheUrlForStoredValue: storedCache];
		
		NSNumber *tag = [decoder decodeObjectForKey: [MADDataTableFast keyTag]];
		self.tag = tag.unsignedIntegerValue;
		
		_bulkInsertLoop = [decoder decodeBoolForKey: [MADDataTableFast keyBulkInsertLoop]];
		_sortDescriptorsSet = [decoder decodeBoolForKey: [MADDataTableFast keySortDescriptorsSet]];
		
		NSIndexSet *groupKeysArray = [decoder decodeObjectForKey: [MADDataTableFast keyGroupKeys]];
		NSMutableIndexSet *groupKeys = [[NSMutableIndexSet alloc] initWithIndexSet: groupKeysArray];
		self.groupKeyIndexes = groupKeys;
		
	}
	return self;
}

- (void)encodeWithCoder:(NSCoder *)encoder {
	[super encodeWithCoder:encoder];
	
	// The file name alone, never the absolute URL: see -copyPlist and docs/project/registers/BUGS.md.
	[encoder encodeObject: self.urlFastCache.lastPathComponent forKey: [MADDataTableFast keyUrlFastCache]];
	
	NSNumber *objid = [[NSNumber alloc] initWithUnsignedInteger: self.tag];
	[encoder encodeObject: objid forKey: [MADDataTableFast keyTag]];
	[encoder encodeBool: _bulkInsertLoop forKey: [MADDataTableFast keyBulkInsertLoop]];
	[encoder encodeBool: _sortDescriptorsSet forKey: [MADDataTableFast keySortDescriptorsSet]];
	
}

- (NSDictionary *)copyPlist {
	NSDictionary *superPlist = [super copyPlist];
	NSMutableDictionary *plist = [[NSMutableDictionary alloc] initWithDictionary:superPlist];
	
	NSURL *urlFastCache = self.urlFastCache;
	if (urlFastCache == nil) {
		os_log_error(mlog, "urlFastCache is nil.");
	}
	NSAssert(urlFastCache != nil, @"We need a url.");

	// The file name alone.  An absolute URL also names the application's data
	// container, whose UUID changes on reinstall, so a path written today points
	// into a directory that may be gone by the time it is read -- which took the
	// app down on the first document tap.  The container in use is what
	// -cacheUrlForStoredValue: resolves the name against.  See docs/project/registers/BUGS.md.
	NSString *filename = urlFastCache.lastPathComponent;
	NSAssert(filename != nil, @"We need a path.");
	plist[[MADDataTableFast keyUrlFastCache]] = [[NSString alloc] initWithString: filename];
	
	NSNumber *tag = [[NSNumber alloc] initWithUnsignedInteger: self.tag];
	plist[[MADDataTableFast keyTag]] = tag;
	
	NSNumber *bulkInsert = [[NSNumber alloc] initWithBool:_bulkInsertLoop];
	plist[[MADDataTableFast keyBulkInsertLoop]] = bulkInsert;
	
	if (self.groupKeyIndexes != nil) {
		NSError *error = nil;
#if __APPLE__
		NSData *data = [NSKeyedArchiver archivedDataWithRootObject:self.groupKeyIndexes requiringSecureCoding:YES error:&error];
#else
		// GNUstep has no secure coding and the strict archive is nil; the
		// permissive archive is the same coder without the hardening.
		NSData *data = [NSKeyedArchiver archivedDataWithRootObject:self.groupKeyIndexes requiringSecureCoding:NO error:&error];
#endif
		if (error != nil) {
			os_log_error(mlog, "%s: NSKeyedArchiver Error: %@", __PRETTY_FUNCTION__, error);
		} else if (data) {
			[plist setObject:data forKey:[MADDataTableFast keyGroupKeys]];
		}
	} else {
		os_log_error(mlog, "%s: groupKeyIndexes is nil.", __PRETTY_FUNCTION__);
	}
	
	NSNumber *sortSet = [[NSNumber alloc] initWithBool:_sortDescriptorsSet];
	NSString *keySortDescriptorsSet = [MADDataTableFast keySortDescriptorsSet];
	plist[keySortDescriptorsSet] = sortSet;
	return plist;
}

- (NSRecursiveLock *)verifiedOperationLock {
	dispatch_once(&_verifiedOperationLockOnce, ^{
		_verifiedOperationLock = [[NSRecursiveLock alloc] init];
	});
	return _verifiedOperationLock;
}

- (BOOL)lockForVerifiedOperation {
	if (self.verifiedBinding == nil) return NO;
	[self.verifiedOperationLock lock];
	return YES;
}

- (void)unlockVerifiedOperation:(BOOL)locked {
	if (locked) [self.verifiedOperationLock unlock];
}

- (void)detachConnections {
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		[self invalidateSelectStatementCache];
		if (_statementInsert != NULL) {
			sqlite3_finalize(_statementInsert);
			_statementInsert = NULL;
		}
		_bulkInsertColumns = nil;
		[self.databaseForInserts closeDatabaseConnectionIfOpen];
		[self.databaseForSelects closeDatabaseConnectionIfOpen];
		self.databaseForInserts = nil;
		self.databaseForSelects = nil;
		id<MADVerifiedRowLease> lease = _verifiedTableLease;
		_verifiedTableLease = nil;
		if (lease != nil) {
			[lease setCancellationHandler:nil];
			[lease releaseLease];
		}
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

- (BOOL)isVerifiedResult {
	return self.verifiedBinding != nil;
}

- (void)clearVerifiedState {
	[self detachConnections];
	self.verifiedBinding = nil;
	self.verifiedStreamReusesFreshEpoch = NO;
}

- (BOOL)adoptFreshEpochForVerifiedEntryGeneration:(NSString *)entryGeneration {
	// Operation-scoped internal control: only the table's own verified binding
	// for the named entry generation may authorize reuse of the fresh epoch
	// the delivery established.  An ordinary table or a mismatched generation
	// is refused.
	if (entryGeneration.length == 0 || self.verifiedBinding == nil) return NO;
	NSString *boundGeneration = self.verifiedBinding.entryGeneration;
	if (boundGeneration == nil || ![boundGeneration isEqualToString:entryGeneration]) return NO;
	self.verifiedStreamReusesFreshEpoch = YES;
	return YES;
}

// Called from the lease invalidation callback after the owner released its
// internal locks.  Acquire only the table reader lock to publish failure and
// detach the selects connection; never call lease validation under this lock.
- (void)handleVerifiedLeaseInvalidation {
	if (![self lockForVerifiedOperation]) return;
	NSRecursiveLock *verifiedOperationLock = self.verifiedOperationLock;
	@try {
		id<MADVerifiedRowLease> lease = self.verifiedTableLease;
		NSError *failure = lease.failureError;
		if (failure != nil) [self recordStorageFailure: failure];
		[self invalidateSelectStatementCache];
		// Close the verified SQLite connection without releasing the lease a second
		// time from inside its own invalidation callback.
		MADDatabaseSqlite3 *selects = self.databaseForSelects;
		if (selects != nil) {
			[selects closeDatabaseConnectionIfOpen];
			self.databaseForSelects = nil;
		}
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

// Lock order for the table:
//   lease validation/core locks (state.verificationLock -> handle._lock -> lease._leaseLock)
//   verifiedOperationLock -> SQLite connections/statement cache only.
// Never hold verifiedOperationLock while revalidating/admitting/opening; the
// reader lock is not revalidated under itself and invalidation callbacks can
// always acquire it without waiting on a thread that waits for a core lock.
- (BOOL)prepareVerifiedAccessWithFreshContentVerification:(BOOL)fresh
													error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (self.verifiedBinding == nil) return YES;
	id<MADVerifiedRowLease> lease = nil;
	BOOL locked = [self lockForVerifiedOperation];
	if (locked) {
		lease = self.verifiedTableLease;
		[self unlockVerifiedOperation:YES];
	}
	if (lease == nil) {
		NSError *failure = self.storageError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
		if (error != NULL) *error = failure;
		return NO;
	}
	NSError *leaseError = nil;
	if (!lease.isValid || ![lease revalidateWithFreshContentVerification:fresh error:&leaseError]) {
		NSError *failure = leaseError ?: lease.failureError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer valid.");
		BOOL tableLocked = [self lockForVerifiedOperation];
		if (tableLocked) {
			[self recordStorageFailure: failure];
			[self invalidateSelectStatementCache];
			MADDatabaseSqlite3 *selects = self.databaseForSelects;
			if (selects != nil) {
				[selects closeDatabaseConnectionIfOpen];
				self.databaseForSelects = nil;
			}
			[self unlockVerifiedOperation:YES];
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	return YES;
}

// Called while verifiedOperationLock is held.  Checks the published state
// without taking any core lock; a lease invalidated between prepare and the
// reader lock is refused here before SQLite is touched.
- (BOOL)canReadVerifiedLockedWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (self.verifiedBinding == nil) return YES;
	id<MADVerifiedRowLease> lease = self.verifiedTableLease;
	if (lease != nil && lease.isValid) return YES;
	NSError *failure = lease.failureError ?: self.storageError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer valid.");
	[self recordStorageFailure: failure];
	[self invalidateSelectStatementCache];
	MADDatabaseSqlite3 *selects = self.databaseForSelects;
	if (selects != nil) {
		[selects closeDatabaseConnectionIfOpen];
		self.databaseForSelects = nil;
	}
	if (error != NULL) *error = failure;
	return NO;
}

- (BOOL)reportStorageError:(NSError * __autoreleasing *)error {
	NSError *stored = self.storageError;
	if (stored == nil) return NO;
	if (error != NULL) *error = [stored copy];
	return YES;
}

- (void)recordStorageFailure:(NSError *)error {
	if (error == nil) return;
	self.storageError = [error copy];
}

// A managed URL derived from MADURLFactory lives under the shared Caches root
// or an Apple app-group Cache container.  If namespace preparation failed
// (a symlink, foreign owner or pre-existing unmanaged directory) the factory
// still returns the URL for document-only callers, so managed consumers must
// verify the directory again before opening SQLite files in it.  Caller-
// supplied temporary directories keep their existing contract.
static BOOL MADDataTableFastPathIsCallerTemporary(NSString *path) {
	if (path.length == 0) return NO;
	static NSString *temporary = nil;
	static NSString *homeTemporary = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		temporary = NSTemporaryDirectory().stringByStandardizingPath;
		homeTemporary = [[NSHomeDirectory() stringByAppendingPathComponent:@"tmp"] stringByStandardizingPath];
	});
	NSString *standard = path.stringByStandardizingPath;
	if (temporary.length > 0 && ([standard isEqualToString:temporary] ||
								 [standard hasPrefix:[temporary stringByAppendingString:@"/"]])) return YES;
	if (homeTemporary.length > 0 && ([standard isEqualToString:homeTemporary] ||
									 [standard hasPrefix:[homeTemporary stringByAppendingString:@"/"]])) return YES;
	return NO;
}

static BOOL MADDataTableFastPrepareStorageDirectory(NSURL *fileURL, BOOL readOnly, NSError **outError) {
	NSURL *parent = fileURL.URLByDeletingLastPathComponent;
	NSString *parentPath = parent.path;
	if (parentPath.length == 0) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:MADPrivateStorageErrorDomain
											 code:MADPrivateStorageErrorInvalidPath
										 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The row cache directory could not be resolved.", @"Error when a row cache file has no parent directory.") }];
		}
		return NO;
	}
	if (MADDataTableFastPathIsCallerTemporary(parentPath)) return YES;
	if (readOnly) {
		if ([MADPrivateStorage managedDirectoryIsPrivateAtURL:parent]) return YES;
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:MADPrivateStorageErrorDomain
											 code:MADPrivateStorageErrorInsecurePermissions
										 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The cached result directory is not owner-private; it was refused without modification.",
					@"Error when a read-only cache load names a directory that failed privacy preparation."),
				NSFilePathErrorKey: parentPath }];
		}
		return NO;
	}
	NSError *directoryError = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:parent createIfMissing:YES error:&directoryError]) {
		if (outError != NULL) {
			*outError = directoryError ?: [NSError errorWithDomain:MADPrivateStorageErrorDomain
															  code:MADPrivateStorageErrorIO
														  userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The cached result directory could not be prepared privately.",
					@"Error when the row cache directory failed privacy preparation."),
				NSFilePathErrorKey: parentPath }];
		}
		return NO;
	}
	return YES;
}

// The file a cache is read from sits beside the .maddb, so its directory is this
// table's cache directory and is what a stored file name is resolved against.  That
// is the container-independence the format fix is for: the name travels, the
// container does not.  See -cacheUrlForStoredValue:.
- (BOOL)loadFromCacheWithUrl:(NSURL *)url error:(NSError * __autoreleasing *)outError {
	if (url == nil) {
		// Preserve the base class's documented nil-URL contract.
		return [super loadFromCacheWithUrl: url error: outError];
	}
	[self clearVerifiedState];
	NSError *privacyError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL: url createIfMissing: NO error: &privacyError]) {
		[self detachConnections];
		[self recordStorageFailure: privacyError];
		if (outError != NULL) *outError = privacyError;
		return NO;
	}
	[self detachConnections];
	self.storageError = nil;
	self.historicalAbsoluteRowURL = NO;
	NSURL *directory = url.URLByDeletingLastPathComponent;
	if (directory != nil && ![directory isEqual: self.cacheDirectory]) {
		self.cacheDirectory = directory;
		self.urlFastCache = nil;	// resolve again, from the directory just adopted
	}
	// Loading a retained/pinned generation is a read-only open: never create
	// the row database or its parent file here.
	self.readOnlyCache = YES;
	NSError *loadError = nil;
	BOOL loaded = [super loadFromCacheWithUrl: url error: &loadError];
	if (!loaded) {
		[self detachConnections];
		[self recordStorageFailure: loadError];
		if (outError != NULL) *outError = loadError;
		return NO;
	}
	return YES;
}

- (BOOL)loadWithPlist:(nonnull NSDictionary *)plist error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	// An ordinary pathname load can never inherit verified status.
	[self clearVerifiedState];
	return [self loadPlistInternal:plist structuralObservation:nil error:outError];
}

- (BOOL)loadVerifiedMapData:(NSData *)mapData
			entryGeneration:(NSString *)entryGeneration
			 rowDatabaseURL:(NSURL *)rowDatabaseURL
			 verifiedSource:(id<MADVerifiedRowSource>)verifiedSource
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self loadVerifiedMapData:mapData
					 entryGeneration:entryGeneration
					  rowDatabaseURL:rowDatabaseURL
					  verifiedSource:verifiedSource
			   structuralObservation:NULL
							   error:error];
}

- (BOOL)loadVerifiedMapData:(NSData *)mapData
			entryGeneration:(NSString *)entryGeneration
			 rowDatabaseURL:(NSURL *)rowDatabaseURL
			 verifiedSource:(id<MADVerifiedRowSource>)verifiedSource
	  structuralObservation:(MADDataTableStructuralObservation * _Nullable * _Nullable)outObservation
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (mapData == nil || entryGeneration == nil || rowDatabaseURL == nil || verifiedSource == nil) {
		[NSException raise:NSInvalidArgumentException format:@"Verified map data, entry generation, row URL and source are required."];
	}
	MADDataTableStructuralObservation *observation = nil;
	if (outObservation != NULL) {
		observation = [[MADDataTableStructuralObservation alloc] initMADStructuralObservation];
		*outObservation = observation;
	}
	[self clearVerifiedState];
	self.storageError = nil;
	// The live owner must issue the binding itself: it accepts only its exact
	// retained map bytes, entry generation and row URL.  A caller cannot label
	// unrelated map or source combinations as verified.
	NSError *bindingError = nil;
	id<MADVerifiedTableBinding> binding = [verifiedSource verifiedTableBindingWithMapData:mapData
																	   entryGeneration:entryGeneration
																		rowDatabaseURL:rowDatabaseURL
																				error:&bindingError];
	if (binding == nil ||
		![binding.entryGeneration isEqualToString:entryGeneration] ||
		![binding.columnMapData isEqualToData:mapData] ||
		![binding.rowDatabaseURL isEqual:rowDatabaseURL]) {
		NSError *failure = bindingError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed,
			@"The verified table binding does not match the entry and retained map.");
		if (observation != nil) {
			observation.failureReason = @"verified_table_binding_refused";
			observation.failureError = failure;
		}
		[self recordStorageFailure: failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	NSPropertyListFormat format = 0;
	NSError *plistError = nil;
	id plist = [NSPropertyListSerialization propertyListWithData: binding.columnMapData
														 options: NSPropertyListImmutable
														  format: &format
														   error: &plistError];
	if (![plist isKindOfClass:[NSDictionary class]] || format != NSPropertyListBinaryFormat_v1_0) {
		NSString *message = @"The verified column map could not be read.";
		NSError *failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorRowDatabaseInvalid
										   userInfo: @{
			NSLocalizedDescriptionKey: message,
			NSUnderlyingErrorKey: plistError ?: (id)[NSNull null],
		}];
		if (observation != nil) {
			observation.failureReason = @"column_map_unreadable";
			observation.failureError = failure;
		}
		[self recordStorageFailure: failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	self.verifiedBinding = binding;
	self.verifiedStreamReusesFreshEpoch = NO;
	NSError *loadError = nil;
	if (![self loadPlistInternal:(NSDictionary *)plist structuralObservation:observation error:&loadError]) {
		[self clearVerifiedState];
		NSError *failure = [self storageError] ?: loadError;
		if (observation != nil) {
			if (observation.failureError == nil) observation.failureError = failure;
			if (observation.failureReason == nil) observation.failureReason = @"verified_table_load_failed";
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	return YES;
}

- (BOOL)loadPlistInternal:(nonnull NSDictionary *)plist
	  structuralObservation:(MADDataTableStructuralObservation * _Nullable)observation
					error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	// A new load never reuses the previous cache's live connections or prepared
	// statements.  If any step below fails the table stays detached with the
	// failure recorded, so it cannot read or write the previous generation.
	[self detachConnections];
	self.storageError = nil;
	NSError *plistError = nil;
	BOOL loadSuperResult = [super loadWithPlist:plist error:&plistError];
	if (plistError != nil) {
		os_log_error(mlog, "loadWithPlist Error: %@", plistError);
	}
	if (!loadSuperResult) {
		os_log_error(mlog, "Super loadWithPlist failed.");
		NSError *failure = plistError ?: [NSError errorWithDomain:MADDataTableErrorDomain
															 code:-4
														 userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The cached column map could not be read.", @"Error when a data-table property list is invalid.") }];
		if (observation != nil) {
			observation.failureReason = @"column_map_unreadable";
			observation.failureError = failure;
		}
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}

	dispatch_queue_t queue = dispatch_queue_create(MADQueueBulkAdd, DISPATCH_QUEUE_SERIAL);
	self.queueBulkAdd = queue;
	
	NSString *storedCache = plist[[MADDataTableFast keyUrlFastCache]];
	if (storedCache != nil && ![storedCache isKindOfClass:[NSString class]]) {
		NSError *failure = [NSError errorWithDomain:MADDataTableErrorDomain code:-8 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result column metadata is invalid. Refresh the report to rebuild it.",
				@"Error when a saved result's column map fails logical validation."),
			NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The column map's row database name is not a string.",
				@"Failure reason when a column map's urlFastCache is not a string."),
		}];
		if (observation != nil) {
			observation.failureReason = @"column_map_structure_invalid";
			observation.failureError = failure;
		}
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	BOOL resolvedStoredCache = NO;
	BOOL storedIsAbsolute = NO;
	if (self.verifiedBinding != nil) {
		// Verified mode never resolves or reopens a pathname.  The retained map's
		// row file name was already cross-checked against the receipt by the
		// verified handle; the bound connection reads the verified bytes.
		if (storedCache.length > 0 && ![storedCache isKindOfClass:[NSString class]]) {
			NSError *failure = [NSError errorWithDomain:MADDataTableErrorDomain code:-8 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result column metadata is invalid. Refresh the report to rebuild it.",
					@"Error when a saved result's column map fails logical validation."),
				NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The column map's row database name is not a string.",
					@"Failure reason when a column map's urlFastCache is not a string."),
			}];
			if (observation != nil) {
				observation.failureReason = @"column_map_structure_invalid";
				observation.failureError = failure;
			}
			[self recordStorageFailure: failure];
			if (outError != NULL) *outError = failure;
			return NO;
		}
		self.urlFastCache = self.verifiedBinding.rowDatabaseURL;
		self.historicalAbsoluteRowURL = NO;
		resolvedStoredCache = (self.verifiedBinding.rowDatabaseURL != nil);
	} else if (storedCache.length > 0) {
		NSURL *parsedStored = [NSURL URLWithString: storedCache];
		storedIsAbsolute = parsedStored.scheme.length > 0;
		NSURL *resolved = [self cacheUrlForStoredValue: storedCache];
		if (storedIsAbsolute && resolved != nil) {
			// A historical absolute location is accepted only while it names the
			// table's current cache directory; it is never used to reach or
			// tighten a file elsewhere merely because a stored map points to it.
			NSURL *currentDirectory = [self cacheDirectoryURL];
			NSString *resolvedDirectory = resolved.URLByDeletingLastPathComponent.path.stringByStandardizingPath;
			NSString *currentPath = currentDirectory.path.stringByStandardizingPath;
			if (resolvedDirectory.length == 0 || currentPath.length == 0 ||
				![resolvedDirectory isEqualToString: currentPath]) {
				NSError *failure = [NSError errorWithDomain: MADPrivateStorageErrorDomain
													   code: MADPrivateStorageErrorUnsupportedLocation
												   userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result names a row database outside the current cache namespace; it was refused without modifying that file.",
						@"Error when a legacy absolute row database URL escapes the current cache directory."),
					NSFilePathErrorKey: resolved.path ?: storedCache,
				}];
				if (observation != nil) {
					observation.failureReason = @"column_map_structure_invalid";
					observation.failureError = failure;
				}
				[self recordStorageFailure: failure];
				if (outError != NULL) *outError = failure;
				return NO;
			}
		}
		resolvedStoredCache = (resolved != nil);
		self.urlFastCache = resolved;
		self.historicalAbsoluteRowURL = storedIsAbsolute && resolved != nil;
	} else {
		os_log_error(mlog, "[MADDataTableFast %p loadWithPlist] urlFastCache string from plist is nil.", self);
		self.historicalAbsoluteRowURL = NO;
	}

	id tagValue = plist[[MADDataTableFast keyTag]];
	if (tagValue != nil) {
		NSUInteger parsedTag = 0;
		if (!MADNumberGetStrictUnsignedInteger(tagValue, &parsedTag)) {
			NSError *failure = [NSError errorWithDomain:MADDataTableErrorDomain code:-8 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result column metadata is invalid. Refresh the report to rebuild it.",
					@"Error when a saved result's column map fails logical validation."),
				NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The column map's result table identity is not a valid unsigned integer.",
					@"Failure reason when a column map's tag identifying the row table is malformed."),
			}];
			if (observation != nil) {
				observation.failureReason = @"column_map_structure_invalid";
				observation.failureError = failure;
			}
			[self recordStorageFailure: failure];
			if (outError != NULL) *outError = failure;
			return NO;
		}
		self.tag = parsedTag;
	}

	NSNumber *bulkInsertLoopWrapper = plist[[MADDataTableFast keyBulkInsertLoop]];
	_bulkInsertLoop = bulkInsertLoopWrapper.boolValue;

	NSData *groupKeysData = plist[[MADDataTableFast keyGroupKeys]];
	NSError *error = nil;
	NSIndexSet * __nullable groupKeysArray = [NSKeyedUnarchiver unarchivedObjectOfClass:[NSIndexSet class]
																			   fromData:groupKeysData
																				  error:&error];
	if (error != nil) {
		os_log_error(mlog, "NSKeyedArchiver Error: %@", error.localizedDescription);
	}

	if (groupKeysArray != nil) {
		self.groupKeyIndexes = [[NSMutableIndexSet alloc] initWithIndexSet:(NSIndexSet *)groupKeysArray];
	} else {
		self.groupKeyIndexes = [[NSMutableIndexSet alloc] init];
	}

	self.readOnlyCache = YES;
	NSUInteger recordedRowCount = self.rowCounter;
	if (observation != nil) {
		observation.declaredRowCount = [NSNumber numberWithUnsignedLongLong:(unsigned long long)recordedRowCount];
	}
	self.allowEmptyZeroRowRowFile = (self.verifiedBinding == nil && recordedRowCount == 0 && resolvedStoredCache);
	NSError *openError = nil;
	BOOL reopened = [self reopenDbConnectionWithError: &openError];
	BOOL emptyZeroRowRowFile = (self.allowEmptyZeroRowRowFile && self.databaseForSelects == nil);
	self.allowEmptyZeroRowRowFile = NO;
	if (!reopened) {
		if (observation != nil) {
			observation.failureReason = @"connection_open_failed";
			observation.failureError = openError;
		}
		[self recordStorageFailure: openError];
		if (outError != NULL) *outError = openError;
		return NO;
	}
	if (emptyZeroRowRowFile) {
		// A supported historical zero-row cache: an empty row file and a zero
		// recorded count.  There is nothing to query; a successful zero count.
		self.rowCounter = 0;
		self.storageError = nil;
		return YES;
	}
	// The plist carries the recorded row counter but not the rows -- those live in
	// the cache file.  Observe the actual count, keep the recorded count until it
	// has been verified, and refuse a disagreement instead of silently repairing it.
	NSError *recountError = nil;
	NSUInteger observedRowCount = 0;
	if (![self recountRowsWithObservation:observation observedCount:&observedRowCount error:&recountError]) {
		[self closeConnections];
		NSError *failure = recountError ?: MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result row count cannot be read from SQLite."), nil);
		if (observation != nil) {
			if (observation.failureError == nil) observation.failureError = failure;
			if (observation.failureReason == nil) observation.failureReason = @"row_count_query_failed";
		}
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	if (observedRowCount != recordedRowCount) {
		NSError *failure = MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorRowCountMismatch,
			NSLocalizedString(@"The saved result does not match its recorded row count. Refresh the report to rebuild it.", @"Error when the observed SQLite row count disagrees with the recorded count."),
			[NSString stringWithFormat:
				NSLocalizedString(@"The result records %1$lu rows but the row database contains %2$lu.", @"Failure reason giving the recorded and observed row counts."),
				(unsigned long)recordedRowCount, (unsigned long)observedRowCount]);
		if (observation != nil) {
			observation.failureReason = @"row_count_mismatch";
			observation.failureError = failure;
		}
		[self closeConnections];
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	// Validate the row database's table structure against the column map before
	// trusting the result metadata.  A missing/extra/reordered column or a
	// declared SQLite type that contradicts the map's logical column type means
	// readers would silently misrepresent cells.  Verified observations require
	// the schema validation even for an empty column list so the table kind and
	// physical columns are established.
	BOOL validateSchema = (self.columnKeys.count > 0) || (observation != nil);
	if (!validateSchema) {
		if (observedRowCount != 0) {
			NSError *failure = MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
				NSLocalizedString(@"The saved result's column structure does not match its column map. Refresh the report to rebuild it.",
					@"Error when a published row database's table or columns disagree with the saved column map."),
				NSLocalizedString(@"The column map describes no columns but the result table contains rows.",
					@"Failure reason when an empty column map is paired with a non-empty result table."));
			[self closeConnections];
			[self recordStorageFailure: failure];
			if (outError != NULL) *outError = failure;
			return NO;
		}
	} else {
		MADDatabaseSqlite3 *database = self.databaseForSelects;
		sqlite3 *handle = (database != nil) ? (sqlite3 *)database->_database : NULL;
		NSMutableArray<NSNumber *> *logicalTypes = [NSMutableArray arrayWithCapacity:self.columnKeys.count];
		BOOL columnsComplete = YES;
		for (NSString *key in self.columnKeys) {
			MADDataColumn *column = self.columns[key];
			if (column == nil) {
				columnsComplete = NO;
				break;
			}
			[logicalTypes addObject:@((NSInteger)column.type)];
		}
		NSError *schemaError = nil;
		BOOL schemaOK = columnsComplete &&
			[MADDatabaseSqlite3 verifyResultTableSchema:(void *)handle
											 tableName:self.tableName
										   columnNames:self.columnKeys
									 logicalColumnTypes:logicalTypes
												 error:&schemaError];
		if (!schemaOK) {
			NSError *failure = schemaError ?: MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorRowSchemaMismatch,
				NSLocalizedString(@"The saved result's column structure does not match its column map. Refresh the report to rebuild it.",
					@"Error when a published row database's table or columns disagree with the saved column map."),
				NSLocalizedString(@"The column map is missing metadata for one of its columns.",
					@"Failure reason when a column key has no column metadata at schema validation time."));
			NSInteger sqliteCode = handle != NULL ? (NSInteger)sqlite3_extended_errcode(handle) : 0;
			if (observation != nil) {
				NSString *reason = @"row_schema_unreadable";
				if ([failure.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
					(failure.code == MADDatabaseSqlite3ErrorRowSchemaMismatch ||
					 failure.code == MADDatabaseSqlite3ErrorRowDatabaseInvalid)) {
					reason = failure.code == MADDatabaseSqlite3ErrorRowSchemaMismatch
						? @"row_schema_mismatch"
						: @"database_file_integrity_failed";
				}
				observation.failureReason = reason;
				observation.failureError = failure;
				observation.failureSQLiteCode = sqliteCode;
			}
			[self closeConnections];
			[self recordStorageFailure: failure];
			if (outError != NULL) *outError = failure;
			return NO;
		}
		if (observation != nil) {
			observation.tableSchemaVerified = YES;
		}
	}
	if (observation != nil) {
		observation.structurallyConsistent = observation.databaseFileIntegrityVerified &&
			observation.tableSchemaVerified &&
			observation.observedRowCount != nil &&
			observation.declaredRowCount != nil &&
			[observation.observedRowCount isEqualToNumber:observation.declaredRowCount];
	}
	self.rowCounter = observedRowCount;
	self.storageError = nil;
	return YES;
}

- (BOOL)recountRowsWithError:(NSError * __autoreleasing *)error observedCount:(NSUInteger *)outCount {
	return [self recountRowsWithObservation:nil observedCount:outCount error:error];
}

- (BOOL)recountRowsWithObservation:(MADDataTableStructuralObservation * _Nullable)observation
					 observedCount:(NSUInteger * _Nullable)outCount
							 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (outCount != NULL) *outCount = 0;
	MADDatabaseSqlite3 *database = self.databaseForSelects;
	sqlite3 *handle = (database != nil) ? (sqlite3 *)database->_database : NULL;
	if (handle == NULL) {
		NSError *failure = MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result row count cannot be read from SQLite."),
			NSLocalizedString(@"The result table has no database connection.", @"Failure reason when the result table's SQLite connection is absent."));
		if (observation != nil) {
			observation.failureReason = @"connection_open_failed";
			observation.failureError = failure;
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	NSURL *integrityURL = nil;
	if ([database.databaseConnection conformsToProtocol:@protocol(MADDatabaseConnectionsPropertiesURL)]) {
		integrityURL = ((id <MADDatabaseConnectionsPropertiesURL>)database.databaseConnection).databaseUrl;
	}
	NSError *integrityError = nil;
	if (![MADDatabaseSqlite3 verifyRowDatabaseFileIntegrity: handle url: (integrityURL ?: self.urlFastCache) error: &integrityError]) {
		NSError *failure = integrityError ?: MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorRowDatabaseInvalid,
			NSLocalizedString(@"The saved result row database is damaged or incomplete. Refresh the report to rebuild it.", @"Error when the row database header or file size is inconsistent."), nil);
		if (observation != nil) {
			observation.failureReason = @"database_file_integrity_failed";
			observation.failureError = failure;
			observation.failureSQLiteCode = (NSInteger)sqlite3_extended_errcode(handle);
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	if (observation != nil) {
		observation.databaseFileIntegrityVerified = YES;
	}
	NSString *sql = [[NSString alloc] initWithFormat:@"SELECT COUNT(*) FROM %@;", [self tableName]];
	sqlite3_stmt *statement = NULL;
	MADVerifiedSQLCheckTraceRecord(MADVerifiedSQLCheckKindRecount);
	int prepareResult = sqlite3_prepare_v2(handle, sql.UTF8String, -1, &statement, NULL);
	if (prepareResult != SQLITE_OK || statement == NULL) {
		const char *message = sqlite3_errmsg(handle);
		NSInteger sqliteCode = (NSInteger)sqlite3_extended_errcode(handle);
		NSString *reason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
		if (statement != NULL) sqlite3_finalize(statement);
		NSError *failure = MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result row count cannot be read from SQLite."),
			reason);
		if (observation != nil) {
			observation.failureReason = @"row_count_query_failed";
			observation.failureError = failure;
			observation.failureSQLiteCode = sqliteCode;
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	int stepResult = sqlite3_step(statement);
	BOOL ok = NO;
	unsigned long long rows = 0;
	NSString *failureReason = nil;
	if (stepResult == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_INTEGER) {
		sqlite3_int64 value = sqlite3_column_int64(statement, 0);
		if (value >= 0) {
			rows = (unsigned long long)value;
			ok = YES;
		} else {
			failureReason = NSLocalizedString(@"SQLite returned a negative row count.", @"Failure reason when the count query returns a negative value.");
		}
	} else if (stepResult != SQLITE_ROW) {
		const char *message = sqlite3_errmsg(handle);
		failureReason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
	} else {
		failureReason = NSLocalizedString(@"The row count query did not return an integer.", @"Failure reason when the count query returns a non-integer value.");
	}
	NSInteger sqliteCode = ok ? 0 : (NSInteger)sqlite3_extended_errcode(handle);
	int finalizeResult = sqlite3_finalize(statement);
	if (ok && finalizeResult != SQLITE_OK) {
		const char *message = sqlite3_errmsg(handle);
		failureReason = message != NULL ? [NSString stringWithUTF8String: message] : @"";
		sqliteCode = (NSInteger)sqlite3_extended_errcode(handle);
		ok = NO;
	}
	if (!ok || rows > (unsigned long long)NSUIntegerMax) {
		NSError *failure = MADDataTableFastResultIntegrityError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when the result row count cannot be read from SQLite."),
			failureReason);
		if (observation != nil) {
			observation.failureReason = @"row_count_query_failed";
			observation.failureError = failure;
			observation.failureSQLiteCode = sqliteCode;
		}
		if (error != NULL) *error = failure;
		return NO;
	}
	if (observation != nil) {
		observation.observedRowCount = [NSNumber numberWithUnsignedLongLong:rows];
	}
	if (outCount != NULL) *outCount = (NSUInteger)rows;
	return YES;
}

- (void)setCacheFileIdentifier:(NSString *)cacheFileIdentifier {
	if (![_cacheFileIdentifier isEqualToString:cacheFileIdentifier]) {
		_cacheFileIdentifier = [cacheFileIdentifier copy];
		_urlFastCache = nil;
	}
}

- (NSURL *)rowDatabaseURL {
	return self.urlFastCache;
}

- (NSString *)filenameCacheMadDB {
	NSString *identifier = self.cacheFileIdentifier;
	if (identifier.length == 0) {
		identifier = [[NSString alloc] initWithFormat:@"%lu", (unsigned long)self.tag];
	}
	return [identifier stringByAppendingPathExtension:@"maddb"];
}

// Resolved once and then held: the app delegate is not cheap to ask on every read,
// and the answer only changes when the cache delegate does.
- (NSURL *)urlFastCache {
	NSURL *url = _urlFastCache;
	if (url == nil) {
		url = [self newUrlFastCache];
		_urlFastCache = url;
	}
	return url;
}

// Whichever directory the caller supplied, else the cache delegate's, else the
// application group's.  nil when none of them can answer, which leaves the caller
// without a URL rather than with a wrong one.
- (NSURL *)cacheDirectoryURL {
	NSURL *cacheDirectory = self.cacheDirectory;
	if (cacheDirectory != nil) {
		return cacheDirectory;
	}
	if (self.cacheDelegate != nil) {
		return [self.cacheDelegate cachedFilesDirectory].copy;
	}
	id <UIApplicationDelegate, MADApplicationProtocol> appDelegate = [MADApplication AppDelegate];
	id groupIdentifier = [appDelegate groupIdentifier].copy;
	return [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier: groupIdentifier];
}

- (NSURL *)cacheUrlForStoredValue:(NSString *)stored {
	if (stored.length == 0) {
		return nil;
	}

	// An absolute URL is the form older caches were written in.  It names the data
	// container as well as the file, so it is only usable while that container --
	// and therefore its directory -- is still there.
	NSURL *url = [NSURL URLWithString: stored];
	if (url.scheme.length > 0) {
		NSURL *directory = url.URLByDeletingLastPathComponent;
		NSString *directoryPath = directory.path;
		if (directoryPath != nil && [[NSFileManager defaultManager] fileExistsAtPath:directoryPath]) {
			return url;
		}
		os_log_error(mlog, "[MADDataTableFast %p] the cache directory %@ is gone; recomputing this cache's url for the container in use.", self, directoryPath ?: stored);
		return nil;
	}

	// A file name, which is what this class writes now.  Anything else is not a
	// path this can resolve and is treated as absent.
	if ([stored containsString: @"/"]) {
		os_log_error(mlog, "[MADDataTableFast %p] the stored cache url %@ names no file; recomputing this cache's url.", self, stored);
		return nil;
	}
	return [[self cacheDirectoryURL] URLByAppendingPathComponent: stored isDirectory: NO];
}

- (NSURL *)newUrlFastCache {
	NSString *filename = [[self filenameCacheMadDB] copy];
	NSURL *cacheDirectory = [self cacheDirectoryURL];
	return [cacheDirectory URLByAppendingPathComponent:filename isDirectory:NO];
}

- (instancetype)initWithNumberOfColumns:(NSUInteger)numberOfColumns {
	NSAssert(NO, @"Not implemented");
	return nil;
}

- (void)setCacheDelegate:(id<MADCacheProtocol>)cacheDelegate {
	// The URL is resolved from the delegate's directory, so a new delegate means a
	// new URL; drop the held one and let the next read resolve it again.
	_urlFastCache = nil;
	_cacheDelegate = cacheDelegate;
	[self reopenDbConnection];
}

- (nullable id<MADVerifiedRowLease>)newVerifiedLeaseWithFreshContentVerification:(BOOL)fresh
																		   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	id<MADVerifiedTableBinding> binding = self.verifiedBinding;
	if (binding == nil) return nil;
	NSError *leaseError = nil;
	id<MADVerifiedRowLease> lease = [binding newLeaseWithFreshContentVerification:fresh error:&leaseError];
	if (lease == nil && error != NULL) *error = leaseError;
	return lease;
}

- (BOOL)reopenVerifiedConnectionWithError:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	NSError *leaseError = nil;
	id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:NO error:&leaseError];
	if (lease == nil) {
		NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result could not be opened.");
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	MADDatabaseConnection *connection = [lease newReadOnlyConnectionWithError:&leaseError];
	if (connection == nil) {
		[lease releaseLease];
		NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorConnectFailed, @"The verified row database could not be opened.");
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	MADDatabaseSqlite3 *databaseSelect = [[MADDatabaseSqlite3 alloc] init];
	[databaseSelect setDatabaseConnection:connection];
	databaseSelect.delegate = (id<MADDatabaseResultsProtocol>)self.cacheDelegate;
	NSError *selectError = nil;
	if (![databaseSelect openDatabaseReadOnlyWithError:&selectError]) {
		[databaseSelect closeDatabaseConnectionIfOpen];
		[lease releaseLease];
		NSError *failure = selectError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorConnectFailed, @"The verified row database could not be opened.");
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	if (!lease.isValid) {
		[databaseSelect closeDatabaseConnectionIfOpen];
		[lease releaseLease];
		NSError *failure = lease.failureError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer valid.");
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	__weak MADDataTableFast *weakSelf = self;
	[lease setCancellationHandler:^{
		MADDataTableFast *strongSelf = weakSelf;
		if (strongSelf != nil) [strongSelf handleVerifiedLeaseInvalidation];
	}];
	if (!lease.isValid) {
		[lease setCancellationHandler:nil];
		[databaseSelect closeDatabaseConnectionIfOpen];
		[lease releaseLease];
		NSError *failure = lease.failureError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer valid.");
		[self recordStorageFailure: failure];
		if (outError != NULL) *outError = failure;
		return NO;
	}
	self.verifiedTableLease = lease;
	self.databaseForInserts = nil;
	self.databaseForSelects = databaseSelect;
	self.storageError = nil;
	return YES;
}

- (BOOL)reopenDbConnectionWithError:(NSError * __autoreleasing *)outError {
	// Close and drop the previous connections and prepared statements before
	// anything else: a failed reopen must leave a coherent detached state and
	// must never let a subsequent operation consume the previous database under
	// the new identity.
	[self detachConnections];
	self.storageError = nil;
	if (self.verifiedBinding != nil) {
		return [self reopenVerifiedConnectionWithError:outError];
	}
	NSURL *urlFastCache = self.urlFastCache;
	NSError *localError = nil;
	if (urlFastCache == nil) {
		localError = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
										 code: MADDatabaseSqlite3ErrorFileNotFound
									 userInfo: @{
			NSLocalizedDescriptionKey: self.readOnlyCache
				? NSLocalizedString(@"The row cache file does not exist.", @"Error when a retained row database is missing.")
				: NSLocalizedString(@"The database file could not be found.", @"Database file could not be found."),
			NSFilePathErrorKey: @"",
		}];
		[self recordStorageFailure: localError];
		if (outError != NULL) *outError = localError;
		return NO;
	}
	if (!MADDataTableFastPrepareStorageDirectory(urlFastCache, self.readOnlyCache, &localError)) {
		[self recordStorageFailure: localError];
		if (outError != NULL) *outError = localError;
		return NO;
	}
	if (self.readOnlyCache) {
		if (self.historicalAbsoluteRowURL) {
			// Historical absolute row locations are validated read-only and are
			// never tightened.
			if (![MADPrivateStorage validateManagedFileAtURL: urlFastCache error: &localError]) {
				[self recordStorageFailure: localError];
				if (outError != NULL) *outError = localError;
				return NO;
			}
		} else if (![MADPrivateStorage prepareManagedFileAtURL: urlFastCache
												  createIfMissing: NO
															error: &localError]) {
			[self recordStorageFailure: localError];
			if (outError != NULL) *outError = localError;
			return NO;
		}
		NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: urlFastCache.path error: NULL];
		BOOL missing = attributes == nil || ![attributes[NSFileType] isEqualToString: NSFileTypeRegular];
		BOOL empty = !missing && [attributes[NSFileSize] unsignedLongLongValue] == 0;
		if (missing || (empty && !self.allowEmptyZeroRowRowFile)) {
			localError = [NSError errorWithDomain: NSStringFromClass([self class])
											 code: -216
										 userInfo: @{ NSLocalizedDescriptionKey:
				missing ? NSLocalizedString(@"The row cache file does not exist.", @"Error when a retained row database is missing.")
						: NSLocalizedString(@"The row cache file is empty.", @"Error when a retained row database is empty."),
				NSFilePathErrorKey: urlFastCache.path ?: @"" }];
			[self recordStorageFailure: localError];
			if (outError != NULL) *outError = localError;
			return NO;
		}
		if (empty) {
			// Supported historical zero-row cache: validated above, no connection.
			self.storageError = nil;
			return YES;
		}
	} else {
		// Establish the row database as owner-private before SQLite opens it,
		// so SQLite never creates the file with permissive defaults.
		if (![MADPrivateStorage prepareManagedFileAtURL: urlFastCache
										createIfMissing: YES
												  error: &localError]) {
			[self recordStorageFailure: localError];
			if (outError != NULL) *outError = localError;
			return NO;
		}
	}
	id <MADCacheProtocol> cacheDelegate = _cacheDelegate;
	MADDatabaseConnection *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:urlFastCache];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.delegate = (id <MADDatabaseResultsProtocol>)cacheDelegate;
	database.databaseConnection = connection;
	int insertFlags = self.readOnlyCache
		? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
		: (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX);
	NSError *insertError = nil;
	if (![(MADDatabaseSqlite3 *)database openDatabaseWithFlags: insertFlags error: &insertError]) {
		[self recordStorageFailure: insertError];
		if (outError != NULL) *outError = insertError;
		return NO;
	}

	MADDatabaseConnection *connectionSelect = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:urlFastCache];
	MADDatabaseSqlite3 *databaseSelect = [[MADDatabaseSqlite3 alloc] init];
	[databaseSelect setDatabaseConnection:connectionSelect];
	int selectFlags = self.readOnlyCache
		? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
		: (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX);
	NSError *selectError = nil;
	if (![databaseSelect openDatabaseWithFlags: selectFlags error: &selectError]) {
		[database closeDatabaseConnectionIfOpen];
		[self recordStorageFailure: selectError];
		if (outError != NULL) *outError = selectError;
		return NO;
	}
	databaseSelect.delegate = (id <MADDatabaseResultsProtocol>)cacheDelegate;
	self.databaseForInserts = database;
	self.databaseForSelects = databaseSelect;
	self.storageError = nil;
	return YES;
}

- (void)reopenDbConnection {
	NSError *error = nil;
	if (![self reopenDbConnectionWithError: &error]) {
		os_log_error(mlog, "[MADDataTableFast %p] cache reconnect failed: %@", self,
					 error.localizedDescription ?: @"unknown error");
	}
}

- (NSString *)tableName {
	char buf[22];
	buf[0] = 't';
	mad_ultoa(self.tag, (buf+1));
	char *ptr = buf;
	NSString *tableName = [[NSString alloc] initWithCString:ptr encoding:NSUTF8StringEncoding];
	// The buffer is ASCII "t<decimal>", so the fallback is unreachable; it keeps
	// the nonnull return contract if the conversion ever fails.
	return tableName != nil ? tableName : [[NSString alloc] initWithFormat:@"t%lu", (unsigned long)self.tag];
}

- (NSString *)columnNameForIdentifier:(NSString *)identifier {
	char buf[22];
	buf[0] = 'c';
	mad_ultoa(identifier.hash, (buf+1));
	char *ptr = buf;
	return [[NSString alloc] initWithCString:ptr encoding:NSUTF8StringEncoding];
}

- (NSString *)queryTableName {
	return [self tableName];
}
- (NSArray <NSString *> *)queryColumnKeys {
	return [self columnKeys];
}
- (NSDictionary *)queryColumns {
	return [self columns];
}
- (NSArray *)queryRowData {
	return [self rowDataLastInserted];
}
- (void)addColumn:(MADDataColumn *)column {
	if (self.storageError != nil) return;
	BOOL createTable = self.columnKeys.count == 0;
	char buf[22];
	buf[0] = 'c';
	NSAssert([column.identifier isEqualToString: column.fieldName], @"Column identifier and field name should be the same.");
	mad_ultoa(column.identifier.hash, (buf+1));
	//mad_ultoa(column.fieldName.hash, (buf+1));
	char *ptr = buf;
	NSString *columnName = [[NSString alloc] initWithCString:ptr encoding:NSUTF8StringEncoding];
	[self.columnKeys addObject:columnName];
	_bulkInsertColumns = nil;

	[self addColumn: column
			toTable: [self tableName]
		 columnName: columnName
		createTable: createTable
			 unique: NO];
	self.columns[columnName] = column;
}

- (void)setupGroupKeyIndexes {
	NSArray <NSSortDescriptor *> *sortDescriptors = self.sortDescriptors;
	NSArray <NSString *> *columnKeys = self.columnKeys;
	
	[_groupKeyIndexes removeAllIndexes];
	NSMutableArray *groupKeys = [[NSMutableArray alloc] initWithCapacity: sortDescriptors.count];
	NSUInteger index = NSNotFound;
	for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
		NSString *key = sortDescriptor.key;
		if (key == nil) {
			// -indexOfObject: would raise anyway; make the diagnosis name the cause.
			[NSException raise:NSInvalidArgumentException
						format:@"A sort descriptor used for grouping has no key."];
		}
		index = [columnKeys indexOfObject:key];
		if (index != NSNotFound) {
			NSNumber *columnIndex = [[NSNumber alloc] initWithUnsignedInteger: index];
			[_groupKeyIndexes addIndex:index];
			[groupKeys addObject:columnIndex];
		}
	}
}

- (void)addColumn:(MADDataColumn *)column
		  toTable:(NSString *)table
	   columnName:(NSString *)columnName
	  createTable:(BOOL)create
		   unique:(BOOL)unique {

	// Creating or altering the table bumps its schema cookie, so any prepared
	// select against it is stale from here on.
	[self invalidateSelectStatementCache];

	NSString *columnAffinity = [MADDatabaseSqlite3 sqlite3NativeType: column.type];
	MADQueryCache *query = [[MADQueryCacheAddColumn alloc] initWithTableName: table
																  columnName: columnName
																	  column: column
																 createTable: create
															uniqueColumnHack: unique
															  columnAffinity: columnAffinity];
	query.database = _databaseForInserts;

	NSError *errorQuery = nil;
	BOOL insertSuccess = [_databaseForInserts executeQuery:query withError:&errorQuery];
	if (!insertSuccess) {
		if (!_databaseForInserts) {
			os_log_error(OS_LOG_DEFAULT, "Database for inserts is null: %s", __PRETTY_FUNCTION__);
		} else {
			os_log_error(OS_LOG_DEFAULT, "%s at %s", sqlite3_errmsg(_databaseForInserts->_database), __PRETTY_FUNCTION__);
		}
	}
	if (errorQuery != nil) {
		os_log_error(mlog, "Error: %@", errorQuery);
	}
}

- (NSMutableArray <MADDatabaseDataBinding *> *)binaryBindings {
	if (self.binaryBindings == nil) {
		NSMutableArray <MADDatabaseDataBinding *> *binaryBindings = [[NSMutableArray alloc] init];
		self.binaryBindings = binaryBindings;
	}
	return self.binaryBindings;
}

- (bool)addRow:(NSArray<id> *)row error:(NSError * __autoreleasing *)error {
	if ([self reportStorageError:error]) return false;
	__block bool result = true;
	__block NSError *rowError = nil;
	void (^insert)(void) = ^{
		NSError *insertError = nil;
		result = [self insertRow:row error:&insertError];
		rowError = insertError;
	};

	// queueBulkAdd is nil only for a table that never finished initializing; anything
	// constructed normally has one, so the insert is serialized against
	// -endBulkInsert's barrier as a rule rather than an accident.
	dispatch_queue_t queue = self.queueBulkAdd;
	if (queue != nil) {
		dispatch_sync(queue, insert);
	} else {
		insert();
	}

	if (rowError != nil && error != NULL) {
		*error = rowError;
	}
	return result;
}

- (NSArray<MADDataColumn *> *)resolvedBulkColumns {
	NSArray<NSString *> *columnKeys = self.columnKeys;
	NSDictionary<NSString *, MADDataColumn *> *columns = self.columns;
	NSMutableArray<MADDataColumn *> *resolved = [NSMutableArray arrayWithCapacity:columnKeys.count];
	for (NSString *columnKey in columnKeys) {
		MADDataColumn *column = columns[columnKey];
		if (column == nil) {
			_bulkInsertColumns = nil;
			return nil;
		}
		[resolved addObject:column];
	}
	_bulkInsertColumns = [resolved copy];
	return _bulkInsertColumns;
}

- (bool)insertRow:(NSArray<id> *)row error:(NSError * __autoreleasing *)error {
	if ([self reportStorageError:error]) return false;
	if (_databaseForInserts == nil || _databaseForInserts->_database == NULL) {
		NSError *failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The query could not run because the result table has no database.", @"Error when a result table has no SQLite connection for a query.") }];
		[self recordStorageFailure: failure];
		if (error != NULL) *error = failure;
		return false;
	}
	bool result = true;
	_rowDataLastInserted = row;

	if (self.groupKeyIndexes == nil) {
		[self setupGroupKeyIndexes];
	}

	sqlite3 *sqlite_database = _databaseForInserts->_database;

	if (_bulkInsertLoop) {
		// The bulk INSERT SQL is built once by -getSql: below.  -update also
		// rebuilt a fresh array of MADDatabaseDataBinding objects for every row,
		// but this path binds the row itself and never reads them.
		BOOL success = YES;
		if (_statementInsert == NULL) {
			NSString *sql = [[NSString alloc] initWithString:[_bulkInsertQuery getSql:nil]];
			char *csql = sqlite3_mprintf("%s", sql.UTF8String);
			int prepare_result = sqlite3_prepare_v2(sqlite_database, csql, -1, &_statementInsert, NULL);
			success = prepare_result == SQLITE_OK;
			if (!success) {
				result = false;
				if (error != NULL) {
					*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3239 userInfo:@{
						NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
						NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
					}];
				}
			}
			sqlite3_free(csql);
			csql = NULL;
		}
		if (result) {
			NSArray<MADDataColumn *> *columns = _bulkInsertColumns;
			if (columns == nil || columns.count != self.columnKeys.count) {
				columns = [self resolvedBulkColumns];
			}
			NSUInteger columnCounter = 0;
			for (id docObject in row) {
				NSString *fieldName = self.columnKeys[columnCounter];
				MADDataColumn *column = columnCounter < columns.count ? columns[columnCounter] : self.queryColumns[fieldName];
				BOOL boundByFastPath = NO;
				int bindResult = MADDataTableFastBindCanonicalValue(docObject, column.type,
																   _statementInsert,
																   (int)columnCounter + 1,
																   &boundByFastPath);
				if (boundByFastPath) {
					if (bindResult != SQLITE_OK) {
						result = false;
						if (error != NULL) {
							*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3239 userInfo:@{
								NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
								NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
							}];
						}
						break;
					}
					columnCounter++;
					continue;
				}
				MADDatabaseDataBinding *databinding = [[MADDatabaseDataBinding alloc] initWithDataType: column.type
																							fieldIndex: columnCounter
																								 value: docObject];
				if (databinding.error != nil) {
					result = false;
					if (error != NULL) {
						*error = MADDataTableFastBindingError(databinding.error, column.identifier ?: fieldName);
					}
					break;
				}
				if (![_databaseForInserts bindStatement:(void **)&_statementInsert withBindings:databinding]) {
					result = false;
					if (error != NULL) {
						NSError *pairingError = [databinding canonicalValidationError];
						if (pairingError != nil) {
							*error = MADDataTableFastBindingError(pairingError, column.identifier ?: fieldName);
						} else {
							*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3239 userInfo:@{
								NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
								NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
							}];
						}
					}
					break;
				}
				columnCounter++;
			}
		}
		if (result && sqlite3_step(_statementInsert) != SQLITE_DONE) {
			result = false;
			if (error != NULL) {
				*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3239 userInfo:@{
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
					NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
				}];
			}
		}
		if (_statementInsert != NULL) {
			if (sqlite3_clear_bindings(_statementInsert) != SQLITE_OK) {
				result = false;
				if (error != NULL) {
					*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3240 userInfo:@{
						NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error Clear Bindings", @"Error Clear Bindings"),
						NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
					}];
				}
			}
			if (sqlite3_reset(_statementInsert) != SQLITE_OK) {
				result = false;
				if (error != NULL) {
					*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:3240 userInfo:@{
						NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error Reset", @"Error Reset"),
						NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
					}];
				}
			}
		}
	} else {
		MADQuery *query = [[MADQueryCacheAddRow alloc] initWithObject:self];
		NSError * __autoreleasing errorQuery = NULL;
		
		BOOL success = [_databaseForInserts executeQuery:query withError:&errorQuery];
		if (!success || errorQuery != nil) {
			result = false;
			if (error != NULL) {
				*error = errorQuery ?: [NSError errorWithDomain:NSStringFromClass([self class]) code:3239 userInfo:@{
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
					NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errmsg(sqlite_database) encoding:NSUTF8StringEncoding] ?: @""
				}];
			}
		}
	}
	if (result) {
		self.rowCounter++;
	}
	return result;
}

// A bulk insert reaches here once per row, and the insert path autoreleases per row -- the
// binding statement does.  A caller that drains only at the end of its own loop holds the
// whole result set instead of one row of it: at 200000 rows that measured 256 bytes per row,
// about 49 MB, which is the footprint a large report gets killed for.  The pool belongs here
// because this is the only place that knows a row has ended, and because the caller is a
// generic row loop over a <MADDataTableWriting> with no reason to know it needs one.
- (BOOL)addRowWithDataForFieldKeys:(NSDictionary <NSString *, id> *)row
							 error:(NSError * __autoreleasing *)error {
	NSError *strongError = nil;
	BOOL inserted = NO;
	@autoreleasepool {
		NSArray <NSString *> *columnKeys = self.columnKeys;
		NSMutableArray *rowData = [[NSMutableArray alloc] initWithCapacity:columnKeys.count];
		for (NSString *columnDefKey in columnKeys) {
			MADDataColumn *columnDef = self.columns[columnDefKey];
			id obj = row[columnDef.fieldName];
			if (obj == nil) obj = [NSNull null];
			[rowData addObject:obj];
		}
		inserted = [self addRow:rowData error:&strongError];
	}
	if (!inserted && strongError != nil) {
		NSError *bindingError = MADDataTableFastBindingErrorFromError(strongError);
		NSNumber *columnNumber = bindingError != nil ? bindingError.userInfo[MADDatabaseDataBindingColumnNumberErrorKey] : nil;
		NSUInteger index = columnNumber.unsignedIntegerValue;
		if (bindingError != nil && index > 0 && index <= self.columnKeys.count) {
			NSString *key = self.columnKeys[index - 1];
			MADDataColumn *column = self.columns[key];
			NSString *columnIdentifier = column.identifier ?: column.fieldName;
			if (columnIdentifier.length > 0) {
				strongError = MADDataTableFastBindingError(bindingError, columnIdentifier);
			}
		}
	}
	if (error != NULL) *error = strongError;
	return inserted;
}

- (void)addRowWithDataForFieldKeys:(NSDictionary <NSString *, id> *)row {
	@autoreleasepool {
		NSError * __autoreleasing error = nil;
		if (![self addRowWithDataForFieldKeys:row error:&error] && error != nil) {
			os_log_error(mlog, "[MADDataTableFast %p] row insert failed: %@", self, error);
		}
	}
}

- (void)sortUsingDescriptors:(NSArray <NSSortDescriptor *> *)sortDescriptors {
	[_groupKeyIndexes removeAllIndexes];
	
	if (self.columnKeys.count > 0 && self.columns.count > 0 && sortDescriptors.count > 0) {
		
		NSMutableArray <__kindof NSSortDescriptor *> *newSortDescriptors = [[NSMutableArray <__kindof NSSortDescriptor *> alloc] initWithCapacity:sortDescriptors.count];
		
		for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
			NSUInteger groupKeyCounter = 0;
			
			for (NSString *columnKey in self.columnKeys) {
				MADDataColumn *column = self.columns[columnKey];
				NSString *key = sortDescriptor.key;
				if (key.length > 0 && [column.fieldName isEqualToString: key]) {
					
					SEL sortAlgo = MADDataTypeSelectorForSorting(column.type);
					NSSortDescriptor *newSortDescriptor;
					newSortDescriptor = [[NSSortDescriptor alloc] initWithKey: columnKey
																	ascending: sortDescriptor.ascending
																	 selector: sortAlgo];
					[newSortDescriptors addObject:newSortDescriptor];
					
					[_groupKeyIndexes addIndex:groupKeyCounter];
					
					break;
				}
				groupKeyCounter++;
			}
			if (newSortDescriptors.count == sortDescriptors.count) {
				_sortDescriptorsSet = YES;
				self.sortDescriptors = newSortDescriptors;
			}
		}
		
	} else {
		NSMutableArray *sd = [[NSMutableArray alloc] initWithArray:sortDescriptors];
		self.sortDescriptors = sd;
	}
}

- (void)removeAllObjects {
	NSError *reopenError = nil;
	if (![self reopenDbConnectionWithError: &reopenError]) {
		// Failed reconnect: do not drop/vacuum/clear anything through a stale
		// connection or pretend the reset succeeded.
		os_log_error(mlog, "[MADDataTableFast %p] removeAllObjects could not reconnect: %@", self,
					 reopenError.localizedDescription ?: @"unknown error");
		return;
	}
	if (self.databaseForInserts == nil || self.databaseForInserts.databaseHandle == NULL) {
		NSError *failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The result table has no database.", @"Error when a result table has no SQLite connection for a mutation.") }];
		[self recordStorageFailure: failure];
		return;
	}
	[self dropIndex];
	[self dropTable];
	[self vacuumCacheDb];
	
	self.lastDataForCacheId = nil;
	_bulkInsertColumns = nil;
	[self.columnKeys removeAllObjects];
	[self.columns removeAllObjects];
	self.rowCounter = 0;
	
}

- (NSArray *)sortDescriptorIndexGroupsForSortDescriptors:(NSArray <NSSortDescriptor *> *)sortDescriptors {
	if (sortDescriptors.count == 0) {
		return @[];
	}
	NSMutableArray *results = [[NSMutableArray alloc] initWithCapacity:sortDescriptors.count + 1];
	[results addObject:sortDescriptors];
	for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
		NSArray *group = [[NSArray alloc] initWithObjects:sortDescriptor, nil];
		[results addObject:group];
	}
	return results;
}

- (NSArray <NSString *> *)columnKeysForSortDescriptors {
	NSArray *sortDescriptors = self.sortDescriptors;
	NSMutableArray *columnKeys = [[NSMutableArray alloc] initWithCapacity:sortDescriptors.count];
	for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
		NSString *key = [sortDescriptor.key copy];
		[columnKeys addObject:key];
	}
	return columnKeys;
}

- (NSString *)cacheTableNameForGroupLevel:(NSUInteger)groupLevel {
	char buf[22];
	buf[0] = 's';
	mad_ultoa(groupLevel, (buf+1));
	char *ptr = buf;
	return [[NSString alloc] initWithCString:ptr encoding:NSUTF8StringEncoding];
}

- (NSString *)indexNameForGroupLevel:(NSUInteger)groupLevel andIndex:(NSUInteger)index {
	char buf[22];
	buf[0] = 'i';
	mad_ultoa(groupLevel, (buf+1));
	mad_ultoa(index, (buf+1));
	char *ptr = buf;
	return [[NSString alloc] initWithCString:ptr encoding:NSUTF8StringEncoding];
}

- (void)createIndex {
	id <MADDataProtocol> dataDelegate = self.dataDelegate;
	
	NSArray <NSSortDescriptor *> *sortDescriptors = [dataDelegate sortDescriptors];
	[self.sortDescriptors setArray:sortDescriptors];
	[self sortUsingDescriptors:self.sortDescriptors];
	
	NSUInteger sortDescCtr = self.sortDescriptors.count;
	NSArray *sortDescriptorGroups = [self sortDescriptorIndexGroupsForSortDescriptors: self.sortDescriptors];
	
	NSUInteger groupCounter = 0;
	NSMutableArray *queries = [[NSMutableArray alloc] initWithCapacity:sortDescriptorGroups.count];
	
	MADQueryCacheIndexCreateParameters *parameters = [[MADQueryCacheIndexCreateParameters alloc] init];
	parameters.columns = self.columns;
	parameters.tableName = [self.tableName copy];
	
	for (NSArray *sortDescriptorGroup in sortDescriptorGroups) {
		
		if (sortDescriptorGroup.count > 0) {
			parameters.sortDescriptors = sortDescriptorGroup;
			parameters.groupName = [self indexNameForGroupLevel: sortDescCtr
													   andIndex: groupCounter];
			
			MADQuery <MADQueryDataDelegateProtocol> *queryCreateIndex = [[MADQueryCacheIndexCreate alloc] initWithObject:parameters];
			queryCreateIndex.dataDelegate = dataDelegate;
			
			NSError *sqlError = nil;
			NSString *sqlResult = [queryCreateIndex getSql: &sqlError];
			if (sqlError != nil) {
				os_log_error(mlog, "%s SQL Error: %@", __PRETTY_FUNCTION__, sqlError);
			}
			if (sqlResult.length > 0) {
				queries[groupCounter] = [sqlResult copy];
			}
			groupCounter++;
		}
	}
	NSString *queryString = [queries componentsJoinedByString:@";\n"];
	char *zErr = NULL;
	int exec_result = sqlite3_exec(self.databaseForInserts.databaseHandle, queryString.UTF8String, NULL, NULL, &zErr);
	NSAssert(exec_result != SQLITE_ABORT, @"%s at %s", sqlite3_errmsg(self.databaseForInserts.databaseHandle), __PRETTY_FUNCTION__);
}

- (void)dropIndex {
	if (self.storageError != nil || self.databaseForInserts == nil || self.databaseForInserts->_database == NULL) return;
	NSUInteger sortDescCtr = self.sortDescriptors.count;
	NSUInteger groupCounter = 0;
	for (NSUInteger i = 0; i<sortDescCtr; i++) {
		NSString *groupName = [self indexNameForGroupLevel:sortDescCtr andIndex:groupCounter];
		NSNumber *key = [[NSNumber alloc] initWithUnsignedInteger: MADQueryCacheIndexDropIndexName];
		NSDictionary *parameters = [[NSDictionary alloc] initWithObjectsAndKeys: groupName, key, nil];
		NSError *errorQuery = nil;
		MADQuery *query = [[MADQueryCacheIndexDrop alloc] initWithObject:parameters];
		BOOL success = [self.databaseForInserts executeQuery:query withDataTable:self andError:&errorQuery];
		if (errorQuery != nil) {
			os_log_error(mlog, "%s SQL Error: %@", __PRETTY_FUNCTION__, errorQuery);
		}
		NSAssert(success, @"%s at %s", sqlite3_errmsg(_databaseForInserts->_database), __PRETTY_FUNCTION__);
		errorQuery = NULL;
	}
}

- (void)vacuumCacheDb {
	if (self.storageError != nil || self.databaseForInserts == nil || self.databaseForInserts->_database == NULL) return;
	NSError * __autoreleasing errorQuery = NULL;
	MADQuery *queryVacuum = [[MADQueryCacheVacuum alloc] init];
	BOOL success = [self.databaseForInserts executeQuery:queryVacuum withError:&errorQuery];
	NSAssert(success, @"%s at %s", sqlite3_errmsg(_databaseForInserts->_database), __PRETTY_FUNCTION__);
	// VACUUM rewrites the file but keeps every row, so the counter still describes it.
	// Deliberately not zeroed: -removeAllObjects is the only caller that wants an empty
	// table, and it zeroes the counter itself.
}

- (void)dropTable {
	// Drops this table by name, so -dropTableName: zeroes the counter below.
	[self dropTableName:[self tableName]];
}

- (void)dropTableName:(NSString *)tableName {
	if (self.storageError != nil || self.databaseForInserts == nil || self.databaseForInserts->_database == NULL) return;
	BOOL success;
	NSError * __autoreleasing errorQuery = NULL;
	MADQuery *queryDropTable = [[MADQueryCacheDropTable alloc] initWithObject:tableName];
	success = [self.databaseForInserts executeQuery: queryDropTable
										  withError: &errorQuery];
	NSAssert(success, @"%s at %s", sqlite3_errmsg(_databaseForInserts->_database), __PRETTY_FUNCTION__);
	// Only zero the counter when the table that went away is this one.  The method
	// takes any name, and dropping a foreign table must not touch this count.
	if ([tableName isEqualToString:[self tableName]]) {
		self.rowCounter = 0;
	}
}

- (void)deleteAll {
	if (self.storageError != nil || self.databaseForInserts == nil || self.databaseForInserts->_database == NULL) return;
	BOOL success;
	NSError * __autoreleasing errorQuery = NULL;
	NSString *tableName = [self tableName];
	MADQuery *queryDeleteAllFromTable;
	// -initWithObject: expects the parameters dictionary and subscripts it, so passing
	// the table name there raises on the first row; -initWithTableName: is the one that
	// takes a name.  Same call the sqlite driver makes in -beginBulkInsert.
	queryDeleteAllFromTable = [[MADQueryCacheDeleteAllFromTable alloc] initWithTableName:tableName];
	success = [self.databaseForInserts executeQuery: queryDeleteAllFromTable
										  withError: &errorQuery];
	NSAssert(success, @"%s at %s", sqlite3_errmsg(_databaseForInserts->_database),
			 __PRETTY_FUNCTION__);
	self.rowCounter = 0;
}

- (id)objectAtRow:(NSUInteger)row column:(NSUInteger)column {
	NSDictionary *objForRow = [self objectAtRow:row];
	if (objForRow == nil || column >= self.columnKeys.count) {
		return nil;
	}
	NSString *key = self.columnKeys[column];
	MADDataColumn *columnMetaData = self.columns[key];
	if (columnMetaData == nil) {
		return nil;
	}
	// -newCurrentObject: keys the row by MADDataColumn.identifier.
	return objForRow[columnMetaData.identifier];
}

- (NSDictionary *)objectAtRow:(NSUInteger)row {
	NSArray *objectAtRow = [self objectAtRow:row limit:1];
	return objectAtRow.firstObject;
}

- (NSDictionary *)queryDefinationSelect {
	return [self.class newQueryDefinitionSelect:self.columnKeys
									  tableName:[self tableName]
								sortDescriptors:self.sortDescriptors];
}

- (NSDictionary *)queryDefinationSelectWithLimit:(NSUInteger)limit
									   andOffset:(NSUInteger)offset {
	return [self.class newQueryDefinitionSelect:[self queryDefinationSelect]
									  withLimit:limit
									  andOffset:offset];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	if ([self reportStorageError:error]) return nil;
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:error]) return nil;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if ([self reportStorageError:error]) return nil;
		if (![self canReadVerifiedLockedWithError:error]) return nil;
		NSString *columnName = [self columnNameForIdentifier:columnKey];
		if (![self.columnKeys containsObject:columnName]) {
			os_log_error(mlog, "[MADDataTableFast %p dataForRow:%lu column:%@] Column not found", self, (unsigned long)rowID, columnKey);
			if (error != NULL) {
				*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:8927 userInfo:@{
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
					NSLocalizedDescriptionKey: NSLocalizedString(@"Missing results", @"Missing results")
				}];
			}
			return nil;
		}

		NSDictionary *result = nil;
		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil || databaseForSelects->_database == NULL) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The query could not run because the result table has no database.", @"Error when a result table has no SQLite connection for a query.") }];
			}
			return nil;
		}
		sqlite3_stmt *statement = [self selectStatementForColumn:columnName
														database:databaseForSelects
														   error:error];
		if (statement == NULL) {
			return nil;
		}

		sqlite3_bind_int64(statement, 1, (sqlite3_int64)rowID);
		int stepResult = sqlite3_step(statement);
		if (stepResult == SQLITE_SCHEMA) {
			// The table was rebuilt or extended under the cached statement.  The
			// prepare-per-call code this replaced never saw a stale statement, so
			// re-prepare once and retry to keep that behaviour.
			[self dropSelectStatementForColumn:columnName];
			statement = [self selectStatementForColumn:columnName
											  database:databaseForSelects
												 error:error];
			if (statement == NULL) {
				return nil;
			}
			sqlite3_bind_int64(statement, 1, (sqlite3_int64)rowID);
			stepResult = sqlite3_step(statement);
		}
		if (stepResult == SQLITE_ROW) {
			result = [self newCurrentObject:statement fieldKey:columnName error:error];
			MADDataColumn *column = self.columns[columnName];
			MADResult *value = (result != nil && column != nil) ? result[column.identifier] : nil;
			if (column != nil && MADDataTableFastValueIsUnrepresentable(value, column.type)) {
				if (error != NULL) *error = MADDataTableFastColumnRepresentationError(column.identifier ?: columnName);
				result = nil;
			}
		} else if (stepResult == SQLITE_DONE) {
			result = nil;
		} else {
			if (error != NULL) {
				*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:8927 userInfo:@{
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
					NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errstr(stepResult) encoding:NSUTF8StringEncoding] ?: @""
				}];
			}
			result = nil;
		}
		sqlite3_reset(statement);
		sqlite3_clear_bindings(statement);

		return result;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

/// The cached per-column select, prepared against the selects connection on the
/// first read.  The SQL is parameterized ("WHERE rowid = ?") so one statement
/// serves every row; the caller binds, steps, and resets.  Returns NULL after
/// setting *error (code -782) when the statement cannot be prepared -- the same
/// failure the prepare-per-call code reported.
- (sqlite3_stmt *)selectStatementForColumn:(NSString *)columnName
								  database:(MADDatabaseSqlite3 *)databaseForSelects
									 error:(NSError * __autoreleasing *)error {
	NSValue *cached = _selectStatementsByColumn[columnName];
	sqlite3_stmt *statement = cached.pointerValue;
	if (statement != NULL) {
		return statement;
	}

	NSString *tableName = [self tableName];
	// Project rowid as an explicit second column so -newCurrentObject:fieldKey:error:
	// can read it at a known, validated position as a signed 64-bit integer.
	NSString *sql = [[NSString alloc] initWithFormat:@"SELECT %@, rowid FROM %@ WHERE rowid = ?", columnName, tableName];
	char *queryString = sqlite3_mprintf("%s", sql.UTF8String);

	int prepareResult = sqlite3_prepare_v2(databaseForSelects->_database, queryString, -1, &statement, NULL);
	sqlite3_free(queryString);
	if (prepareResult != SQLITE_OK) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:NSStringFromClass([self class]) code:-782 userInfo:@{
				NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
				NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3_errstr(prepareResult) encoding:NSUTF8StringEncoding] ?: @""
			}];
		}
		return NULL;
	}

	if (_selectStatementsByColumn == nil) {
		_selectStatementsByColumn = [[NSMutableDictionary alloc] init];
	}
	_selectStatementsByColumn[columnName] = [NSValue valueWithPointer:statement];
	return statement;
}

- (void)dropSelectStatementForColumn:(NSString *)columnName {
	sqlite3_stmt *statement = _selectStatementsByColumn[columnName].pointerValue;
	[_selectStatementsByColumn removeObjectForKey:columnName];
	if (statement != NULL) {
		sqlite3_finalize(statement);
	}
}

- (void)invalidateSelectStatementCache {
	NSMutableDictionary *cache = _selectStatementsByColumn;
	_selectStatementsByColumn = nil;
	for (NSValue *value in cache.allValues) {
		sqlite3_finalize((sqlite3_stmt *)value.pointerValue);
	}
}

- (void)closeConnections {
	[self detachConnections];
}

- (void)beginReadTransaction {
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:NULL]) return;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if (![self canReadVerifiedLockedWithError:NULL]) return;
		// A table with no cache directory or delegate has no selects connection at all;
		// there is nothing to begin, so the pair is a no-op rather than a crash.
		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil) {
			return;
		}
		sqlite3 *database = databaseForSelects->_database;
		if (database == NULL) {
			return;
		}
		int resultCode = sqlite3_exec(database, "BEGIN", NULL, NULL, NULL);
		if (resultCode != SQLITE_OK) {
			os_log_debug(mlog, "[MADDataTableFast %p beginReadTransaction] BEGIN failed: %s", self, sqlite3_errstr(resultCode));
		}
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

- (void)commitReadTransaction {
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:NULL]) return;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if (![self canReadVerifiedLockedWithError:NULL]) return;
		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil) {
			return;
		}
		sqlite3 *database = databaseForSelects->_database;
		if (database == NULL) {
			return;
		}
		int resultCode = sqlite3_exec(database, "COMMIT", NULL, NULL, NULL);
		if (resultCode != SQLITE_OK) {
			os_log_debug(mlog, "[MADDataTableFast %p commitReadTransaction] COMMIT failed: %s", self, sqlite3_errstr(resultCode));
		}
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

// FIXME: Return error handler... remove credentals
/**
 * @param cacheId The cache ID or the row ID
 * @param outError An error pointer
 * @return A dictionary with the column names as keys and the values as value
 * Values are like NSNumber, NSNull, NSString, NSData, NSDate...
 */
- (NSDictionary <NSString *, MADResult *> *)dataForRow:(NSUInteger)cacheId
												 error:(NSError * __autoreleasing *)outError {
	if ([self reportStorageError:outError]) return nil;
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:outError]) return nil;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if ([self reportStorageError:outError]) return nil;
		if (![self canReadVerifiedLockedWithError:outError]) return nil;
		if (self.lastDataForCacheId != nil) {
			if (cacheId == self.lastDataForCacheId.index) {
				id cached = self.lastDataForCacheId.object;
				if (cached != nil) {
					return [[NSDictionary alloc] initWithDictionary:cached];
				}
				// A nil cached object is an invariant violation, not a normal miss.
				// Log it once per process; the query below still answers correctly.
				static dispatch_once_t onceToken;
				dispatch_once(&onceToken, ^{
					os_log_error(mlog, "[MADDataTableFast %p] the last-row cache held a nil object; requerying.", self);
				});
			}
		}

		NSDictionary * result = nil;
		NSString *tableName = [[self tableName] copy];

		NSNumber *keyRowId = [[NSNumber alloc] initWithShort: MADQuerySelectRowId];
		NSNumber *keyFieldKey = [[NSNumber alloc] initWithShort: MADQuerySelectFieldKeys];
		NSNumber *keyTableName = [[NSNumber alloc] initWithShort: MADQuerySelectTableName];
		NSNumber *cacheID = [[NSNumber alloc] initWithUnsignedInteger:cacheId];

		MADQuery * query = [[MADQueryCacheSelectRowId alloc] initWithObject: @{
			keyRowId: cacheID,
			keyFieldKey: self.columnKeys,
			keyTableName: tableName
		}];

		sqlite3_stmt *statement = NULL;
		NSError *error = nil;
		NSString *sql = [[query getSql:&error] copy];
		if (sql == nil) {
			if (outError != NULL) {
				*outError = error;
			}
			return nil;
		}

		char *queryString = sqlite3_mprintf("%s", sql.UTF8String);

		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil || databaseForSelects->_database == NULL) {
			if (outError != NULL) {
				*outError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												 code:MADDatabaseSqlite3ErrorExecuteFailed
											 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The query could not run because the result table has no database.", @"Error when a result table has no SQLite connection for a query.") }];
			}
			sqlite3_free(queryString);
			return nil;
		}
		int sqlite3_prepare = sqlite3_prepare_v2(databaseForSelects->_database, queryString, -1, &statement, NULL);
		if (sqlite3_prepare == SQLITE_OK) {
			int stepResult = sqlite3_step(statement);
			if (stepResult == SQLITE_ROW) {
				NSError *rowConversionError = nil;
				result = [self newCurrentObject:statement error:&rowConversionError];
				if (result == nil || rowConversionError != nil) {
					if (outError != NULL) *outError = rowConversionError ?: MADDataTableFastColumnRepresentationError(nil);
					result = nil;
				} else {
					MADIndex * lastDataForCacheId = [[MADIndex alloc] initWithIndex:cacheId
																		  andObject:result];
					self.lastDataForCacheId = lastDataForCacheId;
				}
			} else if (stepResult == SQLITE_DONE) {
				result = nil;
			} else {
				const char *sqlite3message = sqlite3_errstr(stepResult);
				[NSString stringWithCString:sqlite3message encoding:NSUTF8StringEncoding];
				NSString *message = [NSString stringWithFormat:@"%s", sqlite3message];
				if (outError != NULL) {
					*outError = [NSError errorWithDomain:NSStringFromClass([self class]) code:-782 userInfo:@{
						NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
						NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3message encoding:NSUTF8StringEncoding] ?: @""
					}];
				}
				os_log_error(mlog, "[MADDataTableFast %p dataForRow:%lu] Error: %@", self, (unsigned long)cacheId, message);
				result = nil;
			}
		} else {
			const char *sqlite3message = sqlite3_errstr(sqlite3_prepare);
			if (outError != NULL) {
				*outError = [NSError errorWithDomain:NSStringFromClass([self class]) code:-782 userInfo:@{
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Error", @"Error"),
					NSLocalizedDescriptionKey: [NSString stringWithCString:sqlite3message encoding:NSUTF8StringEncoding] ?: @""
				}];
			}
			os_log_error(mlog, "[MADDataTableFast %p dataForRow:%lu] Prepare failed: %s",
						 self, (unsigned long)cacheId, sqlite3message);
		}

		sqlite3_finalize(statement);
		sqlite3_free(queryString);

		return result;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

- (NSArray <NSDictionary <NSString *, MADResult *> *> *)whereClauseForGroupKeys:(NSArray <MADResult *> *)groupKeys {
	if (groupKeys.count == 0) {
		return @[];
	}
	[self setupGroupKeyIndexes];
	// The pairing is positional: the descriptor names the column a group key's value
	// filters on.  A key with no descriptor at its index cannot be named, so it is
	// left out and reported rather than walked off the end of the array.
	NSUInteger pairCount = MIN(groupKeys.count, self.sortDescriptors.count);
	if (pairCount < groupKeys.count) {
		os_log_error(mlog, "[MADDataTableFast %p whereClauseForGroupKeys:] %lu group keys but %lu sort descriptors; the tail is unmatched.",
					 self, (unsigned long)groupKeys.count, (unsigned long)self.sortDescriptors.count);
	}
	NSMutableArray <NSDictionary <NSString *, MADResult *> *> *whereClause = [[NSMutableArray alloc] initWithCapacity:pairCount];
	for (NSUInteger i = 0; i < pairCount; i++) {
		NSString *groupKeyName = [self.sortDescriptors[i].key copy];
		NSString *gk = [((NSString *)groupKeys[i]) copy];
		NSDictionary <NSString *, MADResult *> *whereStatement = [[NSDictionary alloc] initWithObjectsAndKeys:
																  groupKeyName, MADQueryKeyPredicateColumn,
																  gk, MADQueryKeyPredicateValue, nil];
		[whereClause addObject:whereStatement];
	}
	return whereClause;
}

- (NSArray <__kindof NSDictionary *> *)objectsForGroupKeys:(NSArray *)groupKeys {
	NSError *error = nil;
	NSArray *results = [self objectsForGroupKeys:groupKeys error:&error];
	if (error != nil) {
		os_log_error(mlog, "%s SQL Error: %@", __PRETTY_FUNCTION__, error);
	}
	// The legacy selector is declared nonnull; failure-aware callers use the
	// error variant above.
	return results ?: @[];
}

- (nullable NSDictionary *)newCurrentObjectForGroupLookup:(sqlite3_stmt *)statement
													error:(NSError * __autoreleasing *)error {
	NSMutableDictionary *currentObject = [[NSMutableDictionary alloc] initWithCapacity:self.columns.count + 1];
	int expectedColumns = (int)self.columnKeys.count + 1;
	if (sqlite3_column_count(statement) != expectedColumns) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(
			[NSString stringWithFormat:@"group lookup returned %d columns for %lu keys plus rowid",
				sqlite3_column_count(statement), (unsigned long)self.columnKeys.count]);
		return nil;
	}
	NSNumber *rowid = MADDataTableFastRowIDValue(statement, expectedColumns - 1);
	if (rowid == nil) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"group lookup rowid column unavailable");
		return nil;
	}
	// Write the rowid before the group key fields so a column literally named
	// MADIdentifierROWID keeps its value; the query projects rowid last, so it
	// never masks a real column of the row table (which are c<hash> names).
	[currentObject setValue:rowid forKey:MADIdentifierROWID];
	int columnCounter = 0;
	for (NSString *key in self.columnKeys) {
		MADDataColumn *dataColumn = self.columns[key];
		if (dataColumn == nil) {
			if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"missing column metadata");
			return nil;
		}
		NSError *valueError = nil;
		MADResult *columnValue = [MADDatabaseSqlite3 databaseResultValue: statement
															columnNumber: columnCounter
																dataType: dataColumn.type
																   error: &valueError];
		if (valueError != nil) {
			if (error != NULL) *error = MADDataTableFastColumnReadError(valueError, dataColumn.identifier ?: key);
			return nil;
		}
		if (MADDataTableFastValueIsUnrepresentable(columnValue, dataColumn.type)) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorValueUnrepresentable
										 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The group data could not be represented.", @"Error when a group-key row value cannot be converted."),
					NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
						NSLocalizedString(@"The value for column '%@' could not be converted.", @"Failure reason naming the column whose group-key value could not be represented."),
						dataColumn.identifier ?: key],
				}];
			}
			return nil;
		}
		[currentObject setValue: columnValue
						 forKey: dataColumn.identifier];
		columnCounter++;
	}
	return currentObject;
}

- (NSArray <__kindof NSDictionary *> *)objectsForGroupKeys:(NSArray *)groupKeys
													 error:(NSError * __autoreleasing *)error {
	if ([self reportStorageError:error]) return nil;
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:error]) return nil;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if ([self reportStorageError:error]) return nil;
		if (![self canReadVerifiedLockedWithError:error]) return nil;
		MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_calls);
		NSArray *whereClause = [[self whereClauseForGroupKeys:groupKeys] copy];

		NSNumber *selectFieldKeys = [[NSNumber alloc] initWithShort: MADQuerySelectFieldKeys];
		NSNumber *selectTableName = [[NSNumber alloc] initWithShort: MADQuerySelectTableName];
		NSNumber *selectPredicates = [[NSNumber alloc] initWithShort: MADQuerySelectPredicates];
		NSNumber *selectSortDescriptors = [[NSNumber alloc] initWithShort: MADQuerySelectSortDescriptors];
		NSNumber *selectFieldDescriptors = [[NSNumber alloc] initWithShort: MADQuerySelectFieldDescriptors];

		NSDictionary *querySelect = [[NSDictionary alloc] initWithObjectsAndKeys:
									 self.columnKeys,         selectFieldKeys,
									 self.tableName,          selectTableName,
									 whereClause,        selectPredicates,
									 self.sortDescriptors,    selectSortDescriptors,
									 self.columns,            selectFieldDescriptors,
									 nil];

		MADQuery <MADQueryDataBindingProtocol> *query = [[MADQuerySelectItemsForGroup alloc] initWithObject:querySelect];

		sqlite3_stmt *statement = NULL;
		NSError *sqlError = nil;
		NSString *sql = [[query getSql:&sqlError] copy];
		if (sqlError != nil || sql == nil || sql.length == 0) {
			if (error != NULL) {
				NSMutableDictionary *info = [NSMutableDictionary dictionary];
				info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The group-key query could not be generated.", @"Error when the group-key lookup cannot produce SQL.");
				if (sqlError != nil) info[NSUnderlyingErrorKey] = sqlError;
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:info];
			}
			return nil;
		}
		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil || databaseForSelects->_database == NULL) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The group-key query could not run because the result table has no database.", @"Error when a result table has no SQLite connection for a group-key lookup.") }];
			}
			return nil;
		}
		char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
		if (queryString == NULL) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The group-key query could not be prepared.", @"Error when SQLite could not allocate group-key query text.") }];
			}
			return nil;
		}
		MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_prepares);
		int prepareResult = sqlite3_prepare_v2(databaseForSelects->_database, queryString, -1, &statement, NULL);
		if (prepareResult != SQLITE_OK) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_prepare_failures);
			MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_failures);
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			if (statement != NULL) sqlite3_finalize(statement);
			sqlite3_free(queryString);
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The group-key query could not be prepared.", @"Error when a group-key lookup fails to prepare."),
					NSLocalizedFailureReasonErrorKey: reason,
				}];
			}
			return nil;
		}
		BOOL bound = YES;
		NSError *bindingFailure = nil;
		for (MADDatabaseDataBinding *dataBinding in query.binaryBindings) {
			if (dataBinding.error != nil) {
				bound = NO;
				bindingFailure = MADDataTableFastBindingError(dataBinding.error, nil);
				break;
			}
			if (![databaseForSelects bindStatement:(void **)&statement withBindings:dataBinding]) {
				bound = NO;
				NSError *pairingError = [dataBinding canonicalValidationError];
				if (pairingError != nil) {
					bindingFailure = MADDataTableFastBindingError(pairingError, nil);
				}
				break;
			}
		}
		if (!bound) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_bind_failures);
			MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_failures);
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			sqlite3_clear_bindings(statement);
			sqlite3_finalize(statement);
			sqlite3_free(queryString);
			if (error != NULL) {
				*error = bindingFailure ?: [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
															   code:MADDatabaseSqlite3ErrorExecuteFailed
														   userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The group-key query parameters could not be bound.", @"Error when a group-key lookup fails to bind its parameters."),
					NSLocalizedFailureReasonErrorKey: reason,
				}];
			}
			return nil;
		}
		NSMutableArray <__kindof NSDictionary *> *results = [[NSMutableArray alloc] init];
		NSError *stepError = nil;
		int stepResult = SQLITE_ROW;
		while ((stepResult = sqlite3_step(statement)) == SQLITE_ROW) {
			NSDictionary *result = [self newCurrentObjectForGroupLookup:statement error:&stepError];
			if (result == nil) {
				break;
			}
			[results addObject:result];
		}
		MAD_AGGREGATE_DIAG_ADD(MADDiag_group_lookup_rows_materialized, results.count);
		MAD_AGGREGATE_DIAG_ADD(MADDiag_group_lookup_step_calls, results.count + 1);
		if (stepError == nil && stepResult != SQLITE_DONE) {
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			stepError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											code:MADDatabaseSqlite3ErrorExecuteFailed
										userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The group-key query could not run.", @"Error when stepping a group-key lookup fails."),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
		}
		sqlite3_clear_bindings(statement);
		int finalizeResult = sqlite3_finalize(statement);
		if (stepError == nil && finalizeResult != SQLITE_OK) {
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			stepError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											code:MADDatabaseSqlite3ErrorExecuteFailed
										userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The group-key query could not complete.", @"Error when finalizing a group-key lookup fails."),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
		}
		sqlite3_free(queryString);
		if (stepError != nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_group_lookup_failures);
			if (error != NULL) *error = stepError;
			os_log_error(mlog, "%s SQL Error: %@", __PRETTY_FUNCTION__, stepError);
			return nil;
		}
		return results;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

// FIXME: Return error handler... remove credentals
- (NSArray *)objectAtRow:(NSUInteger)row limit:(NSUInteger)limit {
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:NULL]) return @[];
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if (![self canReadVerifiedLockedWithError:NULL]) return @[];
		MADQuery *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys: self.columnKeys
																		   tableName: [self tableName]
																	 sortDescriptors: self.sortDescriptors
																			   limit: limit
																			  offset: row
																		   dropRowID: NO
																			 columns: self.columns];
		NSMutableArray *results = [[NSMutableArray alloc] initWithCapacity:limit];

		if (row != NSNotFound && limit > 0) {
			MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
			sqlite3 *handle = (databaseForSelects != nil) ? (sqlite3 *)databaseForSelects->_database : NULL;
			if (handle == NULL) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] no result database",
							 self, (unsigned long)row, (unsigned long)limit);
				return results;
			}
			NSError *error = nil;
			NSString *sql = [[query getSql:&error] copy];
			if (sql.length == 0) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] no SQL: %@",
							 self, (unsigned long)row, (unsigned long)limit, error);
				return results;
			}
			char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
			if (queryString == NULL) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] could not allocate SQL",
							 self, (unsigned long)row, (unsigned long)limit);
				return results;
			}
			sqlite3_stmt *statement = NULL;
			int prepareResult = sqlite3_prepare_v2(handle, queryString, -1, &statement, NULL);
			if (prepareResult != SQLITE_OK || statement == NULL) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] prepare failed: %s",
							 self, (unsigned long)row, (unsigned long)limit, sqlite3_errmsg(handle));
				if (statement != NULL) sqlite3_finalize(statement);
				sqlite3_free(queryString);
				return results;
			}
			int stepResult = SQLITE_ROW;
			BOOL conversionFailed = NO;
			while ((stepResult = sqlite3_step(statement)) == SQLITE_ROW) {
				NSError *rowError = nil;
				NSDictionary *currentObject = [self newCurrentObject:statement error:&rowError];
				if (currentObject == nil) {
					os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] row read failed: %@",
								 self, (unsigned long)row, (unsigned long)limit, rowError);
					conversionFailed = YES;
					break;
				}
				[results addObject:currentObject];
			}
			if (!conversionFailed && stepResult != SQLITE_DONE) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] step failed: %s",
							 self, (unsigned long)row, (unsigned long)limit, sqlite3_errmsg(handle));
			}
			int finalizeResult = sqlite3_finalize(statement);
			if (finalizeResult != SQLITE_OK && !conversionFailed && stepResult == SQLITE_DONE) {
				os_log_error(mlog, "[MADDataTableFast %p objectAtRow:%lu limit:%lu] finalize failed: %s",
							 self, (unsigned long)row, (unsigned long)limit, sqlite3_errmsg(handle));
			}
			sqlite3_free(queryString);
		}
		return results;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

- (NSEnumerator *)columnsEnumerator {
	return self.columns.keyEnumerator;
}

- (NSEnumerator *)objectEnumerator {
	if (self.columns.count <= 0) {
		os_log_error(mlog, "[MADDataTableFast %p objectEnumerator] No columns.", self);
		return nil;
	}
	return [self objectEnumeratorFromRow: 0 limit: NSNotFound error: NULL];
}

- (nullable MADDataTableObjectEnumerator *)objectEnumeratorFromRow:(NSUInteger)offset
														  limit:(NSUInteger)limit
														  error:(NSError * _Nullable __autoreleasing *)error {
	if (self.storageError != nil) {
		if (error != NULL) {
			*error = [self.storageError copy];
			return nil;
		}
		return [[MADDataTableObjectEnumerator alloc] initWithError:self.storageError];
	}
	if (self.columns.count <= 0) {
		os_log_error(mlog, "[MADDataTableFast %p objectEnumeratorFromRow:] No columns.", self);
		return nil;
	}
	NSUInteger queryLimit = limit;
	NSUInteger queryOffset = offset;
	if (limit == NSNotFound && offset == 0) {
		queryLimit = NSNotFound;
		queryOffset = NSNotFound;
	}
	MADQuery *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:self.columnKeys
																	   tableName:[self tableName]
																 sortDescriptors:self.sortDescriptors
																		   limit:queryLimit
																		  offset:queryOffset
																	   dropRowID:NO
																		 columns:self.columns];
	if (self.verifiedBinding != nil) {
		BOOL fresh = (limit == NSNotFound) && !self.verifiedStreamReusesFreshEpoch;
		NSError *leaseError = nil;
		id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:fresh error:&leaseError];
		if (lease == nil) {
			NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
			if (error != NULL) {
				*error = failure;
				return nil;
			}
			return [[MADDataTableObjectEnumerator alloc] initWithError:failure];
		}
		return [[MADDataTableObjectEnumerator alloc] initWithVerifiedLease:lease
																	 columns:self.columns
																  columnKeys:self.columnKeys
																	   query:query
																	   error:error];
	}
	MADDatabaseConnection *databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.urlFastCache];
	return [[MADDataTableObjectEnumerator alloc] initWithDatabaseConnection: databaseConnection
																	  columns: self.columns
																   columnKeys: self.columnKeys
																		query: query
																		error: error];
}


- (NSEnumerator<__kindof NSObject <NSCopying, NSSecureCoding> *> *)enumeratorForAllObjectsSortedRowIdOnly {
	if (self.storageError != nil) {
		return [[MADDataTableSingleColumnEnumerator alloc] initWithError:self.storageError];
	}
	
	MADQuery *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys: @[]
																	   tableName: [self tableName]
																 sortDescriptors: self.sortDescriptors
																		   limit: NSNotFound
																		  offset: NSNotFound
																	   dropRowID: NO
																		 columns: self.columns];
	
	MADDataColumn *rowid = [[MADDataColumn alloc] initWithIdentifier:MADIdentifierROWID];
	rowid.type = MADDataTypeInteger;
	
	NSDictionary <__kindof NSString *, __kindof MADDataColumn *> *columns = [[NSDictionary alloc] initWithObjectsAndKeys: rowid, MADIdentifierROWID, nil];
	NSArray <__kindof NSString *> *columnKeys = [[NSArray alloc] initWithObjects: MADIdentifierROWID, nil];
	if (self.verifiedBinding != nil) {
		NSError *leaseError = nil;
		BOOL fresh = !self.verifiedStreamReusesFreshEpoch;
		id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:fresh error:&leaseError];
		if (lease == nil) {
			NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
			return [[MADDataTableSingleColumnEnumerator alloc] initWithError:failure];
		}
		return [[MADDataTableSingleColumnEnumerator alloc] initWithVerifiedLease:lease
																		 columns:columns
																	  columnKeys:columnKeys
																		   query:query];
	}
	MADDatabaseConnection *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.urlFastCache];
	NSEnumerator<__kindof NSObject <NSCopying, NSSecureCoding> *> *enumerator = [[MADDataTableSingleColumnEnumerator alloc] initWithDatabaseConnection: connection
																																			   columns: columns
																																			columnKeys: columnKeys
																																				 query: query];
	return enumerator;
}


- (NSEnumerator *)enumeratorForKeyObjectsSorted {
	if (self.storageError != nil) {
		return [[MADDataTableObjectEnumerator alloc] initWithError:self.storageError];
	}
	[self setupGroupKeyIndexes];
	NSArray <NSString *> *columnKeys = [self columnKeysForSortDescriptors];
	if (columnKeys.count == 0) {
		return [self enumeratorForAllObjectsSortedRowIdOnly];
	}
	
	// The query is handed the cache's columns so the ORDER BY picks each key's
	// collation from its own MADDataType: text keys sort under LSASC, which is
	// the same comparison the report formatter finds group boundaries with
	// (docs/project/registers/BUGS.md, "The cache's ORDER BY ignores column types").
	MADQuery *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:columnKeys
																	   tableName:[self tableName]
																 sortDescriptors:self.sortDescriptors
																		   limit:NSNotFound
																		  offset:NSNotFound
																	   dropRowID:NO
																		 columns:self.columns];
	if (self.verifiedBinding != nil) {
		NSError *leaseError = nil;
		BOOL fresh = !self.verifiedStreamReusesFreshEpoch;
		id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:fresh error:&leaseError];
		if (lease == nil) {
			NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
			return [[MADDataTableObjectEnumerator alloc] initWithError:failure];
		}
		return [[MADDataTableObjectEnumerator alloc] initWithVerifiedLease:lease
																	 columns:self.columns
																  columnKeys:columnKeys
																	   query:query
																	   error:NULL];
	}
	MADDatabaseConnection *dbConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.urlFastCache];
	return [[MADDataTableObjectEnumerator alloc] initWithDatabaseConnection: dbConnection
																	columns: self.columns
																 columnKeys: columnKeys
																	  query: query];
}


- (NSEnumerator *)enumeratorForAllObjectsSorted {
	if (self.storageError != nil) {
		return [[MADDataTableObjectEnumerator alloc] initWithError:self.storageError];
	}
	MADQuery *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:self.columnKeys
																	   tableName:[self tableName]
																 sortDescriptors:self.sortDescriptors
																		   limit:NSNotFound
																		  offset:NSNotFound
																	   dropRowID:NO
																		 columns:self.columns];
	
	if (self.verifiedBinding != nil) {
		NSError *leaseError = nil;
		BOOL fresh = !self.verifiedStreamReusesFreshEpoch;
		id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:fresh error:&leaseError];
		if (lease == nil) {
			NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
			return [[MADDataTableObjectEnumerator alloc] initWithError:failure];
		}
		return [[MADDataTableObjectEnumerator alloc] initWithVerifiedLease:lease
																	 columns:self.columns
																  columnKeys:self.columnKeys
																	   query:query
																	   error:NULL];
	}
	MADDatabaseConnection *dbConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.urlFastCache];
	return [[MADDataTableObjectEnumerator alloc] initWithDatabaseConnection: dbConnection
																	columns: self.columns
																 columnKeys: self.columnKeys
																	  query: query];
}


- (NSArray *)allObjects {
	if (self.columnKeys.count == 0) {
		return @[];
	}
	return [self objectAtRow:0 limit:self.numberOfRows];
}

- (NSUInteger)count {
	return [self numberOfRows];
}

- (NSUInteger)numberOfColumns { return  self.columnKeys.count; }

- (NSUInteger)numberOfRows { return self.rowCounter; }

- (nullable NSString *)columnKeyForColumnName:(NSString *)columnName {
	for (NSString *columnKey in self.columnKeys) {
		MADDataColumn *column = self.columns[columnKey];
		if ([column.fieldName isEqualToString:columnName]) {
			return [NSString stringWithString: columnKey];
			break;
		}
	}
	//NSAssert(false, @"Should not get here.");
	return nil;
}

- (NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query {
	NSError *error = nil;
	NSObject <NSCopying, NSSecureCoding> *result = [self runSelectQuery:query error:&error];
	if (error != nil) {
		os_log_error(mlog, "Error: %@", error);
	}
	return result;
}

- (NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
												   error:(NSError * __autoreleasing *)error {
	if ([self reportStorageError:error]) return nil;
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:error]) return nil;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if ([self reportStorageError:error]) return nil;
		if (![self canReadVerifiedLockedWithError:error]) return nil;
		sqlite3_stmt *statement = NULL;
		NSError *sqlError = nil;
		NSString *sql = [[query getSql:&sqlError] copy];
		if (sqlError != nil || sql == nil) {
			if (error != NULL) {
				NSMutableDictionary *info = [NSMutableDictionary dictionary];
				info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The query could not be generated.", @"Error when an aggregate or select query could not produce SQL.");
				if (sqlError != nil) info[NSUnderlyingErrorKey] = sqlError;
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:info];
			}
			return nil;
		}
		if (sql.length == 0) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The query produced no SQL.", @"Error when an aggregate or select query generated empty SQL.") }];
			}
			return nil;
		}
		MADDatabaseSqlite3 *databaseForSelects = self.databaseForSelects;
		if (databaseForSelects == nil || databaseForSelects->_database == NULL) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The query could not run because the result table has no database.", @"Error when a result table has no SQLite connection for a query.") }];
			}
			return nil;
		}
		char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
		if (queryString == NULL) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The query could not be prepared.", @"Error when SQLite could not allocate the query text.") }];
			}
			return nil;
		}
		MAD_AGGREGATE_DIAG_INC(MADDiag_sql_prepare_attempts);
		int prepareResult = sqlite3_prepare_v2(databaseForSelects->_database, queryString, -1, &statement, NULL);
		if (prepareResult != SQLITE_OK) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_sql_prepare_failures);
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			if (statement != NULL) sqlite3_finalize(statement);
			sqlite3_free(queryString);
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											 code:MADDatabaseSqlite3ErrorExecuteFailed
										 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query could not be prepared.", @"Error when an aggregate or select query fails to prepare."),
					NSLocalizedFailureReasonErrorKey: reason,
				}];
			}
			return nil;
		}
		BOOL bound = YES;
		NSError *bindingFailure = nil;
		for (MADDatabaseDataBinding *dataBinding in query.binaryBindings) {
			if (dataBinding.error != nil) {
				bound = NO;
				bindingFailure = MADDataTableFastBindingError(dataBinding.error, nil);
				break;
			}
			if (![databaseForSelects bindStatement:(void **)&statement withBindings:dataBinding]) {
				bound = NO;
				NSError *pairingError = [dataBinding canonicalValidationError];
				if (pairingError != nil) {
					bindingFailure = MADDataTableFastBindingError(pairingError, nil);
				}
				break;
			}
		}
		if (!bound) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_sql_bind_failures);
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			sqlite3_clear_bindings(statement);
			sqlite3_finalize(statement);
			sqlite3_free(queryString);
			if (error != NULL) {
				*error = bindingFailure ?: [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
															   code:MADDatabaseSqlite3ErrorExecuteFailed
														   userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query parameters could not be bound.", @"Error when an aggregate or select query fails to bind its parameters."),
					NSLocalizedFailureReasonErrorKey: reason,
				}];
			}
			return nil;
		}

		MAD_AGGREGATE_DIAG_INC(MADDiag_sql_step_calls);
		int stepResult = sqlite3_step(statement);
		if (stepResult == SQLITE_ROW) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_sql_rows_returned);
		}
		MAD_AGGREGATE_DIAG_ADD(MADDiag_sql_vm_steps, sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 0));
		MAD_AGGREGATE_DIAG_ADD(MADDiag_sql_fullscan_steps, sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_FULLSCAN_STEP, 0));
		NSObject <NSCopying, NSSecureCoding> *result = nil;
		NSError *resultError = nil;
		if (stepResult == SQLITE_ROW) {
			MADDataType resultDataType = MADDataTypeUnknown;
			if ([query conformsToProtocol: @protocol(MADQueryResultDataTypeProtocol)]) {
				resultDataType = ((id <MADQueryResultDataTypeProtocol>)query).resultDataType;
			}
			NSError *valueError = nil;
			result = [MADDatabaseSqlite3 databaseResultValue: statement
												columnNumber: 0
													dataType: resultDataType
													   error: &valueError];
			if (valueError != nil) {
				result = nil;
				resultError = valueError;
			} else if (result == nil) {
				resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												   code:MADDatabaseSqlite3ErrorValueUnrepresentable
											   userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted."),
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The first column's value could not be converted to a result object.", @"Failure reason when SQLite returns a value that cannot be represented as a result."),
				}];
			} else if (resultDataType == MADDataTypeDecimal && [result isKindOfClass:[NSString class]]) {
				result = nil;
				resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
												   code:MADDatabaseSqlite3ErrorValueUnrepresentable
											   userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query result is not a representable decimal.", @"Error when an exact decimal query result cannot be represented."),
					NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The exact decimal result could not be parsed as a finite decimal.", @"Failure reason when a query returns non-finite or unparseable decimal text."),
				}];
			} else if ([result isKindOfClass:[NSNumber class]] && !MADNumberIsBoolean((NSNumber *)result)) {
				double numeric = [(NSNumber *)result doubleValue];
				if (!isfinite(numeric)) {
					result = nil;
					resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
													   code:MADDatabaseSqlite3ErrorValueUnrepresentable
												   userInfo:@{
						NSLocalizedDescriptionKey: NSLocalizedString(@"The query result could not be represented.", @"Error when a query result value cannot be converted."),
						NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The first column's value could not be converted to a result object.", @"Failure reason when SQLite returns a value that cannot be represented as a result."),
					}];
				}
			}
		} else if (stepResult != SQLITE_DONE) {
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											   code:MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query could not run.", @"Error when an aggregate or select query fails while stepping."),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
		}
		int finalizeResult = sqlite3_finalize(statement);
		if (resultError == nil && finalizeResult != SQLITE_OK) {
			NSString *reason = [NSString stringWithUTF8String: sqlite3_errmsg(databaseForSelects->_database)] ?: @"";
			resultError = [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
											   code:MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query could not complete.", @"Error when finalizing a query fails."),
				NSLocalizedFailureReasonErrorKey: reason,
			}];
			result = nil;
		}
		sqlite3_free(queryString);
		if (resultError != nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_sql_execution_failures);
			if (error != NULL) *error = resultError;
			os_log_error(mlog, "[MADDataTableFast %p runSelectQuery] %@", self, resultError);
			return nil;
		}
		return result;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

//- (NSUInteger)columnIndexForKey:(NSString *)key {
//	return [self.columnKeys indexOfObject:key];
//}

- (id)newCurrentObject:(sqlite3_stmt *)statement
			  fieldKey:(NSString *)fieldKey
				 error:(NSError * __autoreleasing *)error {
	MADDataColumn *dataColumn = self.columns[fieldKey];
	if (dataColumn == nil) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"missing column metadata");
		return nil;
	}
	if (sqlite3_column_count(statement) != 2) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"single-column select did not return value and rowid");
		return nil;
	}
	NSMutableDictionary *currentObject = [[NSMutableDictionary alloc] initWithCapacity:2];
	// The rowid key is written first so a column whose own public identifier is
	// MADIdentifierROWID keeps its value instead of being overwritten by the id.
	NSNumber *rowid = MADDataTableFastRowIDValue(statement, 1);
	if (rowid == nil) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"single-column rowid column unavailable");
		return nil;
	}
	[currentObject setValue:rowid forKey:MADIdentifierROWID];
	NSError *valueError = nil;
	NSObject <NSCopying, NSSecureCoding> *columnValue = [MADDatabaseSqlite3 databaseResultValue: statement
																				   columnNumber: 0
																					   dataType: dataColumn.type
																						  error: &valueError];
	if (valueError != nil) {
		if (error != NULL) *error = MADDataTableFastColumnReadError(valueError, dataColumn.identifier ?: fieldKey);
		return nil;
	}
	if (MADDataTableFastValueIsUnrepresentable(columnValue, dataColumn.type)) {
		if (error != NULL) *error = MADDataTableFastColumnRepresentationError(dataColumn.identifier ?: fieldKey);
		return nil;
	}
	[currentObject setValue: columnValue
					 forKey: dataColumn.identifier];
	return currentObject;
}

- (nullable NSDictionary <NSString *, MADResult *> *)newCurrentObject:(sqlite3_stmt *)statement
																 error:(NSError * __autoreleasing *)error {
	NSMutableDictionary *currentObject = [[NSMutableDictionary alloc] initWithCapacity:self.columns.count + 1];
	int expectedColumns = (int)self.columnKeys.count + 1;
	if (sqlite3_column_count(statement) != expectedColumns) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(
			[NSString stringWithFormat:@"row select returned %d columns for %lu keys plus rowid",
				sqlite3_column_count(statement), (unsigned long)self.columnKeys.count]);
		return nil;
	}
	NSNumber *rowid = MADDataTableFastRowIDValue(statement, expectedColumns - 1);
	if (rowid == nil) {
		if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"rowid column unavailable");
		return nil;
	}
	// The rowid key is written before the column values so a column whose own
	// identifier is MADIdentifierROWID keeps its value rather than being replaced.
	[currentObject setValue:rowid forKey:MADIdentifierROWID];
	int columnCounter = 0;
	for (NSString *key in self.columnKeys) {
		MADDataColumn *dataColumn = self.columns[key];
		if (dataColumn == nil) {
			if (error != NULL) *error = MADDataTableFastUnexpectedColumnLayoutError(@"missing column metadata");
			return nil;
		}
		NSError *valueError = nil;
		MADResult *columnValue = [MADDatabaseSqlite3 databaseResultValue: statement
															columnNumber: columnCounter
																dataType: dataColumn.type
																   error: &valueError];
		if (valueError != nil) {
			if (error != NULL) *error = MADDataTableFastColumnReadError(valueError, dataColumn.identifier ?: key);
			return nil;
		}
		if (MADDataTableFastValueIsUnrepresentable(columnValue, dataColumn.type)) {
			if (error != NULL) *error = MADDataTableFastColumnRepresentationError(dataColumn.identifier ?: key);
			return nil;
		}
		[currentObject setValue: columnValue forKey: dataColumn.identifier];
		columnCounter++;
	}
	return currentObject;
}

/*! Call before bulk insert of data. */

- (void)beginBulkInsert {
	_bulkInsertLoop = NO;
	_bulkInsertColumns = nil;
	NSError *reopenError = nil;
	if (![self reopenDbConnectionWithError: &reopenError]) {
		os_log_error(mlog, "[MADDataTableFast %p] beginBulkInsert could not reconnect: %@", self,
					 reopenError.localizedDescription ?: @"unknown error");
		return;
	}
	if (self.databaseForInserts == nil || self.databaseForInserts.databaseHandle == NULL) {
		NSError *failure = [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain
											   code: MADDatabaseSqlite3ErrorExecuteFailed
										   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The result table has no database.", @"Error when a result table has no SQLite connection for bulk insert.") }];
		[self recordStorageFailure: failure];
		return;
	}
	_sortDescriptorsSet = NO;
	[self createIndex];
	[self.databaseForInserts beginBulkInsert];

	MADQueryCacheAddRow *bulkInsertQuery = [[MADQueryCacheAddRow alloc] initWithObject: self];
	self.bulkInsertQuery = bulkInsertQuery;
	_bulkInsertLoop = YES;
	
	if (self.queueBulkAdd == nil) {
		dispatch_queue_t queue = dispatch_queue_create(MADQueueBulkAdd, DISPATCH_QUEUE_SERIAL);
		self.queueBulkAdd = queue;
	}
	
}

/*! Call right after bulk insert of data. */

- (void)endBulkInsert {

	__block MADDataTableFast *myself = self;
	__block BOOL internalBulkInsertLoop = _bulkInsertLoop;
	dispatch_barrier_sync(self.queueBulkAdd, ^{
		// The barrier is the only point at which no -addRow: is running, so the
		// cached statement may only be torn down inside it.
		sqlite3_finalize(myself->_statementInsert);
		myself->_statementInsert = NULL;
		internalBulkInsertLoop = NO;
		myself->_bulkInsertColumns = nil;
		if (myself.databaseForInserts != nil) {
			[(MADDatabaseSqlite3 *)myself.databaseForInserts endBulkInsert];
		}
	});
	_bulkInsertLoop = internalBulkInsertLoop;
}

- (NSEnumerator *)enumeratorForRowIds:(NSArray *)cacheIds { //Note, software currently usues
	if (self.storageError != nil) {
		return [[MADDataTableObjectEnumerator alloc] initWithError:self.storageError];
	}
	//  NSArray for row ids
	NSDictionary <NSString *, MADDataColumn *> *columns = [NSDictionary dictionaryWithDictionary:self.columns];
	
	MADQuery *query = [[MADQueryCacheSelectRowIds alloc] initWithRowIDs:cacheIds
															  tableName:[self tableName]
														sortDescriptors:self.sortDescriptors
																columns:self.columns];
	if (self.verifiedBinding != nil) {
		NSError *leaseError = nil;
		BOOL fresh = !self.verifiedStreamReusesFreshEpoch;
		id<MADVerifiedRowLease> lease = [self newVerifiedLeaseWithFreshContentVerification:fresh error:&leaseError];
		if (lease == nil) {
			NSError *failure = leaseError ?: MADTableVerifiedFailure(MADDatabaseSqlite3ErrorExecuteFailed, @"The verified result is no longer available.");
			return [[MADDataTableObjectEnumerator alloc] initWithError:failure];
		}
		return [[MADDataTableObjectEnumerator alloc] initWithVerifiedLease:lease
																	columns:columns
																 columnKeys:self.columnKeys
																	  query:query
																	  error:NULL];
	}
	MADDatabaseConnection *databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.urlFastCache];
	NSEnumerator *data = [[MADDataTableObjectEnumerator alloc] initWithDatabaseConnection: databaseConnection
																				  columns: columns
																			   columnKeys: self.columnKeys
																					query: query];
	return data;
}


- (id)debugQuickLookObject {
	NSMutableString *description = [[NSMutableString alloc] initWithString:@"Table name: "];
	[description appendString:[self tableName]];
	[description appendFormat:@"\nColumn keys: %@", self.columnKeys];
	return description;
}

static BOOL MADDataTableFastAsciiEqualsCI(const unsigned char *bytes, int length, const char *token) {
	for (int i = 0; i < length; i++) {
		unsigned char c = bytes[i];
		if (c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
		if (c != (unsigned char)token[i]) return NO;
	}
	return YES;
}

static BOOL MADDataTableFastBytesAreNonFinite(const unsigned char *bytes, int length) {
	if (bytes == NULL || length <= 0) return NO;
	// Match the C-string conversion the enumerator path sees: bytes beyond an
	// embedded NUL are not part of the value.
	for (int i = 0; i < length; i++) {
		if (bytes[i] == 0) { length = i; break; }
	}
	if (length <= 0) return NO;
	for (int i = 0; i < length; i++) {
		if (bytes[i] >= 0x80) {
			NSString *text = [[NSString alloc] initWithBytes: bytes
													  length: (NSUInteger)length
													encoding: NSUTF8StringEncoding];
			if (text == nil) return NO;
			NSString *trimmed = [text stringByTrimmingCharactersInSet:
				[NSCharacterSet whitespaceAndNewlineCharacterSet]];
			NSString *lower = trimmed.lowercaseString;
			return [lower isEqualToString: @"nan"] || [lower isEqualToString: @"+nan"] ||
				[lower isEqualToString: @"-nan"] || [lower isEqualToString: @"inf"] ||
				[lower isEqualToString: @"+inf"] || [lower isEqualToString: @"-inf"] ||
				[lower isEqualToString: @"infinity"] || [lower isEqualToString: @"+infinity"] ||
				[lower isEqualToString: @"-infinity"];
		}
	}
	int start = 0;
	int end = length;
	while (start < end && (bytes[start] == ' ' || bytes[start] == '\t' || bytes[start] == '\n' ||
						   bytes[start] == '\r' || bytes[start] == '\v' || bytes[start] == '\f')) start++;
	while (end > start && (bytes[end - 1] == ' ' || bytes[end - 1] == '\t' || bytes[end - 1] == '\n' ||
						   bytes[end - 1] == '\r' || bytes[end - 1] == '\v' || bytes[end - 1] == '\f')) end--;
	int tokenStart = start;
	if (tokenStart < end && (bytes[tokenStart] == '+' || bytes[tokenStart] == '-')) tokenStart++;
	int tokenLength = end - tokenStart;
	if (tokenLength == 3) {
		return MADDataTableFastAsciiEqualsCI(bytes + tokenStart, 3, "nan") ||
			MADDataTableFastAsciiEqualsCI(bytes + tokenStart, 3, "inf");
	}
	if (tokenLength == 8) {
		return MADDataTableFastAsciiEqualsCI(bytes + tokenStart, 8, "infinity");
	}
	return NO;
}

- (BOOL)containsNonFiniteNumericValueWithDetail:(NSString * _Nullable * _Nullable)detail
									 incomplete:(BOOL * _Nullable)incomplete
										handled:(BOOL * _Nullable)handled {
	if (![self prepareVerifiedAccessWithFreshContentVerification:NO error:NULL]) return NO;
	BOOL verifiedLocked = [self lockForVerifiedOperation];
	NSRecursiveLock *verifiedOperationLock = verifiedLocked ? self.verifiedOperationLock : nil;
	@try {
		if (incomplete != NULL) *incomplete = NO;
		if (handled != NULL) *handled = NO;
		if (self.storageError != nil) return NO;
		if (![self canReadVerifiedLockedWithError:NULL]) return NO;
		NSUInteger rows = [self numberOfRows];
		if (rows == 0) {
			if (handled != NULL) *handled = YES;
			return NO;
		}
		NSMutableArray <MADDataColumn *> *checkedColumns = [NSMutableArray array];
		NSMutableArray <NSString *> *checkedKeys = [NSMutableArray array];
		for (NSString *physicalKey in self.columnKeys) {
			MADDataColumn *column = self.columns[physicalKey];
			if (column == nil) continue;
			switch (column.type) {
				case MADDataTypeFloat:
				case MADDataTypeDouble:
				case MADDataTypeNumber:
				case MADDataTypeDecimal:
					break;
				default:
					continue;
			}
			[checkedKeys addObject: physicalKey];
			[checkedColumns addObject: column];
		}
		if (checkedKeys.count == 0) {
			if (handled != NULL) *handled = YES;
			return NO;
		}
		MADDatabaseSqlite3 *database = self.databaseForSelects;
		sqlite3 *handle = database != nil ? (sqlite3 *)database->_database : NULL;
		if (handle == NULL) return NO;

		NSMutableString *sql = [[NSMutableString alloc] initWithString: @"SELECT "];
		for (NSUInteger index = 0; index < checkedKeys.count; index++) {
			if (index > 0) [sql appendString: @", "];
			NSString *escaped = [checkedKeys[index] stringByReplacingOccurrencesOfString: @"\""
																			  withString: @"\"\""];
			[sql appendFormat: @"\"%@\"", escaped];
		}
		NSString *tableName = [[self tableName] stringByReplacingOccurrencesOfString: @"\""
																		  withString: @"\"\""];
		[sql appendFormat: @" FROM \"%@\";", tableName];
		sqlite3_stmt *statement = NULL;
		if (sqlite3_prepare_v2(handle, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (statement != NULL) sqlite3_finalize(statement);
			return NO;
		}
		if (handled != NULL) *handled = YES;
		BOOL found = NO;
		NSUInteger seen = 0;
		int stepResult = SQLITE_ROW;
		while (!found && (stepResult = sqlite3_step(statement)) == SQLITE_ROW) {
			seen++;
			for (NSUInteger index = 0; index < checkedKeys.count; index++) {
				int storage = sqlite3_column_type(statement, (int)index);
				NSString *shown = nil;
				if (storage == SQLITE_FLOAT) {
					double number = sqlite3_column_double(statement, (int)index);
					if (isfinite(number)) continue;
					shown = [[NSNumber numberWithDouble: number] stringValue];
				} else if (storage == SQLITE_TEXT) {
					const unsigned char *bytes = sqlite3_column_text(statement, (int)index);
					int length = sqlite3_column_bytes(statement, (int)index);
					if (!MADDataTableFastBytesAreNonFinite(bytes, length)) continue;
					shown = bytes != NULL
						? [[NSString alloc] initWithBytes: bytes length: (NSUInteger)length encoding: NSUTF8StringEncoding]
						: @"";
				} else {
					continue;
				}
				found = YES;
				if (detail != NULL) {
					MADDataColumn *column = checkedColumns[index];
					*detail = [NSString stringWithFormat: @"the %@ column '%@' returned '%@'",
							   column.identifier ?: @"numeric",
							   column.caption ?: column.identifier ?: @"",
							   shown ?: @""];
				}
				break;
			}
		}
		int finalizeResult = sqlite3_finalize(statement);
		if (!found && (stepResult != SQLITE_DONE || finalizeResult != SQLITE_OK || seen != rows)) {
			if (incomplete != NULL) *incomplete = YES;
		}
		return found;
	} @finally {
		MADVerifiedUnlockOperationLock(verifiedOperationLock);
	}
}

@end
