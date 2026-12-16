//
//  MADDatabasePostgres.m
//  MADPostgres
//
//  Created by Michael Thomason on 10/28/26.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDatabasePostgres.h"
#import "MADDatabaseConnectionPostgres.h"
#import "MADPostgresConnection.h"
#import "MADDataTypePostgres.h"

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <MADFoundation/MADCredential.h>

#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSThread.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSCalendar.h>
#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

#import <MADPostgres/libpq-fe.h>
#import <MADPostgres/pg_type_d.h>

#import <stdlib.h>
#import <string.h>
#import <limits.h>

/// Polls a cancellation check on its own thread while a query is in flight and
/// dispatches one server-side cancel request through a private PGcancelConn.
/// The monitor exists only for one statement: the caller stops and joins it
/// before the statement returns, so a cancel cannot outlive its query and
/// reach the next one on a reused connection.
@interface MADDatabasePostgresCancelMonitor : NSObject {
	NSCondition *_condition;
	PGcancelConn *_cancelConnection;
	BOOL (^_check)(void);
	BOOL _stop;
	BOOL _finished;
	BOOL _cancelRequested;
	BOOL _cancelSucceeded;
	BOOL _forceCancel;
}
- (instancetype)initWithConnection:(PGconn *)connection check:(BOOL (^)(void))check;
- (void)start;
- (void)stop;
- (void)requestCancel;
- (BOOL)cancelRequested;
@end

@implementation MADDatabasePostgresCancelMonitor

- (instancetype)initWithConnection:(PGconn *)connection check:(BOOL (^)(void))check {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
		_check = [check copy];
		if (connection != NULL) {
			_cancelConnection = PQcancelCreate(connection);
		}
	}
	return self;
}

- (void)dealloc {
	[self stop];
	if (_cancelConnection != NULL) {
		PQcancelFinish(_cancelConnection);
		_cancelConnection = NULL;
	}
}

- (void)start {
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: self withObject: nil];
}

- (void)run:(id)__unused unused {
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
			BOOL force = _forceCancel;
			BOOL alreadyRequested = _cancelRequested;
			[_condition unlock];
			if (stop) continue;
			if (alreadyRequested) continue;
			if (!force) {
				BOOL (^check)(void) = _check;
				if (check == nil || !check()) continue;
			}
			[_condition lock];
			if (_stop) {
				[_condition unlock];
				continue;
			}
			if (_cancelRequested) {
				[_condition unlock];
				continue;
			}
			_cancelRequested = YES;
			[_condition unlock];
			if (_cancelConnection != NULL) {
				BOOL ok = NO;
				if (PQcancelStart(_cancelConnection) != 0) {
					NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
					for (;;) {
						PostgresPollingStatusType pollStatus = PQcancelPoll(_cancelConnection);
						if (pollStatus == PGRES_POLLING_OK) {
							ok = YES;
							break;
						}
						if (pollStatus == PGRES_POLLING_FAILED ||
							[deadline timeIntervalSinceNow] <= 0) {
							break;
						}
						[NSThread sleepForTimeInterval:0.005];
					}
				}
				[_condition lock];
				_cancelSucceeded = ok;
				[_condition unlock];
			}
		}
	}
}

- (void)stop {
	[_condition lock];
	_stop = YES;
	[_condition broadcast];
	while (!_finished) {
		[_condition waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	[_condition unlock];
}

- (void)requestCancel {
	[_condition lock];
	_forceCancel = YES;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)cancelRequested {
	[_condition lock];
	BOOL requested = _cancelRequested;
	[_condition unlock];
	return requested;
}

@end

static NSError *MADPostgresQueryCancelledError(NSString *message) {
	NSString *description = message.length > 0
		? message
		: NSLocalizedString(@"canceling statement due to user request", @"PostgreSQL query cancellation message.");
	return [NSError errorWithDomain:@"MADDatabasePostgres"
							   code:4534
						   userInfo:@{
		NSLocalizedDescriptionKey : description,
		NSLocalizedFailureReasonErrorKey : description,
		@"PostgresSQLStateKey" : @"57014",
	}];
}

/// Consume every result left on the connection until libpq reports completion.
/// A normal error response is followed by ReadyForQuery and a NULL result, so
/// the loop ends after the next PQgetResult.  COPY states cannot be dropped by
/// reading results alone, so they are terminated explicitly; if the protocol
/// cannot be brought back to idle the caller disconnects the session.
static BOOL MADPostgresDrainPendingResults(PGconn *connection) {
	if (connection == NULL) return NO;
	BOOL clean = YES;
	NSUInteger copyCleanupAttempts = 0;
	for (;;) {
		PGresult *result = PQgetResult(connection);
		if (result == NULL) break;
		ExecStatusType status = PQresultStatus(result);
		if (status == PGRES_COPY_IN || status == PGRES_COPY_OUT || status == PGRES_COPY_BOTH) {
			copyCleanupAttempts++;
			if (copyCleanupAttempts > 4) {
				PQclear(result);
				clean = NO;
				break;
			}
			if (status == PGRES_COPY_IN || status == PGRES_COPY_BOTH) {
				if (PQputCopyEnd(connection, "COPY terminated by PostgreSQL result cleanup") < 0) {
					clean = NO;
					if (status == PGRES_COPY_BOTH) {
						PQclear(result);
						break;
					}
				}
			}
			if (status == PGRES_COPY_OUT || status == PGRES_COPY_BOTH) {
				char *buffer = NULL;
				int length = 0;
				do {
					length = PQgetCopyData(connection, &buffer, 0);
					if (length > 0) {
						PQfreemem(buffer);
						buffer = NULL;
					}
				} while (length > 0);
				if (length == -2) clean = NO;
			}
		}
		PQclear(result);
	}
	if (PQstatus(connection) != CONNECTION_OK) clean = NO;
	return clean;
}

/// Writes one streamed PGresult at a time into the caller's table.  In
/// single-row mode each result carries at most one row and the complete row
/// description, so only the current PGresult is alive between rows.
@interface MADPostgresResultConsumer : NSObject {
	MADDatabasePostgres *_database;
	id <MADDataTableWriting> _dataTable;
	NSArray *_fieldKeys;
	NSMutableArray<NSString *> *_columnNames;
	NSMutableArray<NSNumber *> *_columnTypes;
	BOOL _columnsConfigured;
	BOOL _resultSetComplete;
	BOOL _bulkInsertActive;
	NSUInteger _rowCounter;
}
- (instancetype)initWithDatabase:(MADDatabasePostgres *)database
					   dataTable:(id <MADDataTableWriting>)dataTable
					   fieldKeys:(NSArray *)fieldKeys;
- (BOOL)consumeResult:(PGresult *)res
	cancellationCheck:(BOOL (^)(void))cancellationCheck
			cancelled:(BOOL *)outCancelled
				error:(NSError * __autoreleasing *)outError;
- (void)finish;
@end

@implementation MADPostgresResultConsumer

- (instancetype)initWithDatabase:(MADDatabasePostgres *)database
					   dataTable:(id <MADDataTableWriting>)dataTable
					   fieldKeys:(NSArray *)fieldKeys {
	if (self = [super init]) {
		_database = database;
		_dataTable = dataTable;
		_fieldKeys = fieldKeys;
		_resultSetComplete = YES;
	}
	return self;
}

- (void)endBulkInsertIfActive {
	if (_bulkInsertActive) {
		if ([_dataTable respondsToSelector:@selector(endBulkInsert)]) {
			[_dataTable endBulkInsert];
		}
		_bulkInsertActive = NO;
	}
}

- (void)prepareForNewResultSet {
	[self endBulkInsertIfActive];
	[_dataTable removeAllObjects];
	_columnNames = nil;
	_columnTypes = nil;
	_columnsConfigured = NO;
	_resultSetComplete = NO;
	_rowCounter = 0;
}

- (void)configureColumnsFromResult:(PGresult *)res {
	int numFields = PQnfields(res);
	_columnNames = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)(numFields > 0 ? numFields : 0)];
	_columnTypes = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)(numFields > 0 ? numFields : 0)];

	for (int col = 0; col < numFields; col++) {
		NSString *fieldName = nil;
		if (_fieldKeys != nil && (NSUInteger)col < _fieldKeys.count) {
			fieldName = _fieldKeys[(NSUInteger)col];
		} else {
			const char *cColName = PQfname(res, col);
			fieldName = (cColName != NULL)
				? [[NSString alloc] initWithUTF8String:cColName]
				: [[NSString alloc] initWithFormat:@"col_%d", col];
		}
		if (fieldName == nil) {
			fieldName = [[NSString alloc] initWithFormat:@"col_%d", col];
		}

		Oid colOid = PQftype(res, col);
		MADDataType colDataType = [MADDataTypePostgres madDataTypeFromPostgresOID:colOid];
		int colSize = PQfsize(res, col);
		int colMod = PQfmod(res, col);
		int numericScale = 0;
		if (colMod > 4 && (colDataType == MADDataTypeDecimal || colDataType == MADDataTypeNumber)) {
			int parsedScale = (colMod - 4) & 0xffff;
			if (parsedScale >= 0 && parsedScale <= 38) {
				numericScale = parsedScale;
			}
		}

		MADDataColumn *dataColumn = [[MADDataColumn alloc] initWithIdentifier:fieldName];
		dataColumn.fieldName = fieldName;
		dataColumn.type = colDataType;
		dataColumn.nativeType = (int16_t)colDataType;
		dataColumn.dataLength = colSize > 0 ? colSize : (colMod > 4 ? colMod - 4 : 0);
		dataColumn.dataPercision = numericScale;
		[_dataTable addColumn:dataColumn];

		[_columnNames addObject:fieldName];
		[_columnTypes addObject:@(colDataType)];
	}

	if ([_dataTable respondsToSelector:@selector(beginBulkInsert)]) {
		[_dataTable beginBulkInsert];
		_bulkInsertActive = YES;
	}
	_columnsConfigured = YES;
}

