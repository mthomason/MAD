//
//  MADDataTableObjectEnumerator.m
//  MAD
//
//  Created by Michael Thomason on 4/21/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDataTableObjectEnumerator.h"
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSKeyValueCoding.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSError.h>
#import <Foundation/NSBundle.h>

#import <MADFoundation/MADDataColumn.h>

#import <MADAPI/MADQuery.h>

#import <MADSqlite3/sqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <MADFoundation/madlog.h>

@interface MADDataTableObjectEnumerator ()

	@property (nonatomic, strong) NSDictionary <NSString *, MADDataColumn *> *columns;
	@property (nonatomic, strong) NSArray <NSString *> *columnKeys;

	@property (nonatomic, strong, nullable) MADDatabaseSqlite3 *databaseForQuery;
	@property (nonatomic, strong) NSMutableArray *fastEnumerationObjects;
	@property (nonatomic, readwrite, copy, nullable) NSError *error;

@end

@implementation MADDataTableObjectEnumerator {
	sqlite3_stmt *_statement;
	BOOL _empty;
	BOOL _exhausted;
}

- (void)dealloc {
	[self close];
	[_fastEnumerationObjects removeAllObjects];
}

- (NSError *)errorForCode:(NSInteger)code message:(nullable NSString *)message {
	return [NSError errorWithDomain:NSStringFromClass([self class])
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message ?: @"The cached row could not be read." }];
}

- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query
											  error:(NSError * _Nullable __autoreleasing *)error {
	if (self = [super init]) {

		NSMutableArray *fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.fastEnumerationObjects = fastEnumerationObjects;
		_exhausted = NO;

		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		[database setDatabaseConnection:databaseConnection];
		NSError *openError = nil;
		if (![database openDatabaseReadOnlyWithError: &openError]) {
			if (error != NULL) *error = openError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database could not be opened.", @"Error when the cached row database cannot be opened.")];
			return nil;
		}
		self.databaseForQuery = database;

		_empty = columnKeys.count == 0 || columns.count == 0;
		if (!_empty) {
			self->_statement = NULL;
			NSString *sql = [query getSql:nil];
			if (sql.length == 0) {
				NSError *sqlError = [self errorForCode:-782 message:NSLocalizedString(@"The cached row query produced no SQL.", @"Error when the cached row query has no SQL text.")];
				if (error != NULL) *error = sqlError;
				[self close];
				return nil;
			}
			char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
			int prepareResult = sqlite3_prepare_v2(self.databaseForQuery->_database, queryString, -1, &_statement, NULL);
			if (prepareResult != SQLITE_OK) {
				const char *detail = sqlite3_errmsg(self.databaseForQuery->_database);
				NSError *prepareError = [self errorForCode:-782
					message:[NSString stringWithFormat:@"The cached row query could not be prepared: %s", detail ?: sqlite3_errstr(prepareResult)]];
				sqlite3_free(queryString);
				if (error != NULL) *error = prepareError;
				[self close];
				return nil;
			}
			sqlite3_free(queryString);
		}

		NSArray <NSString *> *retainedColumKeys = [[NSArray alloc] initWithArray:columnKeys];
		self.columnKeys = retainedColumKeys;

		NSDictionary *retainedColumns = [[NSDictionary alloc] initWithDictionary:columns];
		self.columns = retainedColumns;
	}
	return self;
}

- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											 query:(MADQuery *)query {
	return [self initWithDatabaseConnection: databaseConnection
									columns: columns
								 columnKeys: columnKeys
									  query: query
									  error: NULL];
}

- (void)close {
	if (_statement != NULL) {
		sqlite3_finalize(_statement);
		_statement = NULL;
	}
	MADDatabaseSqlite3 *database = self.databaseForQuery;
	if (database != nil) {
		[database closeDatabaseConnectionIfOpen];
		self.databaseForQuery = nil;
	}
}

- (NSArray *)allObjects {
	NSMutableArray *results = [[NSMutableArray alloc] init];
	id object = nil;
	while ((object = [self nextObject]) != nil) {
		[results addObject: object];
	}
	return results;
}

- (id)nextObject {
	if (_empty || _exhausted || _statement == NULL) return nil;
	int stepResult = sqlite3_step(_statement);
	if (stepResult == SQLITE_ROW) {
		return [self currentObject];
	}
	_exhausted = YES;
	if (stepResult != SQLITE_DONE) {
		const char *detail = self.databaseForQuery != nil
			? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
		self.error = [self errorForCode:stepResult
			message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(stepResult)]];
	}
	return nil;
}

- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
								  objects:(id __unsafe_unretained *)stackbuf
									count:(NSUInteger)len {

	NSUInteger i = 0;
	int stepResult;

	if (state->state == 0) {
		state->state = 1;
		state->mutationsPtr = &state->extra[0];
		if (_statement == NULL) return 0;
		sqlite3_reset(_statement);
		_exhausted = NO;
		self.error = nil;
		[self.fastEnumerationObjects removeAllObjects];
	}

	if (state->state != 2) {
		state->itemsPtr = stackbuf;

		[self.fastEnumerationObjects removeAllObjects];

		for (i = 0; i<len; i++) {
			@autoreleasepool {
				stepResult = sqlite3_step(_statement);
				if (stepResult == SQLITE_ROW) {
					id co = [self currentObject];
					if (co) {
						stackbuf[i] = co;
						[self.fastEnumerationObjects addObject:co];
					} else {
						stackbuf[i] = nil;
					}
					co = nil;
				} else if (stepResult == SQLITE_DONE) {
					sqlite3_reset(_statement);
					stackbuf[i] = nil;
					state->state = 2;
					break;
				} else {
					const char *detail = self.databaseForQuery != nil
						? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
					self.error = [self errorForCode:stepResult
						message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(stepResult)]];
					sqlite3_reset(_statement);
					stackbuf[i] = nil;
					state->state = 2;
					break;
				}
			}
		}
	}
	return i;
}

- (__kindof NSObject <NSCopying, NSSecureCoding> *)currentObject {
	//os_log_debug(GetSqlite3Log(), "Getting current object");
	NSMutableDictionary *currentObject = [[NSMutableDictionary alloc] initWithCapacity:_columns.count];
	int columnCount = sqlite3_column_count(_statement);
	int rowidColumn = (int)_columnKeys.count;
	if (rowidColumn >= 0 && rowidColumn < columnCount) {
		// The query projects rowid as the explicit column after the selected keys;
		// read the signed 64-bit value at that validated position before the key
		// fields so a column literally named MADIdentifierROWID keeps its value.
		NSNumber *rowid = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(_statement, rowidColumn)];
		[currentObject setValue:rowid forKey:MADIdentifierROWID];
		rowid = nil;
	}
	int columnCounter = 0;
	for (NSString *key in _columnKeys) {
		@autoreleasepool {
			MADDataColumn *dataColumn = [_columns objectForKey:key];
			__kindof NSObject <NSCopying, NSSecureCoding> *columnValue = [MADDatabaseSqlite3 databaseResultValue:_statement
																									columnNumber:columnCounter
																										dataType:dataColumn.type];
			[currentObject setValue:columnValue forKey:dataColumn.identifier];
			columnCounter++;
		}
	}
	//os_log_debug(GetSqlite3Log(), "Current object: %@", currentObject);
	return currentObject;
}

@end

