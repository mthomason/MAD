//
//  MADMySQLFetch+DataTable.m
//  MAD
//
//  Created by Michael on 1/4/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADMySQLFetch+DataTable.h"
#import "MADDataTypeMySQL.h"
#import "MADMySQLConnection.h"
#import "MADMySQLServer.h"
#import "MADMySQLFetchField.h"
#import "MADMySQLException.h"

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTableType.h>
#import <MADFoundation/MADDataTable.h>
#import <MADAPI/MADDatabaseDataBinding.h>

#import <Foundation/NSDictionary.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSException.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSLock.h>
#import <Foundation/NSThread.h>
#import <Foundation/NSCalendar.h>
#import <Foundation/NSTimeZone.h>
#import <dispatch/dispatch.h>
#import <string.h>
#import <MADFoundation/madlog.h>

/// MySQL sends DATETIME and TIME without a zone.  Build and format them in UTC,
/// so the same row yields the same machine value on every client host.
static NSCalendar *MADMySQLUTCCalendar(void) {
	static NSCalendar *calendar;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		calendar = [[NSCalendar alloc] initWithCalendarIdentifier: NSCalendarIdentifierGregorian];
		calendar.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
	});
	return calendar;
}

#ifndef __OBJC_GC__
#define BLOB_DEFAULT_SIZE 10000
#else
#define BLOB_DEFAULT_SIZE 1000000
#endif

#define BUFFER_SIZE_BLOB_TINY    257
#define BUFFER_SIZE_BLOB         65538
#define BUFFER_SIZE_BLOB_MEDIUM  16777219       //128 MB
#define BUFFER_SIZE_BLOB_LONG    42949667300    //~1/3 of a TB

enum enum_field_types bufferTypeForBindingAtPosition(MYSQL_BIND *bindings, int position);
char *mySqlTypeForBindingAtPosition(MYSQL_BIND *bindings, int position);

/// Polls a cancellation check on its own thread while one MySQL statement is in
/// flight and issues KILL QUERY through a private control connection.  The monitor
/// is started and joined inside one fetch, so a cancel cannot outlive its
/// statement and reach a later query on a reused session.
@interface MADMySQLConnection (MADMySQLStatementError)
- (void)recordStatementErrorNumber:(unsigned int)number message:(const char *)message;
@end

@interface MADMySQLQueryCancellationMonitor : NSObject {
	NSCondition *_condition;
	MADMySQLServer *_server;
	unsigned long _targetIdentifier;
	BOOL (^_check)(void);
	BOOL _stop;
	BOOL _finished;
	BOOL _cancelRequested;
	BOOL _cancelSucceeded;
	BOOL _started;
}
- (instancetype)initWithConnection:(MADMySQLConnection *)connection check:(BOOL (^)(void))check;
- (void)start;
- (void)stop;
- (void)cancelIfNeeded;
- (BOOL)cancelRequested;
@end

@implementation MADMySQLQueryCancellationMonitor

- (instancetype)initWithConnection:(MADMySQLConnection *)connection check:(BOOL (^)(void))check {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
		_check = [check copy];
		_targetIdentifier = [connection connectionIdentifier];
		_server = [connection serverSnapshot];
		if (_server != nil) {
			unsigned int timeout = _server.connectionTimeout;
			_server.connectionTimeout = (timeout > 0 && timeout < 5u) ? timeout : 5u;
		}
	}
	return self;
}

- (void)dealloc {
	[self stop];
}

- (void)start {
	if (_server == nil || _targetIdentifier == 0) return;
	_started = YES;
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: self withObject: nil];
}

- (void)cancelIfNeeded {
	[_condition lock];
	if (_stop || _cancelRequested) {
		[_condition unlock];
		return;
	}
	_cancelRequested = YES;
	[_condition unlock];

	BOOL killed = NO;
	if (_server != nil && _targetIdentifier != 0) {
		NSError *error = nil;
		MADMySQLConnection *control = [MADMySQLConnection connectToServer:_server error:&error];
		if (control != nil) {
			MADMySQLConnection *session = control;
			killed = [session killQueryForThreadIdentifier:_targetIdentifier error:&error];
			control = nil;
		}
		if (!killed && error != nil) {
			os_log_error(OS_LOG_DEFAULT, "MADMySQL: cancellation request failed: %@", error);
		}
	}
	[_condition lock];
	if (killed) _cancelSucceeded = YES;
	[_condition unlock];
}

- (void)run:(id)__unused unused {
	mysql_thread_init();
	for (;;) {
		@autoreleasepool {
			[_condition lock];
			if (_stop) {
				_finished = YES;
				[_condition broadcast];
				[_condition unlock];
				break;
			}
			[_condition waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.005]];
			BOOL stop = _stop;
			BOOL requested = _cancelRequested;
			[_condition unlock];
			if (stop) continue;
			if (requested) continue;
			BOOL (^check)(void) = _check;
			if (check != nil && check()) {
				[self cancelIfNeeded];
			}
		}
	}
	mysql_thread_end();
}