- (BOOL)appendRow:(int)row
	   fromResult:(PGresult *)res
			error:(NSError * __autoreleasing *)outError {
	[_database readRow:_rowCounter];
	NSError *rowValueError = nil;
	int numFields = (int)_columnNames.count;
	@autoreleasepool {
		NSMutableDictionary<NSString *, id> *rowDict =
			[[NSMutableDictionary alloc] initWithCapacity:(NSUInteger)numFields];
		for (int col = 0; col < numFields; col++) {
			NSString *key = _columnNames[(NSUInteger)col];
			MADDataType colType = (MADDataType)_columnTypes[(NSUInteger)col].shortValue;
			BOOL isNull = PQgetisnull(res, row, col) != 0;
			const char *cVal = isNull ? NULL : PQgetvalue(res, row, col);
			if (!isNull && cVal != NULL &&
				(colType == MADDataTypeDecimal || colType == MADDataTypeNumber)) {
				NSString *source = [[NSString alloc] initWithUTF8String:cVal];
				if (source != nil && !MADDecimalStringIsNonFinite(source) &&
					MADDecimalCanonicalString(source) == nil) {
					NSString *description = [NSString stringWithFormat:
						@"The numeric value for column '%@' is outside the supported exact decimal range.", key];
					rowValueError = [NSError errorWithDomain:NSStringFromClass([_database class])
													   code:4534
												   userInfo:@{
						NSLocalizedDescriptionKey : description,
						NSLocalizedFailureReasonErrorKey : description,
					}];
					break;
				}
			}
			if (!isNull && cVal != NULL &&
				(colType == MADDataTypeFloat || colType == MADDataTypeDouble)) {
				NSString *source = [[NSString alloc] initWithUTF8String:cVal];
				if (source != nil && MADDecimalStringIsNonFinite(source)) {
					// A Float column binds through double, which cannot carry NaN or
					// infinity without some layer turning it into NULL or zero.  Refuse
					// the value explicitly rather than materializing a wrong number.
					NSString *description = [NSString stringWithFormat:
						@"The floating-point value for column '%@' is not a finite number.", key];
					rowValueError = [NSError errorWithDomain:NSStringFromClass([_database class])
													   code:4534
												   userInfo:@{
						NSLocalizedDescriptionKey : description,
						NSLocalizedFailureReasonErrorKey : description,
					}];
					break;
				}
			}
			id obj = [MADDatabasePostgres objectValueForCString:cVal
														 isNull:isNull
													   dataType:colType];
			rowDict[key] = obj ?: [NSNull null];
		}
		if (rowValueError == nil) {
			if ([_dataTable respondsToSelector:@selector(addRowWithDataForFieldKeys:error:)]) {
				NSError *rowError = nil;
				if (![_dataTable addRowWithDataForFieldKeys:rowDict error:&rowError]) {
					rowValueError = rowError ?: [NSError errorWithDomain:NSStringFromClass([_database class])
																	 code:4534
																 userInfo:@{
						NSLocalizedDescriptionKey : NSLocalizedString(@"PostgreSQL row fetch failed.", @"Error when storing a fetched PostgreSQL result row fails.") }];
				}
			} else {
				[_dataTable addRowWithDataForFieldKeys:rowDict];
			}
		}
	}
	if (rowValueError != nil) {
		if (outError != NULL) {
			*outError = rowValueError;
		}
		return NO;
	}
	_rowCounter++;
	return YES;
}

- (BOOL)consumeResult:(PGresult *)res
	cancellationCheck:(BOOL (^)(void))cancellationCheck
			cancelled:(BOOL *)outCancelled
				error:(NSError * __autoreleasing *)outError {
	if (outCancelled != NULL) *outCancelled = NO;
	ExecStatusType status = PQresultStatus(res);
	if (status == PGRES_COMMAND_OK) {
		[self prepareForNewResultSet];
		_resultSetComplete = YES;
		return YES;
	}
#if defined(LIBPQ_HAS_CHUNK_MODE)
	BOOL isRowResult = status == PGRES_TUPLES_OK ||
		status == PGRES_SINGLE_TUPLE ||
		status == PGRES_TUPLES_CHUNK;
#else
	BOOL isRowResult = status == PGRES_TUPLES_OK ||
		status == PGRES_SINGLE_TUPLE;
#endif
	if (!isRowResult) {
		if (outError != NULL) {
			NSString *description = @"PostgreSQL query execution failed.";
			*outError = [NSError errorWithDomain:NSStringFromClass([_database class])
											code:4534
										userInfo:@{
				NSLocalizedDescriptionKey : description,
				NSLocalizedFailureReasonErrorKey : description,
			}];
		}
		return NO;
	}

	if (_resultSetComplete) {
		// A simple-protocol string can contain multiple statements.  Like
		// PQexec's last-result-wins behavior, a new result set replaces the
		// previous one in the destination table.
		[self prepareForNewResultSet];
	}
	if (!_columnsConfigured) {
		[self configureColumnsFromResult:res];
	} else if ((NSUInteger)PQnfields(res) != _columnNames.count) {
		if (outError != NULL) {
			NSString *description = @"PostgreSQL query execution failed.";
			*outError = [NSError errorWithDomain:NSStringFromClass([_database class])
											code:4534
										userInfo:@{
				NSLocalizedDescriptionKey : description,
				NSLocalizedFailureReasonErrorKey : description,
			}];
		}
		return NO;
	}

	int numRows = PQntuples(res);
	for (int row = 0; row < numRows; row++) {
		if (cancellationCheck != nil && cancellationCheck()) {
			if (outCancelled != NULL) *outCancelled = YES;
			return NO;
		}
		if (![self appendRow:row fromResult:res error:outError]) {
			return NO;
		}
	}
	if (status == PGRES_TUPLES_OK) {
		_resultSetComplete = YES;
	}
	return YES;
}

- (void)finish {
	[self endBulkInsertIfActive];
}

@end

@interface MADDatabasePostgres ()

@property (nonatomic, strong) MADDatabaseConnection <MADConnectionsPropertiesProtocol> *databaseConnection;
@property (nonatomic, strong, nullable) MADPostgresConnection *liveConnection;

@end