- (void)stop {
	if (!_started) {
		[_condition lock];
		_stop = YES;
		[_condition unlock];
		return;
	}
	[_condition lock];
	_stop = YES;
	[_condition broadcast];
	while (!_finished) {
		[_condition waitUntilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	[_condition unlock];
	_started = NO;
}

- (BOOL)cancelRequested {
	[_condition lock];
	BOOL requested = _cancelRequested;
	[_condition unlock];
	return requested;
}

@end

static NSError *MADMySQLFetchCancelledError(NSString *domain, NSString *detail) {
	NSString *description = detail.length > 0 ? detail
		: NSLocalizedString(@"Query cancelled.", @"Error when a MySQL query is cancelled.");
	return [NSError errorWithDomain:domain ?: @"mad"
							   code:4534
						   userInfo:@{
		NSLocalizedDescriptionKey : description,
		NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Query cancelled.", @"Error when a MySQL query is cancelled."),
	}];
}

// BIT(M) has no lossless representation in this build for M > 1: MADDataTypeBit
// is Boolean and the cache stores a single integer.  Refuse wider columns from
// the column metadata before any row is fetched, instead of returning a Boolean
// collapse or a truncated bit pattern (docs/project/registers/BUGS.md, BUG-029).
static const NSInteger MADMySQLFetchErrorUnsupportedBitWidth = 4535;
static const NSInteger MADMySQLFetchErrorUnrepresentableBitValue = 4536;

static NSError *MADMySQLFetchBitError(NSString *domain, NSInteger code, NSString *description) {
	return [NSError errorWithDomain:domain ?: @"mad"
							   code:code
						   userInfo:@{
		NSLocalizedDescriptionKey : description,
		NSLocalizedFailureReasonErrorKey : description,
	}];
}

static BOOL MADMySQLBitColumnWidthIsSupported(MYSQL_FIELD field) {
	return field.type != MYSQL_TYPE_BIT || field.length == 1;
}

static NSError *MADMySQLUnsupportedBitWidthError(NSString *domain, MYSQL_FIELD field) {
	unsigned long bits = (unsigned long)field.length;
	NSString *columnName = [[NSString alloc] initWithBytes: field.name
													length: field.name_length
												  encoding: NSUTF8StringEncoding] ?: @"";
	NSString *description = [NSString stringWithFormat:
		NSLocalizedString(@"The MySQL column '%1$@' is BIT(%2$lu). This build reads only BIT(1) as Boolean; a wider BIT value has no lossless representation.", @"Error when a MySQL fetch meets a BIT column wider than one bit. %@ is the column name, %lu the bit width."),
		columnName, bits];
	return MADMySQLFetchBitError(domain, MADMySQLFetchErrorUnsupportedBitWidth, description);
}

static void MADMySQLFreeInputBindings(MYSQL_BIND *bindings, void **buffers,
									  unsigned long *lengths, my_bool *nulls,
									  NSUInteger count) {
	if (buffers != NULL) {
		for (NSUInteger i = 0; i < count; i++) free(buffers[i]);
	}
	free(buffers);
	free(lengths);
	free(nulls);
	free(bindings);
}

static BOOL MADMySQLPrepareInputParameters(NSArray<MADDatabaseParameter *> *parameters,
										   MYSQL_STMT *statement,
										   NSString *domain,
										   MYSQL_BIND **outBindings,
										   void ***outBuffers,
										   unsigned long **outLengths,
										   my_bool **outNulls,
										   NSError * __autoreleasing *outError) {
	*outBindings = NULL;
	*outBuffers = NULL;
	*outLengths = NULL;
	*outNulls = NULL;
	NSUInteger count = parameters.count;
	unsigned long expected = mysql_stmt_param_count(statement);
	if (expected != (unsigned long)count) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:domain ?: @"mad" code:3534 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The query parameters could not be bound.", @"Error when query parameters cannot be bound."),
				NSLocalizedFailureReasonErrorKey : [NSString stringWithFormat: @"The query has %lu parameter placeholders for %lu bound values.",
												   expected, (unsigned long)count],
			}];
		}
		return NO;
	}
	if (count == 0) return YES;
	MYSQL_BIND *bindings = calloc(count, sizeof(MYSQL_BIND));
	void **buffers = calloc(count, sizeof(void *));
	unsigned long *lengths = calloc(count, sizeof(unsigned long));
	my_bool *nulls = calloc(count, sizeof(my_bool));
	if (bindings == NULL || buffers == NULL || lengths == NULL || nulls == NULL) {
		MADMySQLFreeInputBindings(bindings, buffers, lengths, nulls, count);
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:domain ?: @"mad" code:3534 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The query parameters could not be allocated.", @"Error when query parameters cannot be allocated."),
			}];
		}
		return NO;
	}
	NSError *failure = nil;
	for (NSUInteger i = 0; i < count && failure == nil; i++) {
		MYSQL_BIND *binding = &bindings[i];
		binding->length = &lengths[i];
		binding->is_null = &nulls[i];
		binding->is_unsigned = 0;
		MADDatabaseParameter *parameter = parameters[i];
		if (parameter.isNull || parameter.value == nil) {
			binding->buffer_type = MYSQL_TYPE_NULL;
			nulls[i] = 1;
			continue;
		}
		switch (parameter.kind) {
			case MADDatabaseParameterKindInteger: {
				long long *value = malloc(sizeof(long long));
				if (value == NULL) break;
				*value = [(NSNumber *)parameter.value longLongValue];
				buffers[i] = value;
				binding->buffer_type = MYSQL_TYPE_LONGLONG;
				binding->buffer = value;
				binding->buffer_length = sizeof(long long);
				lengths[i] = sizeof(long long);
				continue;
			}
			case MADDatabaseParameterKindBoolean: {
				unsigned char *value = malloc(sizeof(unsigned char));
				if (value == NULL) break;
				*value = [(NSNumber *)parameter.value boolValue] ? 1 : 0;
				buffers[i] = value;
				binding->buffer_type = MYSQL_TYPE_TINY;
				binding->buffer = value;
				binding->buffer_length = 1;
				lengths[i] = 1;
				continue;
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
				NSData *data = validText ? [text dataUsingEncoding: NSUTF8StringEncoding] : nil;
				if (!validText || data == nil || (text.length > 0 && data.length == 0)) {
					failure = [NSError errorWithDomain:domain ?: @"mad" code:3534 userInfo:@{
						NSLocalizedDescriptionKey : NSLocalizedString(@"The query parameters could not be bound.", @"Error when query parameters cannot be bound."),
						NSLocalizedFailureReasonErrorKey : [NSString stringWithFormat: @"The parameter at position %lu is not representable as UTF-8 text.",
														   (unsigned long)i + 1],
					}];
					break;
				}
				unsigned long length = (unsigned long)data.length;
				char *copy = malloc(length > 0 ? (size_t)length : 1);
				if (copy == NULL) break;
				if (length > 0) memcpy(copy, data.bytes, length);
				buffers[i] = copy;
				binding->buffer_type = parameter.kind == MADDatabaseParameterKindDecimal
					? MYSQL_TYPE_NEWDECIMAL : MYSQL_TYPE_STRING;
				binding->buffer = copy;
				binding->buffer_length = length;
				lengths[i] = length;
				continue;
			}
		}
		if (failure == nil) {
			failure = [NSError errorWithDomain:domain ?: @"mad" code:3534 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The query parameters could not be bound.", @"Error when query parameters cannot be bound."),
				NSLocalizedFailureReasonErrorKey : [NSString stringWithFormat: @"The parameter at position %lu could not be allocated.",
												   (unsigned long)i + 1],
			}];
		}
	}
	if (failure != nil) {
		MADMySQLFreeInputBindings(bindings, buffers, lengths, nulls, count);
		if (outError != NULL) *outError = failure;
		return NO;
	}
	if (mysql_stmt_bind_param(statement, bindings)) {
		unsigned int code = mysql_stmt_errno(statement);
		const char *err = mysql_stmt_error(statement);
		NSString *message = (err != NULL && err[0] != '\0')
			? [[NSString alloc] initWithUTF8String: err]
			: NSLocalizedString(@"The query parameters could not be bound.", @"Error when query parameters cannot be bound.");
		MADMySQLFreeInputBindings(bindings, buffers, lengths, nulls, count);
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:domain ?: @"mad" code:(NSInteger)code userInfo:@{
				NSLocalizedDescriptionKey : message,
				NSLocalizedFailureReasonErrorKey : message,
			}];
		}
		return NO;
	}
	*outBindings = bindings;
	*outBuffers = buffers;
	*outLengths = lengths;
	*outNulls = nulls;
	return YES;
}

@interface MADMySQLFetch (MADMySQLResultBindings)
+ (NSString *)tableForField:(MYSQL_FIELD)field NS_RETURNS_RETAINED;
+ (NSString *)fieldNameForField:(MYSQL_FIELD)field andTable:(NSString *)table NS_RETURNS_RETAINED;
+ (NSString *)fieldNameForField:(MYSQL_FIELD)field NS_RETURNS_RETAINED;
+ (MADDataColumn *)dataColumnForFieldName:(NSString *)fieldName
							   mySqlField:(MYSQL_FIELD)myField NS_RETURNS_RETAINED;
+ (MYSQL_BIND)bindDataForStatement:(MYSQL_STMT *)myStatement andField:(NSUInteger)x;
@end

static BOOL MADMySQLPrepareResultBindings(MYSQL_STMT *statement,
						MADMySQLFetch *fetch,
						id <MADDataTableWriting> dataTable,
						BOOL useExtendedNames,
						MYSQL_BIND **outBindings,
						NSUInteger *outFieldCount,
						NSError * __autoreleasing *outError) {
	NSUInteger fieldCount = statement->field_count;
	*outBindings = NULL;
	*outFieldCount = fieldCount;
	// Refuse unsupported BIT widths from the column metadata before the table
	// or any binding is changed, so neither a partial schema nor any row is
	// published for a column this build cannot represent.
	for (NSUInteger x = 0; x < fieldCount; x++) {
		MYSQL_FIELD field = statement->fields[x];
		if (!MADMySQLBitColumnWidthIsSupported(field)) {
			if (outError != NULL) *outError = MADMySQLUnsupportedBitWidthError(NSStringFromClass([MADMySQLFetch class]), field);
			return NO;
		}
	}
	MYSQL_BIND *bindings = NULL;
	if (fieldCount > 0) {
		bindings = calloc(fieldCount, sizeof(MYSQL_BIND));
		if (bindings == NULL) return NO;
	}

	// Notes on how MySQL numeric datatypes are handled in the code following:
	//
	// INTEGER datatype handled by MYSQL_TYPE_LONG
	// INT datatype handled by MYSQL_TYPE_LONG
	// BIGINT datatype handled by MYSQL_TYPE_LONGLONG
	// TINYINT datatype handled by MYSQL_TYPE_TINY
	// REAL datatype handled by MYSQL_TYPE_DOUBLE
	// DOUBLE datatype handled by MYSQL_TYPE_DOUBLE
	// FLOAT datatype handled by MYSQL_TYPE_FLOAT
	// DECIMAL datatype handled by MYSQL_TYPE_NEWDECIMAL
	// NUMERIC datatype handled by MYSQL_TYPE_NEWDECIMAL (note: NUMERIC is implemented as DECIMAL by MySQL)
	//
	// SMALLINT datatype handled by MYSQL_TYPE_SHORT
	// MEDIUMINT datatype handled by MYSQL_TYPE_INT24
	// BIT datatype handled by MYSQL_TYPE_BIT
	// Note: CHAR datatype isn't considered numeric and is handled by MYSQL_TYPE_STRING

	NSMutableArray *fieldNameCollector = [[NSMutableArray alloc] initWithCapacity:fieldCount];
	NSMutableArray *fieldCollector = [[NSMutableArray alloc] initWithCapacity:fieldCount];
	NSMutableSet *sourceTables = [[NSMutableSet alloc] initWithCapacity:fieldCount];

	for (NSUInteger x = 0; x < fieldCount; x++) {
		NSString *table = [MADMySQLFetch tableForField: statement->fields[x]];
		[sourceTables addObject:table];

		NSString *fieldName = useExtendedNames || sourceTables.count > 1 ?
			[MADMySQLFetch fieldNameForField:statement->fields[x] andTable:table] :
			[MADMySQLFetch fieldNameForField:statement->fields[x]];
		[fieldNameCollector addObject:fieldName];

		os_log_debug(OS_LOG_DEFAULT, "Field name: %@", fieldName);

		MADMySQLFetchField *field = [[MADMySQLFetchField alloc] initWithField: statement->fields[x]
																  fieldName: fieldName];
		[fieldCollector addObject:field];

		MADDataColumn *dataColumn;
		dataColumn = [MADMySQLFetch dataColumnForFieldName: fieldName
												 mySqlField: statement->fields[x]];
		[dataTable addColumn:dataColumn];

		bindings[x] = [MADMySQLFetch bindDataForStatement: statement andField: x];
	}

	fetch.fieldNames = fieldNameCollector;
	fetch.fields = fieldCollector;

	int bindResult = 0;
	if (fieldCount > 0) {
		bindResult = mysql_stmt_bind_result(statement, bindings);
	}
	if (bindResult) {
		for (NSUInteger x = 0; x < fieldCount; x++) {
			free(bindings[x].buffer);
			free(bindings[x].length);
			free(bindings[x].error);
			free(bindings[x].is_null);
		}
		free(bindings);
		return NO;
	}
	*outBindings = bindings;
	return YES;
}