static NSString *MADQuotePostgresComponent(NSString *component) {
	NSString *escaped = [component stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
	return [[NSString alloc] initWithFormat:@"\"%@\"", escaped];
}

static void MADSplitPostgresTableName(NSString *tableName,
									  NSString * __autoreleasing *outSchema,
									  NSString * __autoreleasing *outBareTable) {
	NSRange dotRange = [tableName rangeOfString:@"."];
	if (dotRange.location != NSNotFound && dotRange.location > 0 && dotRange.location + 1 < tableName.length) {
		*outSchema = [tableName substringToIndex:dotRange.location];
		*outBareTable = [tableName substringFromIndex:dotRange.location + 1];
	} else {
		*outSchema = @"public";
		*outBareTable = tableName ?: @"";
	}
}

static int MADHexNibble(char c) {
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}

@implementation MADDatabasePostgres {
	BOOL (^_queryCancellationCheck)(void);
}

@dynamic databaseConnection;

#pragma mark - Driver identity and SQL quoting

+ (NSString *)imageIconName { return @"UIImageExportTypePostgres"; }
+ (NSString *)driverName { return @"PostgreSQL"; }

+ (NSString *)identifierQuoteCharacters { return @"\"\""; }

+ (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName {
	if (fieldOrTableName == nil || fieldOrTableName.length == 0) {
		return @"";
	}
	if ([fieldOrTableName rangeOfString:@"."].location == NSNotFound) {
		return MADQuotePostgresComponent(fieldOrTableName);
	}
	NSArray<NSString *> *parts = [fieldOrTableName componentsSeparatedByString:@"."];
	NSMutableArray<NSString *> *quotedParts = [[NSMutableArray alloc] initWithCapacity:parts.count];
	for (NSString *part in parts) {
		if (part.length > 0) {
			[quotedParts addObject:MADQuotePostgresComponent(part)];
		}
	}
	return [quotedParts componentsJoinedByString:@"."];
}

- (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName {
	return [MADDatabasePostgres newSafeIdentifier:fieldOrTableName];
}

+ (MADSafeQueryField *)newSafeFieldIdentifier:(NSString *)fieldName {
	if (fieldName.length == 0) return @"";
	return MADQuotePostgresComponent(fieldName);
}

- (MADSafeQueryField *)newSafeFieldIdentifier:(NSString *)fieldName {
	return [MADDatabasePostgres newSafeFieldIdentifier: fieldName];
}

+ (MADSafeQueryField *)newSafeQueryField:(NSString *)fieldName andTable:(NSString *)tableName {
	NSString *safeTable = [self newSafeIdentifier:tableName];
	// The field is one component; a dot inside it is part of its name, not a
	// schema separator.
	NSString *safeField = [self newSafeFieldIdentifier:fieldName];
	if (safeTable.length == 0) return safeField;
	return [[NSString alloc] initWithFormat:@"%@.%@", safeTable, safeField];
}

- (NSString *)queryKey:(NSString *)fieldName table:(NSString *)tableName {
	return [MADDatabasePostgres newSafeQueryField:fieldName andTable:tableName];
}

- (NSString *)fieldAliasForField:(NSString *)field withSafeTableName:(NSString *)safeTableName {
	return [[safeTableName stringByAppendingString:@"."] stringByAppendingString:[self newSafeIdentifier:field]];
}

- (NSString *)newSafeLiteral:(NSString *)value {
	return [self newSafeLiteral: value onConnection: nil];
}

- (NSString *)newSafeLiteral:(NSString *)value onConnection:(id)session {
	if (value == nil) return @"NULL";
	MADPostgresConnection *connection = [session isKindOfClass: [MADPostgresConnection class]]
		? (MADPostgresConnection *)session : self.liveConnection;
	if (connection != nil && connection.isConnected) {
		NSString *escaped = [connection escapeLiteral:value];
		if (escaped != nil) {
			return escaped;
		}
		os_log_error(GetPostgresLog(), "MADDatabasePostgres: session failed to escape literal; falling back to ANSI quoting.");
	}
	return [super newSafeLiteral:value];
}

- (NSString *)sqlParameterPlaceholderForIndex:(NSUInteger)index {
	return [NSString stringWithFormat: @"$%lu", (unsigned long)index];
}

// MADQL refuses offset-aware TIMESTAMPTZ comparisons in this build.  For
// projection and IS NULL, the verified literal path preserves the caller's
// offset text exactly; a typed timestamptz parameter would be rendered in the
// server session zone.  Keep the literal path for that kind.
- (BOOL)canExecuteSQLWithBoundParameters:(NSString *)__unused sql
							  parameters:(NSArray<MADDatabaseParameter *> *)parameters {
	for (MADDatabaseParameter *parameter in parameters) {
		if (parameter.kind == MADDatabaseParameterKindTimestamptz) return NO;
	}
	return YES;
}

+ (NSError *)errorCouldNotGetCredientals {
	return [NSError errorWithDomain:NSStringFromClass([self class])
							   code:43421
						   userInfo:@{
		NSLocalizedDescriptionKey : NSLocalizedString(@"Notice", @"Notice"),
		NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Could not get credentials.", @"Could not get credentials.")
	}];
}

- (NSString *)domain {
	return NSStringFromClass([self class]);
}

- (NSString *)identifier {
	return self.databaseConnection.identifier;
}

- (void)setQueryCancellationCheck:(nullable BOOL (^)(void))check {
	_queryCancellationCheck = [check copy];
}

#pragma mark - Cell parsing

static NSString *MADPostgresCanonicalTemporalString(const char *cStr) {
	if (cStr == NULL) return nil;
	NSString *text = [[NSString alloc] initWithUTF8String: cStr];
	if (text == nil) return nil;
	text = [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (text.length == 0) return text;
	// PostgreSQL prints a space between date and time.  Keep the fraction and
	// the offset it supplies; never convert a zone-bearing value to local time.
	NSRange space = [text rangeOfString: @" "];
	if (space.location != NSNotFound) {
		text = [text stringByReplacingCharactersInRange: space withString: @"T"];
	}
	// Normalize a two-digit offset to the ISO 8601 form, preserving a seconds
	// component when the server supplied one.
	NSRange t = [text rangeOfString: @"T"];
	BOOL hasClock = t.location != NSNotFound || [text rangeOfString: @":"].location != NSNotFound;
	if (hasClock) {
		NSUInteger start = t.location != NSNotFound ? t.location + 1 : 0;
		NSRange plus = [text rangeOfString: @"+" options: 0 range: NSMakeRange(start, text.length - start)];
		NSRange minus = [text rangeOfString: @"-" options: 0 range: NSMakeRange(start, text.length - start)];
		NSRange sign = plus.location != NSNotFound ? plus : minus;
		if (sign.location != NSNotFound) {
			NSString *suffix = [text substringFromIndex: sign.location];
			NSString *clock = [text substringToIndex: sign.location];
			if (suffix.length == 3) suffix = [suffix stringByAppendingString: @":00"];
			else if (suffix.length == 5 && [suffix rangeOfString: @":"].location == NSNotFound) {
				suffix = [NSString stringWithFormat: @"%@:%@", [suffix substringToIndex: 3], [suffix substringFromIndex: 3]];
			}
			text = [clock stringByAppendingString: suffix];
		}
	}
	return text;
}

+ (id)objectValueForCString:(const char *)cStr
					 isNull:(BOOL)isNull
				   dataType:(MADDataType)dataType {
	if (isNull || cStr == NULL) {
		return [NSNull null];
	}

	switch (dataType) {
		case MADDataTypeBit: {
			if (cStr[0] == 't' || cStr[0] == 'T' || cStr[0] == '1') {
				return @YES;
			}
			return @NO;
		}

		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24: {
			long long val = strtoll(cStr, NULL, 10);
			return [[NSNumber alloc] initWithLongLong:val];
		}

		case MADDataTypeFloat:
		case MADDataTypeDouble: {
			NSString *str = [[NSString alloc] initWithUTF8String:cStr];
			if (str == nil) return [NSNull null];
			if (MADDecimalStringIsNonFinite(str)) {
				// Keep the server's token so a direct caller can refuse it rather
				// than having the character filter turn NaN/Infinity into zero.
				return str;
			}
			// PostgreSQL money values format with a currency symbol and thousands
			// separators (e.g. "$1,234.50"); strip those before strtod.
			NSMutableString *clean = [[NSMutableString alloc] initWithCapacity:str.length];
			for (NSUInteger i = 0; i < str.length; i++) {
				unichar ch = [str characterAtIndex:i];
				if ((ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '+' || ch == 'e' || ch == 'E') {
					[clean appendFormat:@"%C", ch];
				}
			}
			return [[NSNumber alloc] initWithDouble:clean.doubleValue];
		}

		case MADDataTypeDecimal:
		case MADDataTypeNumber: {
			if (strcasecmp(cStr, "NaN") == 0 || strcasecmp(cStr, "Infinity") == 0 || strcasecmp(cStr, "-Infinity") == 0) {
				// Keep the server's token so the result layer can refuse it as
				// unrepresentable instead of silently turning it into NULL.
				return [[NSString alloc] initWithUTF8String:cStr] ?: [NSNull null];
			}
			NSString *str = [[NSString alloc] initWithUTF8String:cStr];
			if (str == nil) return [NSNull null];
			if (str.length == 0) return @"";
			NSDecimalNumber *decimal = MADDecimalNumberFromString(str);
			if (decimal == nil) {
				// Malformed or out-of-range finite decimal text: preserve the token
				// rather than turning it into SQL NULL.  -runSQL: rejects it with an
				// error before reaching this helper; a direct caller sees the text
				// and can reject it too.
				return str;
			}
			return decimal;
		}

		case MADDataTypeDate:
		case MADDataTypeTime:
		case MADDataTypeDateTime:
		case MADDataTypeTimeStamp: {
			// Keep the server's own temporal precision and offset.  A timestamp
			// without a zone stays zone-naive; a zone-bearing value keeps its
			// offset rather than being silently converted to the client's zone.
			NSString *text = MADPostgresCanonicalTemporalString(cStr);
			return text ?: (id)[NSNull null];
		}

		case MADDataTypeBlob:
		case MADDataTypeImage: {
			if (cStr[0] == '\\' && (cStr[1] == 'x' || cStr[1] == 'X')) {
				const char *hex = cStr + 2;
				size_t hexLen = strlen(hex);
				size_t byteLen = hexLen / 2;
				uint8_t *bytes = (uint8_t *)malloc(byteLen > 0 ? byteLen : 1);
				if (bytes == NULL) return [NSNull null];
				for (size_t i = 0; i < byteLen; i++) {
					int hi = MADHexNibble(hex[i * 2]);
					int lo = MADHexNibble(hex[i * 2 + 1]);
					bytes[i] = (uint8_t)(((hi >= 0 ? hi : 0) << 4) | (lo >= 0 ? lo : 0));
				}
				return [[NSData alloc] initWithBytesNoCopy:bytes length:byteLen freeWhenDone:YES];
			}
			size_t unescapedLen = 0;
			unsigned char *unescaped = PQunescapeBytea((const unsigned char *)cStr, &unescapedLen);
			if (unescaped != NULL) {
				NSData *data = [[NSData alloc] initWithBytes:unescaped length:unescapedLen];
				PQfreemem(unescaped);
				return data;
			}
			return [[NSData alloc] initWithBytes:cStr length:strlen(cStr)];
		}

		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeEnum:
		case MADDataTypeSet:
		case MADDataTypeYear:
		case MADDataTypeGeometry:
		case MADDataTypeUnknown:
		case MADDataTypeNull:
		default: {
			NSString *str = [[NSString alloc] initWithUTF8String:cStr];
			if (str == nil) {
				str = [[NSString alloc] initWithCString:cStr encoding:NSISOLatin1StringEncoding];
			}
			return str ?: @"";
		}
	}
}

#pragma mark - Connection lifecycle

- (id)connectWithConnection:(MADDatabaseConnection <MADConnectionsPropertiesProtocol> *)connection
				 credentals:(MADCredential *)credentals
			connectionError:(NSError * __autoreleasing *)error {
	if (credentals == nil) {
		credentals = [self credentalsWithConnection:connection];
	}

	if (connection == nil || credentals == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:1001
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Error", @"Error"),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Missing connection or credentials.", @"Missing connection or credentials."),
			}];
		}
		return nil;
	}

	MADPostgresConnection *pgConn = [[MADPostgresConnection alloc] init];
	NSError *connError = nil;
	NSString *transportMode = nil, *transportCA = nil, *transportName = nil, *transportCASha = nil;
	if ([connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
		id <MADDatabaseTransportConfiguration> transport = (id)connection;
		transportMode = transport.transportMode;
		transportCA = transport.transportCAPath;
		transportName = transport.transportServerName;
		transportCASha = transport.transportCAContentSha256;
	}
	// When the caller authorized the bundle by content, libpq reads a private
	// copy of exactly those bytes rather than reopening the caller's path; a
	// file replaced after authorization is refused here.
	NSError *trustError = nil;
	NSString *trustPath = transportCA.length > 0
		? MADDatabaseVerifiedTrustCAPath(transportCA, transportCASha, &trustError) : nil;
	BOOL ok = NO;
	if (transportCA.length > 0 && trustPath == nil) {
		connError = trustError ?: [NSError errorWithDomain: [self domain]
													  code: 1002
												  userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The TLS certificate authority bundle could not be verified for the connection.",
														@"PostgreSQL connect failure when the authorized CA bundle cannot be staged."),
		}];
	} else {
		ok = [pgConn connectWithHost:[connection server]
								port:(int32_t)connection.port
								user:credentals.username
							password:credentals.password
							database:connection.database
							 sslMode:transportMode
						  sslRootCert:trustPath
						  serverName:transportName
							   error:&connError];
		MADDatabaseRemoveVerifiedTrustCA(trustPath);
	}
	self.liveConnection = ok ? pgConn : nil;
	if (!ok) {
		if (error != NULL) {
			*error = [connError copy];
		}
		if (connError != nil) {
			[self.errors insertObject:connError atIndex:0];
		}
		return nil;
	}
	return pgConn;
}