@implementation MADMySQLFetch (DataTable)

+ (NSString *)tableForField:(MYSQL_FIELD)field NS_RETURNS_RETAINED {
	NSString *table = [[NSString alloc]  initWithBytes: field.table
												length: field.table_length
											  encoding: NSUTF8StringEncoding];
	return table;
}

+ (NSString *)fieldNameForField:(MYSQL_FIELD)field andTable:(NSString *)table NS_RETURNS_RETAINED {
	NSString *fieldKeyName = [self fieldNameForField:field];
	NSString *fieldName;
	fieldName = table.length > 0 ? [[NSString alloc] initWithFormat:@"`%@`.`%@`", table, fieldKeyName] :
	[[NSString alloc] initWithFormat:@"`%@`", fieldKeyName];
	return fieldName;
}


+ (NSString *)fieldNameForField:(MYSQL_FIELD)field NS_RETURNS_RETAINED {
	NSString *fieldName = [[NSString alloc]  initWithBytes: field.name
													length: field.name_length
												  encoding: NSUTF8StringEncoding];
	return fieldName;
}

- (NSString *)domain {
	return NSStringFromClass([self class]);
}

- (MADDataTable *)fetchWithCommand: (NSString *)command
						dataTable: (id <MADDataTableWriting>)dataTable
					 onConnection: (MADMySQLConnection *)connection
							error: (NSError * __autoreleasing *)error {
	return [self fetchWithCommand:command dataTable:dataTable onConnection:connection extendedNames:YES error:error];
}


- (MADDataTable *)fetchWithCommand: (NSString *)command
						dataTable: (id <MADDataTableWriting>)dataTable
					 onConnection: (MADMySQLConnection *)connection
					extendedNames: (BOOL)useExtendedNames
							error: (NSError * __autoreleasing *)error {
	return [self fetchWithCommand:command
					   parameters:nil
						dataTable:dataTable
					 onConnection:connection
					extendedNames:useExtendedNames
							error:error];
}

- (MADDataTable *)fetchWithCommand: (NSString *)command
						parameters: (NSArray<MADDatabaseParameter *> *)parameters
						 dataTable: (id <MADDataTableWriting>)dataTable
					  onConnection: (MADMySQLConnection *)connection
					 extendedNames: (BOOL)useExtendedNames
							 error: (NSError * __autoreleasing *)error {

	MADMySQLFetch *mf = [[MADMySQLFetch alloc] init];
	NSError *errorFetch = nil;

	if (!connection) {
		errorFetch = [NSError errorWithDomain:[self domain] code:3492 userInfo:@{
			NSLocalizedDescriptionKey : NSLocalizedString(@"Connection is empty.", @"Error when a MySQL fetch has no connection."),
			NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Connection Error", @"Failure reason for a MySQL connection error.")
		}];
		// Without this the caller sees a nil error for a nil connection and cannot
		// tell the call apart from a successful one.
		if (error != NULL) *error = errorFetch;
	}

	if (errorFetch == nil) {
		[connection recordStatementErrorNumber:0 message:NULL];
		BOOL (^cancellationCheck)(void) = connection.queryCancellationCheck;
		if (cancellationCheck != nil && cancellationCheck()) {
			errorFetch = MADMySQLFetchCancelledError([self domain], nil);
			if (error != NULL) *error = errorFetch;
			return (MADDataTable *)dataTable;
		}

		MYSQL_STMT *myStatement = mysql_stmt_init(connection.connection);
		if (myStatement == NULL) {
			errorFetch = [NSError errorWithDomain:[self domain] code:3492 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Could not allocate a MySQL statement.", @"Error when mysql_stmt_init fails."),
			}];
			if (error != NULL) *error = errorFetch;
			return (MADDataTable *)dataTable;
		}

		const char *cCommand = command.UTF8String;

		int prepareResult = mysql_stmt_prepare(myStatement, cCommand, strlen(cCommand));

		if (prepareResult) {
			const char *err = mysql_stmt_error(myStatement);
			unsigned int code = mysql_stmt_errno(myStatement);
			NSString *errorString = [[NSString alloc] initWithFormat:@"MySQL says %d! %s.", code, err];
			NSDictionary *errorInfo = [[NSDictionary alloc] initWithObjectsAndKeys:
									   errorString, NSLocalizedDescriptionKey,
									   @"Error", NSLocalizedFailureReasonErrorKey, nil];
			NSString *statementErrorText = (err != NULL && err[0] != '\0')
				? [[NSString alloc] initWithUTF8String:err] : @"";
			errorFetch = [NSError errorWithDomain:@"mad" code:(NSInteger)code userInfo:errorInfo];
			if (error != NULL) *error = errorFetch;
			mysql_stmt_close(myStatement);
			[connection recordStatementErrorNumber:code message:statementErrorText.UTF8String];

		} else {
			MYSQL_BIND *bindings = NULL;
			NSUInteger boundFieldCount = 0;
			MYSQL_BIND *inputBindings = NULL;
			void **inputBuffers = NULL;
			unsigned long *inputLengths = NULL;
			my_bool *inputNulls = NULL;

			[dataTable removeAllObjects];

			if (parameters != nil) {
				NSError *parameterError = nil;
				if (!MADMySQLPrepareInputParameters(parameters, myStatement, [self domain],
													&inputBindings, &inputBuffers, &inputLengths, &inputNulls,
													&parameterError)) {
					errorFetch = parameterError;
					if (error != NULL) *error = errorFetch;
				}
			} else {
				if (!MADMySQLPrepareResultBindings(myStatement, mf, dataTable, useExtendedNames,
											   &bindings, &boundFieldCount, &errorFetch)) {
					if (errorFetch == nil) {
						errorFetch = [MADMySQLException errorWithConnection:connection domain:[self domain] andCode:3534];
					}
					// Report it: without this the caller sees no error and treats a failed
					// bind as success.
					if (error != NULL) *error = errorFetch;
				}
			}
			if (errorFetch == nil) {
				MADMySQLQueryCancellationMonitor *monitor = nil;
				if (cancellationCheck != nil) {
					monitor = [[MADMySQLQueryCancellationMonitor alloc] initWithConnection:connection
																	 check:cancellationCheck];
					[monitor start];
				}
				NSError *fetchError = nil;
				if (mysql_stmt_execute(myStatement)) {
					if (monitor != nil && [monitor cancelRequested]) {
						errorFetch = MADMySQLFetchCancelledError([self domain], nil);
					} else {
						errorFetch = [MADMySQLException errorWithConnection:connection domain:[self domain] andCode:4534];
					}
				} else {
					if (parameters != nil && myStatement->field_count > 0) {
						if (!MADMySQLPrepareResultBindings(myStatement, mf, dataTable, useExtendedNames,
													   &bindings, &boundFieldCount, &errorFetch)) {
							if (errorFetch == nil) {
								errorFetch = [MADMySQLException errorWithConnection:connection domain:[self domain] andCode:3534];
							}
							if (error != NULL) *error = errorFetch;
						}
					}
					if (errorFetch == nil && myStatement->field_count > 0) {
						// Only a statement that produces a result set can be fetched.
						// mysql_stmt_fetch on one that cannot returns an error rather than
						// MYSQL_NO_DATA, which used to spin the row loop forever.
						BOOL fetched = [self fetchResultsFromConnection:connection
													  intoDataTable:dataTable
													  withStatement:myStatement
															  fetch:mf
														andBindings:bindings
															monitor:monitor
															  error:&fetchError];
						if (!fetched) {
							errorFetch = fetchError ?: MADMySQLFetchCancelledError([self domain], nil);
						}
					}
				}
				if (monitor != nil) {
					// Only an actual cancellation request may send KILL QUERY or
					// reclassify the operation's error as cancellation.  A normal
					// execute/fetch/DECIMAL error is surfaced unchanged and the
					// statement is closed by the cleanup below.
					BOOL cancellationRequested = cancellationCheck != nil && cancellationCheck();
					if (cancellationRequested) [monitor cancelIfNeeded];
					[monitor stop];
					BOOL requested = [monitor cancelRequested];
					monitor = nil;
					if (requested && cancellationRequested) {
						NSString *detail = errorFetch != nil ? errorFetch.localizedDescription : nil;
						errorFetch = MADMySQLFetchCancelledError([self domain], detail);
					}
				}
				if (errorFetch != nil && error != NULL) *error = errorFetch;
			}
			MADMySQLFreeInputBindings(inputBindings, inputBuffers, inputLengths, inputNulls,
									  parameters != nil ? parameters.count : 0);

			// Release the bindings and the statement on every path, not just the
			// successful one. The binding buffers are heap-allocated and the statement
			// is not owned by an autorelease pool, so the error paths leaked both.
			if (bindings != NULL) {
				for (NSUInteger x=0; x < boundFieldCount; x++) {
					free(bindings[x].buffer);
					free(bindings[x].length);
					free(bindings[x].error);
					free(bindings[x].is_null);
				}
			}
			free(bindings);
			mysql_stmt_close(myStatement);
		}
	}

	// The caller handed the table in and gets the same object back; the work was done
	// through its write port, so no out-parameter is needed.
	return (MADDataTable *)dataTable;
}