- (void)closeConnection:(id)process {
	if (process == self.liveConnection) {
		self.liveConnection = nil;
	}
	if ([process isKindOfClass:[MADPostgresConnection class]]) {
		[(MADPostgresConnection *)process disconnect];
	}
}

#pragma mark - Schema discovery

- (void)getTables:(void (^)(BOOL success, NSError *error, NSArray <MADDatabaseTable *> *tables))completion {
	id connectionSettings = self.databaseConnection;
	NSError * __autoreleasing connectionError = nil;
	MADPostgresConnection *conn = [self connectWithConnection:connectionSettings
												   credentals:nil
											  connectionError:&connectionError];
	if (conn != nil && connectionError == nil) {
		NSError *fetchError = nil;
		NSArray<MADDatabaseTable *> *tables = [self getTablesFromConnection:conn error:&fetchError];
		[self closeConnection:conn];
		if (completion) {
			completion(fetchError == nil, fetchError, tables);
		}
	} else {
		if (completion) {
			completion(NO, connectionError, nil);
		}
	}
}

- (void)getTablesFromConnection:(id)dbconn
					 completion:(void (^)(BOOL, NSError *, NSArray *))completion {
	NSError *error = nil;
	NSArray<MADDatabaseTable *> *tables = [self getTablesFromConnection:dbconn error:&error];
	if (completion) {
		completion(error == nil, error, tables);
	}
}

- (NSArray <MADDatabaseTable *> *)getTablesFromConnection:(id)dbconn
													error:(NSError * __autoreleasing *)outError {
	if (![dbconn isKindOfClass:[MADPostgresConnection class]] || ![(MADPostgresConnection *)dbconn isConnected]) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:[self domain]
											code:3492
										userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Connection is empty.", @"Error when a PostgreSQL operation has no connection."),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Connection Error", @"Failure reason for a PostgreSQL connection error.")
			}];
		}
		return @[];
	}

	MADPostgresConnection *conn = (MADPostgresConnection *)dbconn;
	const char *sql =
		"SELECT CASE WHEN table_schema = 'public' THEN table_name "
		"            ELSE table_schema || '.' || table_name END AS qualified_name "
		"FROM information_schema.tables "
		"WHERE table_schema NOT IN ('pg_catalog', 'information_schema') "
		"  AND table_schema NOT LIKE 'pg_toast%' "
		"  AND table_type IN ('BASE TABLE', 'VIEW') "
		"ORDER BY CASE WHEN table_schema = 'public' THEN 0 ELSE 1 END, table_schema, table_name;";

	PGresult *res = PQexec(conn.pgConn, sql);
	ExecStatusType status = res != NULL ? PQresultStatus(res) : PGRES_FATAL_ERROR;
	if (status != PGRES_TUPLES_OK) {
		const char *errText = res != NULL ? PQresultErrorMessage(res) : PQerrorMessage(conn.pgConn);
		NSString *msg = (errText != NULL && errText[0] != '\0')
			? [[NSString alloc] initWithUTF8String:errText]
			: @"Failed to query tables.";
		if (res != NULL) PQclear(res);
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:[self domain]
											code:934
										userInfo:@{
				NSLocalizedDescriptionKey : msg ?: @"Failed to query tables."
			}];
		}
		return @[];
	}

	int rowCount = PQntuples(res);
	NSMutableArray<MADDatabaseTable *> *results = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)rowCount];
	for (int row = 0; row < rowCount; row++) {
		if (!PQgetisnull(res, row, 0)) {
			const char *cName = PQgetvalue(res, row, 0);
			if (cName != NULL) {
				NSString *tableName = [[NSString alloc] initWithUTF8String:cName];
				if (tableName.length > 0) {
					MADDatabaseTable *table = [[MADDatabaseTable alloc] initWithTableName:tableName];
					[results addObject:table];
				}
			}
		}
	}
	PQclear(res);
	return results;
}

- (void)enumerateTablesFromConnection:(id)dbconn
						   usingBlock:(void (^)(MADDatabaseTable *obj, NSUInteger index, BOOL *stop))block
						   completion:(void (^)(BOOL, NSError *, NSArray *))completion {
	NSError *error = nil;
	NSArray<MADDatabaseTable *> *tables = [self getTablesFromConnection:dbconn error:&error];
	NSMutableArray<MADDatabaseTable *> *visited = nil;
	if (error == nil) {
		visited = [[NSMutableArray alloc] initWithCapacity:tables.count];
		BOOL stop = NO;
		NSUInteger idx = 0;
		for (MADDatabaseTable *table in tables) {
			[visited addObject:table];
			if (block != nil) {
				block(table, idx, &stop);
			}
			if (stop) break;
			idx++;
		}
	}
	if (completion) {
		completion(error == nil, error, visited);
	}
}