- (BOOL)fetchResultsFromConnection: (MADMySQLConnection *)connection
					 intoDataTable: (id <MADDataTableWriting>)dataTable
					 withStatement: (MYSQL_STMT *)statement
							 fetch: (MADMySQLFetch *)mf
					   andBindings: (MYSQL_BIND *)bindings
						   monitor: (MADMySQLQueryCancellationMonitor *)monitor
							 error: (NSError * __autoreleasing *)outError {
	[dataTable beginBulkInsert];
	int fetchResults = 0;
	NSUInteger rowCounter = 0;
	BOOL failed = NO;
	BOOL cancelled = NO;
	NSError *conversionError = nil;
	BOOL (^cancellationCheck)(void) = connection.queryCancellationCheck;

	id <MADMySQLFetchProtocol> delegate = self.delegate;

	// 0 is an ordinary row and MYSQL_DATA_TRUNCATED is a row with a truncated column;
	// both are worth converting. Anything else ends the loop -- MYSQL_NO_DATA, but also
	// any fetch error. Testing only for MYSQL_NO_DATA spins forever on an error, which
	// is exactly what mysql_stmt_fetch returns for a statement with no result set.
	while ((fetchResults = [MADMySQLFetch fetchStatement:statement]) == 0 ||
		   fetchResults == MYSQL_DATA_TRUNCATED) {

		if (cancellationCheck != nil && cancellationCheck()) {
			cancelled = YES;
			if (monitor != nil) [monitor cancelIfNeeded];
			break;
		}
		if (delegate != nil) {
			[delegate didFetchRow:rowCounter];
		}

		@autoreleasepool {

			NSMutableDictionary *dict = [[NSMutableDictionary alloc] initWithCapacity:statement->field_count];
			for (unsigned int x=0; x < statement->field_count;x++) {
				if (failed) break;

				MYSQL_FIELD stmtFieldName = statement->fields[x];
				NSString *key = mf.fieldNames[x];
				if (*bindings[x].is_null==1) {
					dict[key] = [NSNull null];
				} else {
					switch (stmtFieldName.type) {
						case MYSQL_TYPE_TINY_BLOB:
						case MYSQL_TYPE_MEDIUM_BLOB:
						case MYSQL_TYPE_LONG_BLOB:
						case MYSQL_TYPE_BLOB: {

							if (fetchResults== MYSQL_DATA_TRUNCATED && *(bindings[x].error)){

								void *previousBuffer=bindings[x].buffer;
								unsigned long previousBufferSize = bindings[x].buffer_length;
								bindings[x].buffer_length = *(bindings[x].length);
								bindings[x].buffer = malloc(bindings[x].buffer_length);

								mysql_stmt_fetch_column(statement, (MYSQL_BIND *)&(bindings[x]), x , 0);

								NSData *theData = [NSData dataWithBytes: bindings[x].buffer
																 length: *(bindings[x].length)];
								dict[key] = theData;
								free(bindings[x].buffer);
								bindings[x].buffer_length = previousBufferSize;
								bindings[x].buffer = previousBuffer;

							} else {

								NSData *theData = [[NSData alloc] initWithBytes:bindings[x].buffer length:*(bindings[x].length)];
								dict[key] = theData;

								// A TEXT column arrives under a blob-ish protocol type; the
								// column's declared type (decided once in
								// +dataColumnForFieldName:) is what tells it apart from a
								// BLOB.  A TEXT value decodes to a string; empty stores
								// NULL (an empty NSData has no bytes), as before.  A BLOB
								// stays bytes either way.
								if (theData.bytes != nil) {
									MADDataColumn *column = dataTable.columns[dataTable.columnKeys[x]];
									if (column.type == MADDataTypeString) {
										NSString *theDataString = [[NSString alloc] initWithUTF8String:theData.bytes];
										if (theDataString != nil && theDataString.length != 0) {
											dict[key] = theDataString;
										}
									}
								} else {
									dict[key] = [NSNull null];
								}
							}
						} break;


						case MYSQL_TYPE_BIT: {
							// BIT(1) is the only BIT width this build represents (Boolean).
							// Read exactly one byte after proving the provider's length and
							// buffer agree: a wider or truncated payload is a refusal, never
							// an out-of-bounds read or a silent truthiness collapse.
							unsigned long length = bindings[x].length != NULL ? *(bindings[x].length) : 0;
							BOOL truncated = bindings[x].error != NULL && *(bindings[x].error) != 0;
							if (bindings[x].buffer == NULL || bindings[x].buffer_length < 1 ||
								truncated || length != 1) {
								conversionError = MADMySQLFetchBitError([self domain],
									MADMySQLFetchErrorUnrepresentableBitValue,
									[NSString stringWithFormat:
										NSLocalizedString(@"The MySQL BIT(1) value in column '%@' is not a single byte this build can read.", @"Error when a MySQL BIT(1) result column delivers a truncated or unexpected payload. %@ is the column name."),
										key ?: @""]);
								failed = YES;
								break;
							}
							const unsigned char byte = ((const unsigned char *)bindings[x].buffer)[0];
							if (byte != 0 && byte != 1) {
								conversionError = MADMySQLFetchBitError([self domain],
									MADMySQLFetchErrorUnrepresentableBitValue,
									[NSString stringWithFormat:
										NSLocalizedString(@"The MySQL BIT(1) value in column '%@' is not a Boolean 0 or 1.", @"Error when a MySQL BIT(1) result column delivers a byte other than 0 or 1. %@ is the column name."),
										key ?: @""]);
								failed = YES;
								break;
							}
							dict[key] = byte != 0 ? @YES : @NO;
						} break;

						case MYSQL_TYPE_STRING:
						case MYSQL_TYPE_VARCHAR:
						case MYSQL_TYPE_VAR_STRING:
						case MYSQL_TYPE_ENUM:
						case MYSQL_TYPE_SET:
						case MYSQL_TYPE_YEAR:
						case MYSQL_TYPE_GEOMETRY:
						{
							// TODO - the encoding type should really be read from mysql
							NSString * theString = [[NSString alloc] initWithBytes: bindings[x].buffer
																			length: *(bindings[x].length)
																		  encoding: NSUTF8StringEncoding];
							dict[key] = theString;
						} break;

						case MYSQL_TYPE_LONGLONG:{
							SInt64 *aValue = (SInt64 *)bindings[x].buffer;
							dict[key] = @(*aValue);
						} break;

						case MYSQL_TYPE_LONG: {
							SInt32 *aValue = (SInt32 *)bindings[x].buffer;
							dict[key] = @((long)*aValue);
						} break;

						case MYSQL_TYPE_TINY: {
							char *aValue = (char *)bindings[x].buffer;
							dict[key] = @(*aValue);
						} break;

						case MYSQL_TYPE_NEWDECIMAL:
						case MYSQL_TYPE_DECIMAL: {
							NSString *f = [[NSString alloc] initWithBytes:bindings[x].buffer
																  length:*(bindings[x].length)
																encoding:NSUTF8StringEncoding];
							NSDecimalNumber *d = MADDecimalNumberFromString(f);
							if (d == nil) {
								NSString *description = [NSString stringWithFormat:
									@"The DECIMAL value for column '%@' is outside the supported exact decimal range.", key];
								conversionError = [NSError errorWithDomain:[self domain] code:4534 userInfo:@{
									NSLocalizedDescriptionKey : description,
									NSLocalizedFailureReasonErrorKey : description,
								}];
								failed = YES;
							} else {
								dict[key] = d;
							}
						} break;


						case MYSQL_TYPE_TIMESTAMP2:
						case MYSQL_TYPE_TIMESTAMP: {
							NSString *f=[[NSString alloc] initWithBytes:bindings[x].buffer length:*(bindings[x].length) encoding:NSUTF8StringEncoding];
							NSDateFormatter * __autoreleasing sqlFmt = [[NSDateFormatter alloc] init];
							sqlFmt.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
							sqlFmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
							NSDate *date = [sqlFmt dateFromString:f];
							dict[key] = date;
						} break;

						case MYSQL_TYPE_FLOAT:
						{
							float *aValue = (float *)bindings[x].buffer;
							dict[key] = @(*aValue);
						} break;

						case MYSQL_TYPE_SHORT: {
							short *aValue = (short *)bindings[x].buffer;
							dict[key] = @(*aValue);
						} break;

						case MYSQL_TYPE_INT24: {
							int *aValue = (int *)bindings[x].buffer;
							NSNumber * __autoreleasing v = [[NSNumber alloc] initWithInt:*aValue];
							dict[key] = v;
						} break;

						case MYSQL_TYPE_DOUBLE:
						{
							double *aValue = (double *)bindings[x].buffer;
							NSNumber * __autoreleasing v = [[NSNumber alloc] initWithDouble: *aValue];
							dict[key] = v;
						} break;

						case MYSQL_TYPE_DATETIME2:
						case MYSQL_TYPE_DATETIME:
						case MYSQL_TYPE_NEWDATE:
						{
							MYSQL_TIME *aValue = (MYSQL_TIME *)bindings[x].buffer;
							NSDateComponents *comps = [[NSDateComponents alloc] init];
							comps.year      = (NSInteger)aValue->year;
							comps.month     = (NSInteger)aValue->month;
							comps.day       = (NSInteger)aValue->day;
							comps.hour      = (NSInteger)aValue->hour;
							comps.minute    = (NSInteger)aValue->minute;
							comps.second    = (NSInteger)aValue->second;
							NSDate *date = [MADMySQLUTCCalendar() dateFromComponents: comps];
							if (date) {
								dict[key] = date;
							}
						} break;

						case MYSQL_TYPE_TIME:
						case MYSQL_TYPE_TIME2:
						{
							MYSQL_TIME *aValue = (MYSQL_TIME *)bindings[x].buffer;
							NSDateComponents *comps=[[NSDateComponents alloc] init];
							comps.hour =    (NSInteger)aValue->hour;
							comps.minute =  (NSInteger)aValue->minute;
							comps.second = (NSInteger)aValue->second;
							NSDate *date = [MADMySQLUTCCalendar() dateFromComponents: comps];
							if (date) {
								dict[key] = date;
							}
						} break;

						case MYSQL_TYPE_DATE:
						{
							MYSQL_TIME *aValue = (MYSQL_TIME *)bindings[x].buffer;
							NSDateComponents *comps=[[NSDateComponents alloc] init];
							comps.year  = (NSInteger)aValue->year;
							comps.month = (NSInteger)aValue->month;
							comps.day   = (NSInteger)aValue->day;
							dict[key] = comps;
						} break;

						case MYSQL_TYPE_NULL: {
							dict[key] = [NSNull null];
						} break;

						default: {
							NSAssert(NO, @"No binding for key %@ with type %s.", key, mySqlTypeForBindingAtPosition(bindings, (int)x));
						} break;
					}
				}

			}
			if (failed) break;

			if ([dataTable respondsToSelector:@selector(addRowWithDataForFieldKeys:error:)]) {
				NSError *rowError = nil;
				if (![dataTable addRowWithDataForFieldKeys:dict error:&rowError]) {
					failed = YES;
					conversionError = rowError ?: [NSError errorWithDomain:[self domain] code:1 userInfo:@{
						NSLocalizedDescriptionKey: NSLocalizedString(@"MySQL row fetch failed.", @"Error when fetching a MySQL result row fails.") }];
					break;
				}
			} else {
				[dataTable addRowWithDataForFieldKeys:dict];
			}
		}
		rowCounter++;
	}
	[dataTable endBulkInsert];
	if (failed || cancelled) {
		if (outError != NULL) {
			*outError = conversionError ?: MADMySQLFetchCancelledError([self domain], nil);
		}
		return NO;
	}
	if (fetchResults != MYSQL_NO_DATA) {
		if (outError != NULL) {
			const char *err = mysql_stmt_error(statement);
			unsigned int code = mysql_stmt_errno(statement);
			NSString *description = err != NULL && err[0] != '\0'
				? [[NSString alloc] initWithUTF8String:err]
				: NSLocalizedString(@"MySQL row fetch failed.", @"Error when fetching a MySQL result row fails.");
			*outError = [NSError errorWithDomain:[self domain] code:(NSInteger)code userInfo:@{
				NSLocalizedDescriptionKey : description,
				NSLocalizedFailureReasonErrorKey : description,
			}];
		}
		return NO;
	}
	return YES;
}

enum enum_field_types bufferTypeForBindingAtPosition(MYSQL_BIND *bindings, int position) {
	MYSQL_BIND binding = bindings[position];
	return binding.buffer_type;
}

char *mySqlTypeForBindingAtPosition(MYSQL_BIND *bindings, int position) {
	MYSQL_BIND binding = bindings[position];
	return mySQLTypeForType(binding.buffer_type);
}

+ (MADDataColumn *)dataColumnForFieldName:(NSString *)fieldName
							   mySqlField:(MYSQL_FIELD)myField NS_RETURNS_RETAINED {

	MADDataColumn *dataColumn = [[MADDataColumn alloc] initWithIdentifier:fieldName];
	dataColumn.fieldName = fieldName;
	dataColumn.nativeType = (int16_t)myField.type;
	dataColumn.dataLength = (int64_t)myField.length;
	// Only DECIMAL/NEWDECIMAL carry a declared scale in the wire metadata.
	// MySQL reports decimals = 31 for FLOAT/DOUBLE as a 31-decimal display hint;
	// treating that as a fixed scale pads every approximate value to 31 places.
	BOOL decimalScale = (myField.type == MYSQL_TYPE_DECIMAL || myField.type == MYSQL_TYPE_NEWDECIMAL);
	dataColumn.dataPercision = decimalScale ? (int32_t)myField.decimals : 0;
	dataColumn.primaryKey = IS_PRI_KEY(myField.flags);
	dataColumn.type = [MADDataTypeMySQL dataTypeForNativeType:myField.type];
	// A TEXT column and a BLOB column share the blob-ish protocol types; the
	// column's charset tells them apart -- binary (63) is a BLOB, anything else
	// is TEXT.  Deciding here, before the cache table is created, replaces the
	// fetch loop's first-row type correction, so a column's type is fixed for
	// every row it binds.  See docs/project/registers/BUGS.md, MADMySQL.
	if (dataColumn.type == MADDataTypeBlob && myField.charsetnr != 63) {
		dataColumn.type = MADDataTypeString;
	}

	return dataColumn;
}