- (NSArray<MADDatabaseField *> *)fieldsForTable:(NSString *)tableName
									 connection:(id)dbconn
										  error:(NSError * __autoreleasing *)error {
	if (tableName.length == 0 ||
		![dbconn isKindOfClass:[MADPostgresConnection class]] ||
		![(MADPostgresConnection *)dbconn isConnected]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:3492
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Connection is empty.", @"Error when a PostgreSQL operation has no connection."),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Connection Error", @"Failure reason for a PostgreSQL connection error.")
			}];
		}
		return @[];
	}

	MADPostgresConnection *conn = (MADPostgresConnection *)dbconn;
	NSString *schemaName = nil;
	NSString *bareTable = nil;
	MADSplitPostgresTableName(tableName, &schemaName, &bareTable);

	const char *sql =
		"SELECT a.attname AS column_name, "
		"       a.atttypid::int AS type_oid, "
		"       COALESCE(c.character_maximum_length, c.numeric_precision, a.attlen, 0) AS width, "
		"       COALESCE(c.numeric_scale, 0) AS scale, "
		"       EXISTS ("
		"           SELECT 1 FROM pg_index i "
		"           WHERE i.indrelid = a.attrelid "
		"             AND i.indisprimary "
		"             AND a.attnum = ANY(i.indkey)"
		"       ) AS is_primary "
		"FROM pg_attribute a "
		"JOIN pg_class cls ON cls.oid = a.attrelid "
		"JOIN pg_namespace ns ON ns.oid = cls.relnamespace "
		"LEFT JOIN information_schema.columns c "
		"       ON c.table_schema = ns.nspname "
		"      AND c.table_name = cls.relname "
		"      AND c.column_name = a.attname "
		"WHERE ns.nspname = $1 "
		"  AND cls.relname = $2 "
		"  AND a.attnum > 0 "
		"  AND NOT a.attisdropped "
		"ORDER BY a.attnum;";

	const char *paramValues[2] = {
		schemaName.UTF8String,
		bareTable.UTF8String
	};

	PGresult *res = PQexecParams(conn.pgConn, sql, 2, NULL, paramValues, NULL, NULL, 0);
	ExecStatusType status = res != NULL ? PQresultStatus(res) : PGRES_FATAL_ERROR;
	if (status != PGRES_TUPLES_OK) {
		const char *errText = res != NULL ? PQresultErrorMessage(res) : PQerrorMessage(conn.pgConn);
		NSString *msg = (errText != NULL && errText[0] != '\0')
			? [[NSString alloc] initWithUTF8String:errText]
			: @"Failed to query table fields.";
		if (res != NULL) PQclear(res);
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:3456
									 userInfo:@{
				NSLocalizedDescriptionKey : msg ?: @"Failed to query table fields."
			}];
		}
		return @[];
	}

	int rowCount = PQntuples(res);
	NSMutableArray<MADDatabaseField *> *fields = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)rowCount];
	for (int row = 0; row < rowCount; row++) {
		const char *cName = PQgetvalue(res, row, 0);
		if (cName == NULL) continue;
		NSString *colName = [[NSString alloc] initWithUTF8String:cName];
		if (colName.length == 0) continue;

		unsigned int typeOid = (unsigned int)strtoul(PQgetvalue(res, row, 1) ?: "0", NULL, 10);
		long long width = strtoll(PQgetvalue(res, row, 2) ?: "0", NULL, 10);
		int scale = (int)strtol(PQgetvalue(res, row, 3) ?: "0", NULL, 10);
		const char *pkStr = PQgetvalue(res, row, 4);
		BOOL isPrimary = (pkStr != NULL && (pkStr[0] == 't' || pkStr[0] == 'T' || pkStr[0] == '1'));

		MADDatabaseField *field = [[MADDatabaseField alloc] initWithName:colName];
		MADDataType mappedType = [MADDataTypePostgres madDataTypeFromPostgresOID:typeOid];
		field.fieldType = mappedType;
		field.fieldTypeNative = (int16_t)mappedType;
		field.width = (int64_t)(width > 0 ? width : 0);
		field.decimals = (int16_t)(scale > 0 ? scale : 0);
		field.primaryKey = isPrimary;
		[fields addObject:field];
	}
	PQclear(res);
	return fields;
}

#pragma mark - Query execution

- (BOOL)executeSQL:(NSString *)sql
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
		 withError:(NSError * __autoreleasing *)error {
	BOOL ok = [self runSQL:sql
				 fieldKeys:fieldKeys
			  onConnection:dbconn
		   intoResultTable:dataTable
				 withError:error];
	if (dbconn == self.liveConnection) {
		self.liveConnection = nil;
	}
	return ok;
}

- (BOOL)executeSQL:(NSString *)sql
	withParameters:(NSArray<MADDatabaseParameter *> *)parameters
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
		 withError:(NSError * __autoreleasing *)error {
	BOOL ok = [self runSQL:sql
				parameters:parameters
				 fieldKeys:fieldKeys
			  onConnection:dbconn
		   intoResultTable:dataTable
				 withError:error];
	if (dbconn == self.liveConnection) {
		self.liveConnection = nil;
	}
	return ok;
}

- (BOOL)runSQL:(NSString *)sql
	 fieldKeys:(NSArray *)fieldKeys
  onConnection:(id)dbconn
intoResultTable:(id <MADDataTableWriting>)dataTable
	 withError:(NSError * __autoreleasing *)error {
	return [self runSQL:sql
			 parameters:nil
			  fieldKeys:fieldKeys
		   onConnection:dbconn
		intoResultTable:dataTable
			  withError:error];
}

- (BOOL)runSQL:(NSString *)sql
	parameters:(nullable NSArray<MADDatabaseParameter *> *)parameters
	 fieldKeys:(NSArray *)fieldKeys
  onConnection:(id)dbconn