+ (MYSQL_BIND)bindDataForStatement:(MYSQL_STMT *)myStatement andField:(NSUInteger)x {
	MYSQL_BIND binding = {0};
	switch(myStatement->fields[x].type) {
		case MYSQL_TYPE_LONGLONG:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=sizeof(long long);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_LONG:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=sizeof(long);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_SHORT:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=sizeof(short);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_STRING:
		case MYSQL_TYPE_VARCHAR:
		case MYSQL_TYPE_VAR_STRING:
		case MYSQL_TYPE_ENUM:
		case MYSQL_TYPE_SET:
		case MYSQL_TYPE_YEAR:
		case MYSQL_TYPE_GEOMETRY:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=myStatement->fields[x].length;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_TINY_BLOB:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=BUFFER_SIZE_BLOB_TINY;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;

		case MYSQL_TYPE_BLOB:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=BUFFER_SIZE_BLOB;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;

		case MYSQL_TYPE_MEDIUM_BLOB:
		case MYSQL_TYPE_LONG_BLOB:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=BUFFER_SIZE_BLOB * 2;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_TINY:
			binding.buffer_type = myStatement->fields[x].type;
			binding.buffer_length=1;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_DECIMAL:
		case MYSQL_TYPE_NEWDECIMAL:
			binding.buffer_type = MYSQL_TYPE_STRING;
			binding.buffer_length=myStatement->fields[x].length;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;

		case MYSQL_TYPE_INT24:
			binding.buffer_type = MYSQL_TYPE_INT24;
			binding.buffer_length=sizeof(int);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_TIMESTAMP2:
		case MYSQL_TYPE_TIMESTAMP:
			binding.buffer_type = MYSQL_TYPE_STRING;
			binding.buffer_length=myStatement->fields[x].length;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_FLOAT:
			binding.buffer_type = MYSQL_TYPE_FLOAT;
			binding.buffer_length=myStatement->fields[x].length;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_DOUBLE:
			binding.buffer_type = MYSQL_TYPE_DOUBLE;
			binding.buffer_length=myStatement->fields[x].length;
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_DATETIME:
		case MYSQL_TYPE_DATETIME2:
		case MYSQL_TYPE_NEWDATE:
			binding.buffer_type = MYSQL_TYPE_DATETIME;
			binding.buffer_length=sizeof(MYSQL_TIME);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;

		case MYSQL_TYPE_DATE:
			binding.buffer_type = MYSQL_TYPE_DATETIME;
			binding.buffer_length=sizeof(MYSQL_TIME);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;

		case MYSQL_TYPE_TIME:
		case MYSQL_TYPE_TIME2:
			binding.buffer_type = MYSQL_TYPE_DATETIME;
			binding.buffer_length=sizeof(MYSQL_TIME);
			binding.buffer = calloc(1,binding.buffer_length);
			binding.length= calloc(1,sizeof(unsigned long));
			binding.error= calloc(1,sizeof(my_bool));
			binding.is_null= calloc(1,sizeof(my_bool));
			break;
		case MYSQL_TYPE_BIT: {
			// The wire value is a big-endian byte string of ceil(M/8) bytes.  Bind it
			// as a raw byte string sized for that width so a multi-byte payload can
			// never overrun a one-byte buffer; the metadata pre-check refuses widths
			// other than BIT(1) before this binding is built.
			unsigned long bits = myStatement->fields[x].length;
			unsigned long bytes = bits > 0 ? (bits + 7) / 8 : 0;
			if (bytes == 0 || bytes > 8) bytes = 1;
			binding.buffer_type = MYSQL_TYPE_STRING;
			binding.buffer_length = bytes;
			binding.buffer = calloc(1, binding.buffer_length);
			binding.length = calloc(1, sizeof(unsigned long));
			binding.error = calloc(1, sizeof(my_bool));
			binding.is_null = calloc(1, sizeof(my_bool));
		} break;
		case MYSQL_TYPE_NULL:
			// A column that is always NULL, such as the literal in "SELECT NULL". There
			// is no buffer to read, but the server still writes the is_null flag, so the
			// three out-parameters need real storage. They were left uninitialised here
			// and the case fell through into the default assertion below.
			binding.buffer_type = MYSQL_TYPE_NULL;
			binding.buffer_length = 0;
			binding.buffer = NULL;
			binding.length = calloc(1,sizeof(unsigned long));
			binding.error = calloc(1,sizeof(my_bool));
			binding.is_null = calloc(1,sizeof(my_bool));
			break;

		default:
			NSAssert(NO, @"No binding found for type %s.", mySQLTypeForType(binding.buffer_type));
			binding.buffer_type = MYSQL_TYPE_NULL;
			binding.buffer = NULL;
			break;
	}
	return binding;
}

@end