intoResultTable:(id <MADDataTableWriting>)dataTable
	 withError:(NSError * __autoreleasing *)error {
	if (![dbconn isKindOfClass:[MADPostgresConnection class]] ||
		![(MADPostgresConnection *)dbconn isConnected] ||
		sql.length == 0 ||
		dataTable == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:3492
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Connection is empty.", @"Error when a PostgreSQL operation has no connection."),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Connection Error", @"Failure reason for a PostgreSQL connection error.")
			}];
		}
		return NO;
	}

	MADPostgresConnection *conn = (MADPostgresConnection *)dbconn;
	BOOL (^cancellationCheck)(void) = _queryCancellationCheck;
	if (cancellationCheck != nil && cancellationCheck()) {
		if (error != NULL) {
			*error = MADPostgresQueryCancelledError(nil);
		}
		return NO;
	}

	NSUInteger parameterCount = parameters != nil ? parameters.count : 0;
	Oid *parameterTypes = NULL;
	const char **parameterValues = NULL;
	NSMutableArray *encoded = nil;
	if (parameters != nil) {
		if (parameterCount > 65535) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:[self domain]
											 code:4534
										 userInfo:@{
					NSLocalizedDescriptionKey : NSLocalizedString(@"Too many parameters for a PostgreSQL statement.", @"Error when a PostgreSQL statement has too many bound parameters."),
					NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"PostgreSQL supports at most 65535 bound parameters.", @"Failure reason when a PostgreSQL statement has too many bound parameters."),
				}];
			}
			return NO;
		}
		encoded = [[NSMutableArray alloc] initWithCapacity: parameterCount];
		parameterTypes = parameterCount > 0 ? calloc(parameterCount, sizeof(Oid)) : NULL;
		parameterValues = parameterCount > 0 ? calloc(parameterCount, sizeof(const char *)) : NULL;
		if (parameterCount > 0 && (parameterTypes == NULL || parameterValues == NULL)) {
			free(parameterTypes);
			free(parameterValues);
			if (error != NULL) {
				*error = [NSError errorWithDomain:[self domain]
											 code:4534
										 userInfo:@{
					NSLocalizedDescriptionKey : NSLocalizedString(@"The PostgreSQL parameter bindings could not be allocated.", @"Error when PostgreSQL parameter bindings cannot be allocated."),
				}];
			}
			return NO;
		}
		Oid type = 0;
		NSString *text = nil;
		for (NSUInteger i = 0; i < parameterCount; i++) {
			MADDatabaseParameter *parameter = parameters[i];
			type = TEXTOID;
			text = nil;
			switch (parameter.kind) {
				case MADDatabaseParameterKindInteger:
					type = INT8OID;
					text = [NSString stringWithFormat: @"%lld", [(NSNumber *)parameter.value longLongValue]];
					break;
				case MADDatabaseParameterKindDecimal:
					type = NUMERICOID;
					text = parameter.value;
					break;
				case MADDatabaseParameterKindText:
					type = TEXTOID;
					text = parameter.value;
					break;
				case MADDatabaseParameterKindBoolean:
					type = BOOLOID;
					text = [(NSNumber *)parameter.value boolValue] ? @"true" : @"false";
					break;
				case MADDatabaseParameterKindDate:
					type = DATEOID;
					text = parameter.value;
					break;
				case MADDatabaseParameterKindTime:
					type = TIMEOID;
					text = parameter.value;
					break;
				case MADDatabaseParameterKindTimestamp:
					type = TIMESTAMPOID;
					text = parameter.value;
					break;
				case MADDatabaseParameterKindTimestamptz:
					type = TIMESTAMPTZOID;
					text = parameter.value;
					break;
			}
			parameterTypes[i] = type;
			if (parameter.isNull) {
				[encoded addObject: [NSNull null]];
				parameterValues[i] = NULL;
				continue;
			}
			BOOL validText = [text isKindOfClass: [NSString class]] &&
				[text rangeOfString: @"\0"].location == NSNotFound;
			NSUInteger byteLength = validText ? [text lengthOfBytesUsingEncoding: NSUTF8StringEncoding] : 0;
			const char *bytes = validText ? text.UTF8String : NULL;
			if (!validText || (text.length > 0 && (byteLength == 0 || bytes == NULL)) ||
				byteLength > (NSUInteger)INT_MAX) {
				free(parameterTypes);
				free(parameterValues);
				if (error != NULL) {
					*error = [NSError errorWithDomain:[self domain]
												 code:4534
											 userInfo:@{
						NSLocalizedDescriptionKey : NSLocalizedString(@"A PostgreSQL query parameter is not representable as UTF-8 text.", @"Error when a PostgreSQL query parameter cannot be encoded as UTF-8 text."),
						NSLocalizedFailureReasonErrorKey : [NSString stringWithFormat: NSLocalizedString(@"The parameter at position %lu is not representable as UTF-8 text.", @"Failure reason when a PostgreSQL query parameter cannot be encoded as UTF-8 text."),
														   (unsigned long)i + 1],
					}];
				}
				return NO;
			}
			NSString *slot = [text copy];
			[encoded addObject: slot];
			parameterValues[i] = slot.UTF8String;
		}
	}
	if (cancellationCheck != nil && cancellationCheck()) {
		free(parameterTypes);
		free(parameterValues);
		if (error != NULL) {
			*error = MADPostgresQueryCancelledError(nil);
		}
		return NO;
	}
	// PQsendQuery/PQsendQueryParams plus single-row mode stream each row as it
	// arrives instead of building one PGresult for the whole result.  The
	// parameter and literal paths share the consumer below; literal fallback
	// in MADQL reaches the same non-parameterized streaming path.
	BOOL sent = NO;
	if (parameters == nil) {
		sent = PQsendQuery(conn.pgConn, sql.UTF8String) != 0;
	} else {
		sent = PQsendQueryParams(conn.pgConn, sql.UTF8String, (int)parameterCount,
								 parameterCount > 0 ? parameterTypes : NULL,
								 parameterCount > 0 ? parameterValues : NULL,
								 NULL, NULL, 0) != 0;
	}
	free(parameterTypes);
	free(parameterValues);
	parameterTypes = NULL;
	parameterValues = NULL;
	if (!sent) {
		const char *errText = PQerrorMessage(conn.pgConn);
		NSString *msg = (errText != NULL && errText[0] != '\0')
			? [[NSString alloc] initWithUTF8String:errText]
			: @"PostgreSQL query execution failed.";
		BOOL connectionBad = PQstatus(conn.pgConn) != CONNECTION_OK;
		if (connectionBad) {
			[conn disconnect];
		}
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:4534
									 userInfo:@{
				NSLocalizedDescriptionKey : msg ?: @"PostgreSQL query execution failed.",
				NSLocalizedFailureReasonErrorKey : msg ?: @"PostgreSQL query execution failed.",
				@"PostgresSQLStateKey" : @"",
			}];
		}
		return NO;
	}
	if (PQsetSingleRowMode(conn.pgConn) == 0) {
		BOOL drained = MADPostgresDrainPendingResults(conn.pgConn);
		BOOL connectionHealthy = drained && PQstatus(conn.pgConn) == CONNECTION_OK;
		if (!connectionHealthy) {
			[conn disconnect];
		}
		if (error != NULL) {
			NSString *msg = @"PostgreSQL query execution failed.";
			*error = [NSError errorWithDomain:[self domain]
										 code:4534
									 userInfo:@{
				NSLocalizedDescriptionKey : msg,
				NSLocalizedFailureReasonErrorKey : msg,
				@"PostgresSQLStateKey" : @"",
			}];
		}
		return NO;
	}

	MADDatabasePostgresCancelMonitor *cancelMonitor = nil;
	if (cancellationCheck != nil) {
		cancelMonitor = [[MADDatabasePostgresCancelMonitor alloc] initWithConnection:conn.pgConn
																			   check:cancellationCheck];
		[cancelMonitor start];
	}

	MADPostgresResultConsumer *consumer = [[MADPostgresResultConsumer alloc] initWithDatabase:self
																					dataTable:dataTable
																					fieldKeys:fieldKeys];
	__block BOOL cancellationObserved = NO;
	BOOL (^streamCancellationCheck)(void) = nil;
	if (cancellationCheck != nil) {
		streamCancellationCheck = [^BOOL{
			if (cancellationObserved) return YES;
			if (cancellationCheck()) {
				cancellationObserved = YES;
				if (cancelMonitor != nil) [cancelMonitor requestCancel];
				return YES;
			}
			return NO;
		} copy];
	}

	BOOL stop = NO;
	BOOL streamCancelled = NO;
	BOOL statusFailed = NO;
	NSError *processingError = nil;
	NSString *statusErrorText = nil;
	NSString *statusErrorSQLState = nil;

	// Each iteration clears its PGresult before requesting the next, so at
	// most one result object is live at a time.  Any early exit drains the
	// remaining results below before returning and before the connection is
	// used again.
	for (;;) {
		PGresult *result = PQgetResult(conn.pgConn);
		if (result == NULL) break;
		@autoreleasepool {
			ExecStatusType resultStatus = PQresultStatus(result);
#if defined(LIBPQ_HAS_CHUNK_MODE)
			BOOL accepted = resultStatus == PGRES_TUPLES_OK ||
				resultStatus == PGRES_COMMAND_OK ||
				resultStatus == PGRES_SINGLE_TUPLE ||
				resultStatus == PGRES_TUPLES_CHUNK;
#else
			BOOL accepted = resultStatus == PGRES_TUPLES_OK ||
				resultStatus == PGRES_COMMAND_OK ||
				resultStatus == PGRES_SINGLE_TUPLE;
#endif
			if (!accepted) {
				const char *errText = PQresultErrorMessage(result);
				const char *sqlState = PQresultErrorField(result, PG_DIAG_SQLSTATE);
				if (errText != NULL && errText[0] != '\0') {
					statusErrorText = [[NSString alloc] initWithUTF8String:errText];
				}
				if (sqlState != NULL && sqlState[0] != '\0') {
					statusErrorSQLState = [[NSString alloc] initWithUTF8String:sqlState];
				}
				statusFailed = YES;
				stop = YES;
			} else {
				BOOL resultCancelled = NO;
				NSError *resultError = nil;
				if (![consumer consumeResult:result
						   cancellationCheck:streamCancellationCheck
								   cancelled:&resultCancelled
									   error:&resultError]) {
					if (resultCancelled) {
						streamCancelled = YES;
					} else {
						processingError = resultError ?: [NSError errorWithDomain:[self domain]
																			code:4534
																		userInfo:@{
							NSLocalizedDescriptionKey : NSLocalizedString(@"PostgreSQL row fetch failed.", @"Error when storing a fetched PostgreSQL result row fails."),
							NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"PostgreSQL row fetch failed.", @"Error when storing a fetched PostgreSQL result row fails."),
						}];
					}
					stop = YES;
				}
			}
		}
		PQclear(result);
		if (stop) break;
	}

	BOOL drainOK = YES;
	if (stop) {
		drainOK = MADPostgresDrainPendingResults(conn.pgConn);
	}
	if (cancelMonitor != nil) {
		[cancelMonitor stop];
	}
	[consumer finish];

	BOOL connectionHealthy = drainOK && PQstatus(conn.pgConn) == CONNECTION_OK;
	NSString *connectionFailureText = nil;
	if (!connectionHealthy) {
		const char *errText = PQerrorMessage(conn.pgConn);
		if (errText != NULL && errText[0] != '\0') {
			connectionFailureText = [[NSString alloc] initWithUTF8String:errText];
		}
		[conn disconnect];
	}
	BOOL cancelled = streamCancelled || cancellationObserved ||
		(cancelMonitor != nil &&
		 ([cancelMonitor cancelRequested] || (cancellationCheck != nil && cancellationCheck())));

	if (statusFailed) {
		NSString *msg = statusErrorText.length > 0
			? statusErrorText
			: (cancelled ? NSLocalizedString(@"canceling statement due to user request", @"PostgreSQL query cancellation message.")
						 : (connectionFailureText.length > 0 ? connectionFailureText : @"PostgreSQL query execution failed."));
		NSString *sqlStateStr = statusErrorSQLState.length > 0
			? statusErrorSQLState
			: (cancelled ? @"57014" : @"");
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:4534
									 userInfo:@{
				NSLocalizedDescriptionKey : msg ?: @"PostgreSQL query execution failed.",
				NSLocalizedFailureReasonErrorKey : msg ?: @"PostgreSQL query execution failed.",
				@"PostgresSQLStateKey" : sqlStateStr ?: @"",
			}];
		}
		return NO;
	}
	if (processingError != nil) {
		if (error != NULL) *error = processingError;
		return NO;
	}
	if (!connectionHealthy) {
		NSString *msg = connectionFailureText.length > 0 ? connectionFailureText : @"PostgreSQL query execution failed.";
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:4534
									 userInfo:@{
				NSLocalizedDescriptionKey : msg,
				NSLocalizedFailureReasonErrorKey : msg,
				@"PostgresSQLStateKey" : @"",
			}];
		}
		return NO;
	}
	if (streamCancelled || cancelled) {
		if (error != NULL) {
			*error = MADPostgresQueryCancelledError(nil);
		}
		return NO;
	}
	return YES;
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
	NSError *executeError = nil;
	BOOL result = [self executeQuery:query withDataTable:dataTable andError:&executeError];
	if (executeError != nil && error != NULL) {
		*error = [executeError copy];
	}
	return result;
}

- (BOOL)executeQuery:(MADQuery *)query
	   withDataTable:(id <MADDataTableWriting>)dataTable
			andError:(NSError * __autoreleasing *)error {
	if (query == nil || dataTable == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:[self domain]
										 code:3492
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Missing query or destination table.", @"Error when a PostgreSQL fetch has no query or destination table."),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Query Error", @"Failure reason for a PostgreSQL query error.")
			}];
		}
		return NO;
	}

	id connectionSettings = self.databaseConnection;
	NSError * __autoreleasing dberror = nil;
	MADCredential *cred = nil;
	if ([query conformsToProtocol:@protocol(MADQueryCredentialProtocol)]) {
		cred = [((MADQuery <MADQueryCredentialProtocol> *)query).credential copy];
	}

	MADPostgresConnection *dbconn = [self connectWithConnection:connectionSettings
													 credentals:cred
												connectionError:&dberror];
	if (dbconn == nil || dberror != nil) {
		if (dberror != nil && error != NULL) {
			*error = [dberror copy];
		}
		return NO;
	}

	NSError * __autoreleasing sqlError = nil;
	NSString *queryString = [query getSql:self error:&sqlError];
	BOOL result = NO;
	if (queryString != nil && queryString.length > 0 && sqlError == nil) {
		NSArray *fieldKeys = [query conformsToProtocol:@protocol(MADQueryFieldKeysProtocol)]
			? ((MADQuery <MADQueryFieldKeysProtocol> *)query).fieldKeys
			: nil;
		result = [self runSQL:queryString
					fieldKeys:fieldKeys
				 onConnection:dbconn
			  intoResultTable:dataTable
					withError:&sqlError];
	}

	[self closeConnection:dbconn];

	if (!result && sqlError != nil && error != NULL) {
		*error = [sqlError copy];
	}
	return result;
}

@end
