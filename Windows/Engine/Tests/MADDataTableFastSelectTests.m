//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDataTableFastSelectTests.m
//  Linux/Tests
//
//  Ported from MADSqlite3Tests/MADDataTableFastSelectTests.m: the MADDataTableFast
//  surface the existing suites do not reach -- the group-key WHERE clause, the
//  read-transaction pair, and -runSelectQuery: (the column-0 select behind the
//  per-page reads).  Everything runs on a real fast table whose cache directory is
//  a per-test temp directory, so the selects connection is a real sqlite3 handle
//  without touching the application's cache.
//
//  The XCTest setUp/tearDown pair is per-test fixture helpers here.
//

#import "MADTestSupport.h"

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADQueryCacheSelectLimitOffset.h>
#import "sqlite3.h"
#include <string.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>


static int MADSelectRawTextCollation(void *context, int lengthA, const void *a, int lengthB, const void *b) {
	(void)context;
	int minLength = lengthA < lengthB ? lengthA : lengthB;
	int cmp = minLength > 0 ? memcmp(a, b, (size_t)minLength) : 0;
	if (cmp != 0) return cmp;
	return lengthA < lengthB ? -1 : (lengthA > lengthB ? 1 : 0);
}

static BOOL MADSelectRawSetTextValue(MADDataTableFast *table, const char *bytes, int length) {
	if (table.rowDatabaseURL.path.UTF8String == NULL) return NO;
	sqlite3 *db = NULL;
	if (sqlite3_open(table.rowDatabaseURL.path.UTF8String, &db) != SQLITE_OK) {
		if (db != NULL) sqlite3_close(db);
		return NO;
	}
	sqlite3_create_collation(db, "MAD_DECIMAL", SQLITE_UTF8, NULL, MADSelectRawTextCollation);
	BOOL inserted = NO;
	char *tableName = NULL;
	char *columnName = NULL;
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' LIMIT 1", -1, &statement, NULL) == SQLITE_OK &&
		sqlite3_step(statement) == SQLITE_ROW) {
		const unsigned char *raw = sqlite3_column_text(statement, 0);
		if (raw != NULL) tableName = sqlite3_mprintf("%s", (const char *)raw);
	}
	sqlite3_finalize(statement);
	statement = NULL;
	if (tableName != NULL) {
		char *pragma = sqlite3_mprintf("PRAGMA table_info(\"%w\");", tableName);
		if (pragma != NULL && sqlite3_prepare_v2(db, pragma, -1, &statement, NULL) == SQLITE_OK &&
			sqlite3_step(statement) == SQLITE_ROW) {
			const unsigned char *raw = sqlite3_column_text(statement, 1);
			if (raw != NULL) columnName = sqlite3_mprintf("%s", (const char *)raw);
		}
		sqlite3_finalize(statement);
		statement = NULL;
		sqlite3_free(pragma);
	}
	if (tableName != NULL && columnName != NULL) {
		char *insert = sqlite3_mprintf("UPDATE \"%w\" SET \"%w\" = ?;", tableName, columnName);
		if (insert != NULL && sqlite3_prepare_v2(db, insert, -1, &statement, NULL) == SQLITE_OK) {
			if (sqlite3_bind_text(statement, 1, bytes, length, SQLITE_TRANSIENT) == SQLITE_OK &&
				sqlite3_step(statement) == SQLITE_DONE) {
				inserted = YES;
			}
		}
		sqlite3_finalize(statement);
		statement = NULL;
		sqlite3_free(insert);
	}
	sqlite3_free(tableName);
	sqlite3_free(columnName);
	sqlite3_close(db);
	return inserted;
}


#pragma mark - Test query

// The smallest query -runSelectQuery: accepts: fixed SQL, no bindings.
@interface MADFlatSelectQuery : MADQuery <MADQueryDataBindingProtocol, MADQueryResultDataTypeProtocol>
@property (nonatomic, strong) NSMutableArray *binaryBindings;
@property (nonatomic, copy) NSString *sql;
@property (nonatomic, assign) MADDataType resultDataType;
@end

@implementation MADFlatSelectQuery
@synthesize binaryBindings = _binaryBindings;
@synthesize sql = _sql;
@synthesize resultDataType = _resultDataType;

- (NSString *)getSql:(NSError * __autoreleasing *)error {
	(void)error;
	return self.sql;
}
@end

#pragma mark - Fixture

static NSURL *MADSelectMakeTempDirectory(void) {
	NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]]
								  isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	return directory;
}

static void MADSelectRemoveTempDirectory(NSURL *directory) {
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static MADDataTableFast *MADSelectFastTable(NSURL *directory) {
	return [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directory];
}

#pragma mark - Group-key WHERE clause

static void testGroupKeysProducePositionalColumnValuePairs(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	table.columnKeys = [@[@"a", @"b"] mutableCopy];
	table.sortDescriptors = [@[[NSSortDescriptor sortDescriptorWithKey:@"a" ascending:YES],
							   [NSSortDescriptor sortDescriptorWithKey:@"b" ascending:YES]] mutableCopy];

	NSArray *groupKeys = @[@"A", @"B"];
	NSArray<NSDictionary *> *clause = [table whereClauseForGroupKeys:groupKeys];

	MAD_PASS(clause.count == (NSUInteger)2, "one clause entry per group key");
	// Each entry pairs the sort descriptor's key with the group key at the same index.
	MAD_PASS_EQUAL(clause[0][MADQueryKeyPredicateColumn], @"a", "the first column");
	MAD_PASS_EQUAL(clause[0][MADQueryKeyPredicateValue], @"A", "the first value");
	MAD_PASS_EQUAL(clause[1][MADQueryKeyPredicateColumn], @"b", "the second column");
	MAD_PASS_EQUAL(clause[1][MADQueryKeyPredicateValue], @"B", "the second value");

	MADSelectRemoveTempDirectory(directory);
}

static void testEmptyGroupKeysProduceAnEmptyClause(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);

	MAD_PASS_EQUAL([table whereClauseForGroupKeys:@[]], @[], "an empty group-key list gives an empty clause");

	MADSelectRemoveTempDirectory(directory);
}

static void testFewerSortDescriptorsThanGroupKeysClipsToTheDescriptors(void) {
	// docs/project/registers/BUGS.md: the loop used to index sortDescriptors by the group-key index and walk
	// off the end of the array.  A group key whose position has no descriptor cannot
	// be named, so its pair is left out (and logged) rather than raised.
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	table.columnKeys = [@[@"a"] mutableCopy];
	table.sortDescriptors = [@[[NSSortDescriptor sortDescriptorWithKey:@"a" ascending:YES]] mutableCopy];

	NSArray *groupKeys = @[@"A", @"B"];
	NSArray<NSDictionary *> *clause = [table whereClauseForGroupKeys:groupKeys];

	MAD_PASS(clause.count == (NSUInteger)1, "only the pair the descriptor can name is built");
	MAD_PASS_EQUAL(clause[0][MADQueryKeyPredicateColumn], @"a", "the named column");
	MAD_PASS_EQUAL(clause[0][MADQueryKeyPredicateValue], @"A", "the paired value");

	MADSelectRemoveTempDirectory(directory);
}

#pragma mark - Read transactions

static void testReadTransactionsWithoutASelectsDatabaseAreANoOp(void) {
	// docs/project/registers/BUGS.md: a delegate-less table has no selects database at all.  The pair used to
	// read self.databaseForSelects->_database and crash on the nil object before its
	// handle guard could run; with nothing to begin or commit, the calls are no-ops.
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:123 fromCache:YES];
	MAD_PASS(table != nil, "the table exists");

	MAD_PASS(table.databaseForSelects == nil, "a delegate-less table has no selects database");
	MAD_NO_THROW([table beginReadTransaction], "beginning with no selects database is a no-op");
	MAD_NO_THROW([table commitReadTransaction], "committing with no selects database is a no-op");
}

static void testReadTransactionsOnADirectoryBackedTable(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);

	MAD_NO_THROW([table beginReadTransaction], "the read transaction begins");
	MAD_NO_THROW([table commitReadTransaction], "the read transaction commits");

	MADSelectRemoveTempDirectory(directory);
}

#pragma mark - runSelectQuery:

static void testRunSelectQueryReturnsTheFirstColumnsValue(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = @"SELECT 255 AS f1";
	query.binaryBindings = [NSMutableArray array];

	NSObject *result = [table runSelectQuery:query];

	MAD_PASS([result isKindOfClass:[NSNumber class]], "the result is a number");
	MAD_PASS_EQUAL(result, @255, "the first column's value comes back");

	MADSelectRemoveTempDirectory(directory);
}

static void testRunSelectQueryYieldsNilWhenTheQueryHasNoRow(void) {
	// The nullable return the header now admits: a query that steps to no row answers
	// nil, not an error object and not a crash.
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = @"SELECT 1 FROM (SELECT 1) WHERE 0";
	query.binaryBindings = [NSMutableArray array];

	MAD_PASS([table runSelectQuery:query] == nil, "a query with no row answers nil");

	MADSelectRemoveTempDirectory(directory);
}

#pragma mark - ORDER BY generation

// The report formatter finds group boundaries by comparing adjacent rows, so the
// cache's ORDER BY has to order a key the way the formatter compares it: text keys
// under the LSASC collation (the defined order, NSString+Comparison.h), everything
// else plainly.  See docs/project/registers/BUGS.md, "The cache's ORDER BY ignores column types".

static void testSelectLimitOffsetWithoutColumnsOrdersPlainly(void) {
	// The constructor cannot consult a column it was not handed; it must fall
	// back to a plain order rather than guess a collation.
	NSSortDescriptor *descriptor = [NSSortDescriptor sortDescriptorWithKey:@"c123" ascending:YES];
	MADQueryCacheSelectLimitOffset *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:@[@"c123"]
																							   tableName:@"t"
																						 sortDescriptors:@[descriptor]
																								   limit:NSNotFound
																								  offset:NSNotFound
																							  dropRowID:NO
																								columns:nil];
	NSString *sql = [query getSql:nil];
	MAD_PASS([sql containsString:@"ORDER BY c123 ASC"], "a column-less ORDER BY is plain ascending");
	MAD_PASS(![sql containsString:@"COLLATE"], "no collation is guessed");
}

static void testSelectLimitOffsetWithATextColumnOrdersWithLSASC(void) {
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"c123"];
	column.type = MADDataTypeString;
	NSSortDescriptor *descriptor = [NSSortDescriptor sortDescriptorWithKey:@"c123" ascending:YES];
	MADQueryCacheSelectLimitOffset *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:@[@"c123"]
																							   tableName:@"t"
																						 sortDescriptors:@[descriptor]
																								   limit:NSNotFound
																								  offset:NSNotFound
																							  dropRowID:NO
																								columns:@{@"c123": column}];
	NSString *sql = [query getSql:nil];
	MAD_PASS([sql containsString:@"ORDER BY c123 COLLATE LSASC ASC"], "a text column orders under LSASC");
}

static void testSelectLimitOffsetWithANumericColumnOrdersPlainly(void) {
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"c123"];
	column.type = MADDataTypeInteger;
	NSSortDescriptor *descriptor = [NSSortDescriptor sortDescriptorWithKey:@"c123" ascending:YES];
	MADQueryCacheSelectLimitOffset *query = [[MADQueryCacheSelectLimitOffset alloc] initWithColumnKeys:@[@"c123"]
																							   tableName:@"t"
																						 sortDescriptors:@[descriptor]
																								   limit:NSNotFound
																								  offset:NSNotFound
																							  dropRowID:NO
																								columns:@{@"c123": column}];
	NSString *sql = [query getSql:nil];
	MAD_PASS([sql containsString:@"ORDER BY c123 ASC"], "a numeric column orders plainly");
	MAD_PASS(![sql containsString:@"COLLATE"], "no collation for numbers");
}

#pragma mark - Sorted enumerator

// One column, rows added out of order, read back through the enumerator the
// report formatter walks.  The order the enumerator yields is what group
// boundaries are detected against.

static NSArray *MADSelectEnumeratedValues(MADDataTableFast *table, NSString *key) {
	NSMutableArray *ordered = [[NSMutableArray alloc] init];
	NSEnumerator *enumerator = [table enumeratorForKeyObjectsSorted];
	for (NSDictionary *row in enumerator) {
		[ordered addObject:row[key]];
	}
	return ordered;
}

static NSArray *MADSelectValuesForColumnType(MADDataType type, NSArray *values) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"field"];
	column.fieldName = column.identifier;
	column.type = type;
	[table addColumn:column];
	for (id value in values) {
		[table addRowWithDataForFieldKeys:@{@"field": value}];
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"field" ascending:YES]]];

	NSArray *ordered = MADSelectEnumeratedValues(table, @"field");
	MADSelectRemoveTempDirectory(directory);
	return ordered;
}

static void testEnumeratorOrdersNumericKeysNumerically(void) {
	NSArray *values = MADSelectValuesForColumnType(MADDataTypeInteger, @[@10, @1, @2]);
	MAD_PASS_EQUAL(values, (@[@1, @2, @10]), "numbers order numerically");
}

static void testEnumeratorOrdersTextKeysCaseInsensitively(void) {
	// "Apple" and "apple" are one key under LSASC on both platforms now: the
	// collation folds case (the defined order, NSString+Comparison.h), so the
	// case variants stay adjacent -- insertion order among equal keys -- and
	// the folded-greater key sorts last.
	NSArray *values = MADSelectValuesForColumnType(MADDataTypeString, @[@"Apple", @"Armadillo", @"apple"]);
	MAD_PASS(values.count == (NSUInteger)3, "all three rows come back");
	MAD_PASS_EQUAL(values[2], @"Armadillo", "the case-insensitively greater key sorts last");
	MAD_PASS([values[0] caseInsensitiveCompare:@"apple"] == NSOrderedSame, "a case variant of apple sorts first");
	MAD_PASS([values[1] caseInsensitiveCompare:@"apple"] == NSOrderedSame, "the other case variant is adjacent to it");
}

#pragma mark - Exact decimal cache storage

static void testDecimalColumnRoundTripsExactValues(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	NSArray *texts = @[
		@"1158.38",
		@"12345678901234567890123456789012345678",
		@"-0.005",
		@"0",
		@"9007199254740992.01",
	];
	for (NSString *text in texts) {
		[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	for (NSUInteger i = 0; i < texts.count; i++) {
		id value = [table objectAtRow:i column:0];
		MAD_PASS([value isKindOfClass:[NSDecimalNumber class]], "the decimal read yields NSDecimalNumber");
		MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), texts[i], "the exact decimal text survives the cache");
	}
	MADSelectRemoveTempDirectory(directory);
}

static void testDecimalColumnSortsNumerically(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"field"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	for (NSString *text in @[@"10", @"2.5", @"-1", @"1.10"]) {
		[table addRowWithDataForFieldKeys:@{@"field": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"field" ascending:YES]]];
	NSMutableArray *ordered = [NSMutableArray array];
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		id value = row[@"field"];
		MAD_PASS([value isKindOfClass:[NSDecimalNumber class]], "the sorted read yields NSDecimalNumber");
		[ordered addObject:MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue])];
	}
	MAD_PASS_EQUAL(ordered, (@[@"-1", @"1.1", @"2.5", @"10"]), "decimal keys order numerically");
	MADSelectRemoveTempDirectory(directory);
}

static MADFlatSelectQuery *MADSelectDecimalAggregateQuery(NSString *sql) {
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = sql;
	query.binaryBindings = [NSMutableArray array];
	query.resultDataType = MADDataTypeDecimal;
	return query;
}

static void testDecimalAggregatesAreExact(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	for (NSString *text in @[@"0.10", @"0.20", @"9007199254740992.01"]) {
		[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	id sum = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", columnKey, tableName])];
	MAD_PASS([sum isKindOfClass:[NSDecimalNumber class]], "SUM yields a decimal");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"9007199254740992.31", "SUM is exact");
	id min = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_min(%@) FROM %@", columnKey, tableName])];
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)min stringValue]), @"0.1", "MIN is exact");
	id max = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_max(%@) FROM %@", columnKey, tableName])];
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)max stringValue]), @"9007199254740992.01", "MAX is exact");
	id avg = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@", columnKey, tableName])];
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"3002399751580330.77", "AVG is exact");
	id empty = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@ WHERE rowid = -1", columnKey, tableName])];
	MAD_PASS_EQUAL(empty, [NSNull null], "an empty decimal SUM is NULL");
	MADSelectRemoveTempDirectory(directory);
}

static void testDecimalGroupKeyEqualityUsesCanonicalValue(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"1158.38"]}];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"2.50"]}];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"amount" ascending:YES]]];
	NSArray *matches = [table objectsForGroupKeys:@[[NSDecimalNumber decimalNumberWithString:@"1158.380"]]];
	MAD_PASS(matches.count == (NSUInteger)1, "the canonical decimal group key matches one row");
	if (matches.count == 1) {
		MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)matches.firstObject[@"amount"] stringValue]), @"1158.38", "the matched decimal is exact");
	}
	NSError *error = nil;
	NSArray *checked = [table objectsForGroupKeys:@[[NSDecimalNumber decimalNumberWithString:@"1158.380"]]
											 error:&error];
	MAD_PASS(error == nil, "the error-reporting group lookup succeeds");
	MAD_PASS(checked.count == (NSUInteger)1, "the error-reporting group lookup returns the row");
	MADSelectRemoveTempDirectory(directory);
}

static void testGroupKeyLookupUsesLSASCCollationForFoldedTextKeys(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *identifier = [[MADDataColumn alloc] initWithIdentifier:@"id"];
	identifier.fieldName = identifier.identifier;
	identifier.type = MADDataTypeInteger;
	MADDataColumn *outer = [[MADDataColumn alloc] initWithIdentifier:@"outer"];
	outer.fieldName = outer.identifier;
	outer.type = MADDataTypeString;
	MADDataColumn *inner = [[MADDataColumn alloc] initWithIdentifier:@"inner"];
	inner.fieldName = inner.identifier;
	inner.type = MADDataTypeString;
	MADDataColumn *amount = [[MADDataColumn alloc] initWithIdentifier:@"amount"];
	amount.fieldName = amount.identifier;
	amount.type = MADDataTypeDecimal;
	[table addColumn:identifier];
	[table addColumn:outer];
	[table addColumn:inner];
	[table addColumn:amount];

	NSArray<NSArray *> *rows = @[
		@[@1, @"A", @"x", @"1.0000"],
		@[@2, @"a", @"X", @"2.0000"],
		@[@3, @"B", @"x", @"4.0000"],
		@[@4, [NSNull null], @"x", @"6.0000"],
		@[@5, @"", @"x", @"8.0000"],
		@[@6, @"Á", @"x", @"10.0000"],
		@[@7, @"á", @"X", @"20.0000"],
	];
	for (NSArray *row in rows) {
		[table addRowWithDataForFieldKeys:@{
			@"id": row[0], @"outer": row[1], @"inner": row[2],
			@"amount": [NSDecimalNumber decimalNumberWithString:row[3]],
		}];
	}
	[table sortUsingDescriptors:@[
		[NSSortDescriptor sortDescriptorWithKey:@"outer" ascending:YES],
		[NSSortDescriptor sortDescriptorWithKey:@"inner" ascending:YES],
	]];
	NSError *error = nil;
	NSArray *folded = [table objectsForGroupKeys:@[@"a", @"x"] error:&error];
	MAD_PASS(error == nil, "the folded lookup reports no error");
	MAD_PASS(folded.count == (NSUInteger)2, "A/x and a/X belong to the displayed group");
	NSArray *accented = [table objectsForGroupKeys:@[@"Á", @"x"] error:&error];
	MAD_PASS(error == nil, "the accent lookup reports no error");
	MAD_PASS(accented.count == (NSUInteger)2, "Á/x and á/X belong to the displayed group");
	NSArray *nullGroup = [table objectsForGroupKeys:@[[NSNull null], @"x"] error:&error];
	MAD_PASS(error == nil, "the null lookup reports no error");
	MAD_PASS(nullGroup.count == (NSUInteger)1, "NULL is its own group");
	MAD_PASS_EQUAL(nullGroup.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"6.0000"], "NULL group carries its row");
	NSArray *emptyGroup = [table objectsForGroupKeys:@[@"", @"x"] error:&error];
	MAD_PASS(error == nil, "the empty lookup reports no error");
	MAD_PASS(emptyGroup.count == (NSUInteger)1, "the empty string is distinct from NULL");
	MAD_PASS_EQUAL(emptyGroup.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"8.0000"], "empty group carries its row");
	MADSelectRemoveTempDirectory(directory);
}

static void testGroupKeyLookupCombinesFoldedTextWithHighPrecisionDecimalKeys(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *identifier = [[MADDataColumn alloc] initWithIdentifier:@"id"];
	identifier.fieldName = identifier.identifier;
	identifier.type = MADDataTypeInteger;
	MADDataColumn *outer = [[MADDataColumn alloc] initWithIdentifier:@"outer"];
	outer.fieldName = outer.identifier;
	outer.type = MADDataTypeString;
	MADDataColumn *price = [[MADDataColumn alloc] initWithIdentifier:@"price"];
	price.fieldName = price.identifier;
	price.type = MADDataTypeDecimal;
	MADDataColumn *amount = [[MADDataColumn alloc] initWithIdentifier:@"amount"];
	amount.fieldName = amount.identifier;
	amount.type = MADDataTypeDecimal;
	[table addColumn:identifier];
	[table addColumn:outer];
	[table addColumn:price];
	[table addColumn:amount];

	NSArray<NSArray *> *rows = @[
		@[@1, @"A", @"12345678901234.5678", @"1.0000"],
		@[@2, @"a", @"12345678901234.5678", @"2.0000"],
		@[@3, @"a", @"12345678901234.5679", @"3.0000"],
		@[@4, @"á", @"12345678901234.5678", @"4.0000"],
		@[@5, @"Á", @"12345678901234.5678", @"5.0000"],
	];
	for (NSArray *row in rows) {
		[table addRowWithDataForFieldKeys:@{
			@"id": row[0], @"outer": row[1],
			@"price": [NSDecimalNumber decimalNumberWithString:row[2]],
			@"amount": [NSDecimalNumber decimalNumberWithString:row[3]],
		}];
	}
	[table sortUsingDescriptors:@[
		[NSSortDescriptor sortDescriptorWithKey:@"outer" ascending:YES],
		[NSSortDescriptor sortDescriptorWithKey:@"price" ascending:YES],
	]];
	NSError *error = nil;
	NSArray *exact = [table objectsForGroupKeys:@[@"a", @"12345678901234.5678"] error:&error];
	MAD_PASS(error == nil, "the exact decimal group lookup reports no error");
	MAD_PASS(exact.count == (NSUInteger)2, "folded A/a at the exact decimal key; the .5679 row stays separate");
	NSArray *accented = [table objectsForGroupKeys:@[@"Á", @"12345678901234.5678"] error:&error];
	MAD_PASS(error == nil, "the accent decimal lookup reports no error");
	MAD_PASS(accented.count == (NSUInteger)2, "folded Á/á at the exact decimal key");
	NSArray *neighbor = [table objectsForGroupKeys:@[@"a", @"12345678901234.5679"] error:&error];
	MAD_PASS(error == nil, "the neighbor lookup reports no error");
	MAD_PASS(neighbor.count == (NSUInteger)1, "the final fractional digit distinguishes the neighbor group");
	MAD_PASS_EQUAL(neighbor.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"3.0000"], "neighbor group carries its row");
	MADSelectRemoveTempDirectory(directory);
}

static void testDecimalAggregateRejectsNonFiniteValue(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	id result = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", columnKey, tableName])];
	MAD_PASS(result == nil, "a non-finite decimal must fail the aggregate, not produce a result");
	MADSelectRemoveTempDirectory(directory);
}

static void testRunSelectQueryErrorDistinguishesEmptyNullZeroAndFailures(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADFlatSelectQuery *(^queryWithSQL)(NSString *) = ^MADFlatSelectQuery *(NSString *sql) {
		MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
		query.sql = sql;
		query.binaryBindings = [NSMutableArray array];
		return query;
	};

	NSError *error = nil;
	id nullValue = [table runSelectQuery:queryWithSQL(@"SELECT NULL") error:&error];
	MAD_PASS(error == nil, "SQL NULL is not a failure");
	MAD_PASS_EQUAL(nullValue, [NSNull null], "SQL NULL is NSNull");

	error = nil;
	id zeroValue = [table runSelectQuery:queryWithSQL(@"SELECT 0") error:&error];
	MAD_PASS(error == nil, "a valid zero is not a failure");
	MAD_PASS_EQUAL(zeroValue, @0, "a valid zero is zero");

	error = nil;
	id emptyValue = [table runSelectQuery:queryWithSQL(@"SELECT 1 WHERE 0") error:&error];
	MAD_PASS(emptyValue == nil, "no row answers nil");
	MAD_PASS(error == nil, "no row is an empty result, not a failure");

	error = nil;
	id prepareFailure = [table runSelectQuery:queryWithSQL(@"SELECT missing_column FROM sqlite_master") error:&error];
	MAD_PASS(prepareFailure == nil, "prepare failure answers nil");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "prepare failure uses the sqlite domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorExecuteFailed, "prepare failure uses ExecuteFailed");
	MAD_PASS(error.localizedFailureReason.length > 0, "prepare failure has a reason");

	MADFlatSelectQuery *bindQuery = queryWithSQL(@"SELECT ?");
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger
																		 fieldIndex:8
																			  value:@1];
	bindQuery.binaryBindings = [NSMutableArray arrayWithObject:binding];
	error = nil;
	id bindFailure = [table runSelectQuery:bindQuery error:&error];
	MAD_PASS(bindFailure == nil, "bind failure answers nil");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "bind failure uses the sqlite domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorExecuteFailed, "bind failure uses ExecuteFailed");
	MAD_PASS(error.localizedFailureReason.length > 0, "bind failure has a reason");

	MADFlatSelectQuery *decimalConversion = queryWithSQL(@"SELECT 'NaN' AS v");
	decimalConversion.resultDataType = MADDataTypeDecimal;
	error = nil;
	id invalidDecimal = [table runSelectQuery:decimalConversion error:&error];
	MAD_PASS(invalidDecimal == nil, "an unrepresentable decimal answers nil");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "unrepresentable decimal uses the sqlite domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "unrepresentable decimal uses ValueUnrepresentable");
	MADSelectRemoveTempDirectory(directory);
}

static void testRunSelectQueryErrorReportsDecimalArithmeticAndValueFailures(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectFastTable(directory);
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	NSString *amountKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	for (NSString *text in @[@"1", @"-15.25", @"-16.25"]) {
		[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	NSError *error = nil;
	id negativeSum = [table runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", amountKey, tableName])
									 error:&error];
	MAD_PASS(error == nil, "the negative exact sum succeeds");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)negativeSum stringValue]), @"-30.5", "negative exact sum is exact");

	MADDataTableFast *overflowTable = [[MADDataTableFast alloc] initWithId:8 cacheDirectory:directory];
	MADDataColumn *overflowColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	overflowColumn.fieldName = overflowColumn.identifier;
	overflowColumn.type = MADDataTypeDecimal;
	[overflowTable addColumn:overflowColumn];
	[overflowTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"99999999999999999999999999999999999999"]}];
	[overflowTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"99999999999999999999999999999999999998"]}];
	error = nil;
	id overflow = [overflowTable runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@",
																				 overflowTable.columnKeys[0], overflowTable.tableName])
										  error:&error];
	MAD_PASS(overflow == nil, "overflow answers nil");
	MAD_PASS(error != nil, "overflow reports an error");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "overflow uses the sqlite domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorExecuteFailed, "overflow uses ExecuteFailed");
	MAD_PASS(error.localizedFailureReason.length > 0, "overflow has a reason");

	MADDataTableFast *nonFiniteTable = [[MADDataTableFast alloc] initWithId:9 cacheDirectory:directory];
	MADDataColumn *nonFiniteColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	nonFiniteColumn.fieldName = nonFiniteColumn.identifier;
	nonFiniteColumn.type = MADDataTypeDecimal;
	[nonFiniteTable addColumn:nonFiniteColumn];
	[nonFiniteTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	error = nil;
	id nonFinite = [nonFiniteTable runSelectQuery:MADSelectDecimalAggregateQuery([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@",
																				  nonFiniteTable.columnKeys[0], nonFiniteTable.tableName])
											error:&error];
	MAD_PASS(nonFinite == nil, "non-finite answers nil");
	MAD_PASS(error != nil, "non-finite reports an error");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "non-finite uses the sqlite domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorExecuteFailed, "non-finite uses ExecuteFailed");
	MAD_PASS(error.localizedFailureReason.length > 0, "non-finite has a reason");
	MADSelectRemoveTempDirectory(directory);
}

static void testNonFiniteValidationFastWalkMatchesEnumerablePath(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *finite = MADSelectFastTable(directory);
	MADDataColumn *amount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	amount.fieldName = amount.identifier;
	amount.type = MADDataTypeDecimal;
	[finite addColumn:amount];
	[finite addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"12.50"]}];
	NSString *detail = nil;
	BOOL incomplete = NO;
	BOOL handled = NO;
	BOOL found = [finite containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	MAD_PASS(handled, "the fast scan handles a SQLite-backed table");
	MAD_PASS(!found, "finite decimal rows pass the fast scan");
	MAD_PASS(detail == nil, "no detail for finite rows");
	MAD_PASS(!incomplete, "the finite scan completes");

	MADDataTableFast *nonfinite = [[MADDataTableFast alloc] initWithId:8 cacheDirectory:directory];
	MADDataColumn *nonfiniteAmount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	nonfiniteAmount.fieldName = nonfiniteAmount.identifier;
	nonfiniteAmount.type = MADDataTypeDecimal;
	[nonfinite addColumn:nonfiniteAmount];
	[nonfinite addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"12.50"]}];
	[nonfinite addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	detail = nil;
	incomplete = NO;
	handled = NO;
	found = [nonfinite containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	MAD_PASS(handled, "the fast scan handles the non-finite table");
	MAD_PASS(found, "the fast scan rejects a non-finite decimal text value");
	MAD_PASS(detail != nil && [detail rangeOfString:@"NaN"].location != NSNotFound, "the detail names the value");
	MAD_PASS(detail != nil && [detail rangeOfString:@"amount"].location != NSNotFound, "the detail names the column");
	MAD_PASS(!incomplete, "a rejected scan is complete");

	MADDataTableFast *nulText = [[MADDataTableFast alloc] initWithId:9 cacheDirectory:directory];
	MADDataColumn *nulAmount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	nulAmount.fieldName = nulAmount.identifier;
	nulAmount.type = MADDataTypeDecimal;
	[nulText addColumn:nulAmount];
	[nulText addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"12.50"]}];
	MAD_PASS(MADSelectRawSetTextValue(nulText, "12\0NaN", 6), "the raw embedded-NUL row updates");
	detail = nil;
	incomplete = NO;
	handled = NO;
	found = [nulText containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	MAD_PASS(handled, "the fast scan handles the embedded-NUL table");
	MAD_PASS(!found, "bytes after an embedded NUL are not part of the value");
	MAD_PASS(detail == nil, "an embedded-NUL text value is not reported as non-finite");
	MAD_PASS(!incomplete, "the embedded-NUL scan is complete");
	MADSelectRemoveTempDirectory(directory);
}


#pragma mark - Row identifiers

// Rewrites one row's SQLite rowid through a bound statement so the tests can
// exercise ordinary, sparse, 32-bit-boundary and signed-extreme ids.
static BOOL MADSelectUpdateRowID(MADDataTableFast *table, sqlite3_int64 oldRowID, sqlite3_int64 newRowID) {
	if (table.rowDatabaseURL.path.UTF8String == NULL) return NO;
	sqlite3 *database = NULL;
	if (sqlite3_open(table.rowDatabaseURL.path.UTF8String, &database) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	BOOL updated = NO;
	sqlite3_stmt *statement = NULL;
	NSString *sql = [NSString stringWithFormat:@"UPDATE \"%@\" SET rowid = ? WHERE rowid = ?;", table.tableName];
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK) {
		if (sqlite3_bind_int64(statement, 1, newRowID) == SQLITE_OK &&
			sqlite3_bind_int64(statement, 2, oldRowID) == SQLITE_OK &&
			sqlite3_step(statement) == SQLITE_DONE) {
			updated = sqlite3_changes(database) == 1;
		}
	}
	sqlite3_finalize(statement);
	sqlite3_close(database);
	return updated;
}

static MADDataTableFast *MADSelectRowIDTable(NSURL *directory, NSUInteger tableId,
										   NSArray<NSString *> *names, NSArray<NSArray *> *rows) {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tableId cacheDirectory:directory];
	for (NSString *name in names) {
		MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:name];
		column.fieldName = name;
		column.type = MADDataTypeString;
		column.primaryKey = NO;
		column.notNull = NO;
		[table addColumn:column];
	}
	[table beginBulkInsert];
	for (NSArray *row in rows) {
		NSMutableDictionary *values = [NSMutableDictionary dictionaryWithCapacity:names.count];
		for (NSUInteger index = 0; index < names.count; index++) {
			values[names[index]] = row[index];
		}
		[table addRowWithDataForFieldKeys:values];
	}
	[table endBulkInsert];
	return table;
}

static void testRowIDReadsReturnExactSigned64BitValues(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectRowIDTable(directory, 301, @[@"name", @"note"], @[
		@[@"Alice", @"one"], @[@"Bob", @"two"], @[@"Cy", @"three"], @[@"Dee", @"four"],
	]);
	NSArray<NSNumber *> *rowIDs = @[
		[NSNumber numberWithLongLong:1LL],
		[NSNumber numberWithLongLong:2147483648LL],
		[NSNumber numberWithLongLong:9007199254740993LL],
		[NSNumber numberWithLongLong:9223372036854775807LL],
	];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		MAD_PASS(MADSelectUpdateRowID(table, (sqlite3_int64)(index + 1), rowIDs[index].longLongValue), "rowid update %lu", (unsigned long)index);
	}
	NSArray<NSString *> *names = @[@"Alice", @"Bob", @"Cy", @"Dee"];
	NSArray<NSString *> *notes = @[@"one", @"two", @"three", @"four"];
	for (NSUInteger iteration = 0; iteration < 2; iteration++) {
		for (NSUInteger index = 0; index < rowIDs.count; index++) {
			NSNumber *rowID = rowIDs[index];
			NSUInteger unsignedRowID = (NSUInteger)rowID.longLongValue;
			NSError *error = nil;
			NSDictionary *cell = [table dataForRow:unsignedRowID column:@"name" error:&error];
			MAD_PASS(error == nil, "single-column read has no error");
			MAD_PASS_EQUAL(cell[@"name"], names[index], "single-column value preserved");
			MAD_PASS([cell[MADIdentifierROWID] isEqual:rowID], "single-column ROWID is exact");
			MAD_PASS(cell.count == (NSUInteger)2, "single-column row has two keys");
			error = nil;
			NSDictionary *row = [table dataForRow:unsignedRowID error:&error];
			MAD_PASS(error == nil, "whole-row read has no error");
			MAD_PASS_EQUAL(row[@"name"], names[index], "whole-row name preserved");
			MAD_PASS_EQUAL(row[@"note"], notes[index], "whole-row note preserved");
			MAD_PASS([row[MADIdentifierROWID] isEqual:rowID], "whole-row ROWID is exact");
			MAD_PASS(row.count == (NSUInteger)3, "whole row has three keys");
		}
	}
	NSUInteger index = 0;
	for (NSDictionary *row in [table objectEnumerator]) {
		MAD_PASS_EQUAL(row[@"name"], names[index], "enumerator name preserved");
		MAD_PASS([row[MADIdentifierROWID] isEqual:rowIDs[index]], "enumerator ROWID is exact");
		index++;
	}
	MAD_PASS(index == (NSUInteger)4, "enumerator yields every row");
	index = 0;
	for (NSDictionary *row in [table enumeratorForAllObjectsSorted]) {
		MAD_PASS_EQUAL(row[@"name"], names[index], "sorted enumerator name preserved");
		MAD_PASS([row[MADIdentifierROWID] isEqual:rowIDs[index]], "sorted enumerator ROWID is exact");
		index++;
	}
	MAD_PASS(index == (NSUInteger)4, "sorted enumerator yields every row");
	NSMutableSet *enumerated = [NSMutableSet set];
	for (NSNumber *rowID in [table enumeratorForAllObjectsSortedRowIdOnly]) {
		[enumerated addObject:rowID];
	}
	MAD_PASS([enumerated isEqual:[NSSet setWithArray:rowIDs]], "rowid-only enumerator yields exact ids");
	for (NSUInteger position = 0; position < rowIDs.count; position++) {
		NSDictionary *row = [table objectAtRow:position];
		MAD_PASS_EQUAL(row[@"name"], names[position], "positional row name");
		MAD_PASS([row[MADIdentifierROWID] isEqual:rowIDs[position]], "positional row ROWID is exact");
		MAD_PASS_EQUAL([table objectAtRow:position column:0], names[position], "positional column value");
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO]]];
	NSArray<NSString *> *reversedNames = @[@"Dee", @"Cy", @"Bob", @"Alice"];
	NSArray<NSNumber *> *reversedRowIDs = @[rowIDs[3], rowIDs[2], rowIDs[1], rowIDs[0]];
	index = 0;
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		MAD_PASS_EQUAL(row[@"name"], reversedNames[index], "reordered row name");
		MAD_PASS([row[MADIdentifierROWID] isEqual:reversedRowIDs[index]], "reordered row ROWID is exact");
		index++;
	}
	MAD_PASS(index == (NSUInteger)4, "reordered enumerator yields every row");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @"Dee", "reordered positional read");
	NSError *error = nil;
	NSArray<NSDictionary *> *groupRows = [table objectsForGroupKeys:@[@"Cy"] error:&error];
	MAD_PASS(error == nil, "group lookup has no error");
	MAD_PASS(groupRows.count == (NSUInteger)1, "group lookup returns one row");
	MAD_PASS_EQUAL(groupRows.firstObject[@"name"], @"Cy", "group lookup value");
	MAD_PASS([groupRows.firstObject[MADIdentifierROWID] isEqual:rowIDs[2]], "group lookup ROWID is exact");
	error = nil;
	MAD_PASS([table dataForRow:(NSUInteger)9007199254740992ULL error:&error] == nil && error == nil, "missing row is nil without error");
	error = nil;
	MAD_PASS([table dataForRow:(NSUInteger)9007199254740992ULL column:@"name" error:&error] == nil && error == nil, "missing cell is nil without error");
	MADSelectRemoveTempDirectory(directory);
}

static void testRowIDReadsPreserveSignedBoundariesAndNegativeIDs(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectRowIDTable(directory, 302, @[@"name", @"note"], @[
		@[@"A", @"1"], @[@"B", @"2"], @[@"C", @"3"], @[@"D", @"4"], @[@"E", @"5"], @[@"F", @"6"],
	]);
	NSArray<NSNumber *> *rowIDs = @[
		[NSNumber numberWithLongLong:-2147483649LL],
		[NSNumber numberWithLongLong:-2147483648LL],
		[NSNumber numberWithLongLong:2147483647LL],
		[NSNumber numberWithLongLong:4294967295LL],
		[NSNumber numberWithLongLong:LLONG_MIN],
		[NSNumber numberWithLongLong:LLONG_MAX],
	];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		MAD_PASS(MADSelectUpdateRowID(table, (sqlite3_int64)(index + 1), rowIDs[index].longLongValue), "negative/boundary rowid update %lu", (unsigned long)index);
	}
	NSMutableSet *enumerated = [NSMutableSet set];
	for (NSNumber *rowID in [table enumeratorForAllObjectsSortedRowIdOnly]) {
		[enumerated addObject:rowID];
	}
	MAD_PASS([enumerated isEqual:[NSSet setWithArray:rowIDs]], "rowid-only enumerator yields signed boundaries");
	NSArray<NSString *> *names = @[@"A", @"B", @"C", @"D", @"E", @"F"];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		NSNumber *rowID = rowIDs[index];
		NSUInteger unsignedRowID = (NSUInteger)rowID.longLongValue;
		NSError *error = nil;
		NSDictionary *cell = [table dataForRow:unsignedRowID column:@"name" error:&error];
		MAD_PASS(error == nil, "boundary single-column read has no error");
		MAD_PASS_EQUAL(cell[@"name"], names[index], "boundary cell value");
		MAD_PASS([cell[MADIdentifierROWID] isEqual:rowID], "boundary cell ROWID");
		error = nil;
		NSDictionary *row = [table dataForRow:unsignedRowID error:&error];
		MAD_PASS(error == nil, "boundary whole-row read has no error");
		MAD_PASS_EQUAL(row[@"name"], names[index], "boundary row value");
		MAD_PASS([row[MADIdentifierROWID] isEqual:rowID], "boundary row ROWID");
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO]]];
	NSError *error = nil;
	NSArray<NSDictionary *> *groupRows = [table objectsForGroupKeys:@[@"E"] error:&error];
	MAD_PASS(error == nil && groupRows.count == (NSUInteger)1, "negative-extreme group lookup");
	MAD_PASS([groupRows.firstObject[MADIdentifierROWID] isEqual:[NSNumber numberWithLongLong:LLONG_MIN]], "group lookup preserves LLONG_MIN");
	MADSelectRemoveTempDirectory(directory);
}

static void testRowIDReadsPreserveNullErrorAndRepeatedReadSemantics(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	MADDataTableFast *table = MADSelectRowIDTable(directory, 303, @[@"name", @"note"], @[
		@[[NSNull null], @"null-name"], @[@"Bob", [NSNull null]],
	]);
	MAD_PASS(MADSelectUpdateRowID(table, 1, 9007199254740993LL), "sparse rowid update");
	NSError *error = nil;
	NSDictionary *cell = [table dataForRow:(NSUInteger)9007199254740993ULL column:@"name" error:&error];
	MAD_PASS(error == nil, "NULL cell read has no error");
	MAD_PASS(cell[@"name"] == [NSNull null], "NULL cell value preserved");
	MAD_PASS([cell[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "NULL cell ROWID exact");
	NSDictionary *row = [table dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	MAD_PASS(error == nil && row[@"name"] == [NSNull null], "NULL full-row value preserved");
	MAD_PASS_EQUAL(row[@"note"], @"null-name", "full-row sibling preserved");
	MAD_PASS([row[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "NULL full-row ROWID exact");
	NSDictionary *secondRow = [table dataForRow:2 error:&error];
	MAD_PASS(error == nil && secondRow[@"note"] == [NSNull null], "second row NULL preserved");
	MAD_PASS([secondRow[MADIdentifierROWID] isEqual:@2], "second row ROWID exact");
	error = nil;
	MAD_PASS([table dataForRow:77 error:&error] == nil && error == nil, "miss between reads is nil without error");
	error = nil;
	NSDictionary *repeat = [table dataForRow:(NSUInteger)9007199254740993ULL column:@"note" error:&error];
	MAD_PASS(error == nil, "repeat read has no error");
	MAD_PASS_EQUAL(repeat[@"note"], @"null-name", "repeat read value");
	MAD_PASS([repeat[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "repeat read ROWID exact");
	error = nil;
	MAD_PASS([table dataForRow:1 column:@"no-such-column" error:&error] == nil && error.code == (NSInteger)8927, "unknown column reports the existing error");
	error = nil;
	MAD_PASS([table dataForRow:77 column:@"name" error:&error] == nil && error == nil, "missing cell is nil without error");
	MADSelectRemoveTempDirectory(directory);
}

static void testRowIDReadsDoNotConfuseRowidLikeColumnNames(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSArray<NSString *> *names = @[@"rowid", @"oid", @"_rowid_", @"RowId", @"row_id", @"rowid_value"];
	NSMutableArray *values = [NSMutableArray array];
	for (NSString *name in names) [values addObject:[@"value-" stringByAppendingString:name]];
	MADDataTableFast *table = MADSelectRowIDTable(directory, 304, names, @[values]);
	MAD_PASS(MADSelectUpdateRowID(table, 1, 9007199254740993LL), "rowid-like table rowid update");
	NSError *error = nil;
	NSDictionary *row = [table dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	MAD_PASS(error == nil, "rowid-like row read has no error");
	MAD_PASS([row[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "rowid-like row still returns true ROWID");
	for (NSString *name in names) {
		MAD_PASS_EQUAL(row[name], [@"value-" stringByAppendingString:name], "rowid-like field preserved");
		NSDictionary *cell = [table dataForRow:(NSUInteger)9007199254740993ULL column:name error:&error];
		MAD_PASS(error == nil, "rowid-like cell read has no error");
		MAD_PASS_EQUAL(cell[name], [@"value-" stringByAppendingString:name], "rowid-like cell preserved");
		MAD_PASS([cell[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "rowid-like cell ROWID exact");
	}
	NSDictionary *enumerated = [[table objectEnumerator] nextObject];
	MAD_PASS([enumerated[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "rowid-like enumerator ROWID exact");
	for (NSString *name in names) {
		MAD_PASS_EQUAL(enumerated[name], [@"value-" stringByAppendingString:name], "rowid-like enumerator field preserved");
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"oid" ascending:YES]]];
	NSDictionary *groupRow = [table objectsForGroupKeys:@[@"value-oid"] error:&error].firstObject;
	MAD_PASS(error == nil && groupRow != nil, "rowid-like group lookup succeeds");
	MAD_PASS_EQUAL(groupRow[@"oid"], @"value-oid", "rowid-like group field preserved");
	MAD_PASS([groupRow[MADIdentifierROWID] isEqual:@(9007199254740993LL)], "rowid-like group ROWID exact");

	MADDataTableFast *colliding = MADSelectRowIDTable(directory, 305, @[@"ROWID", @"other"], @[@[@"field-value", @"other-value"]]);
	MAD_PASS(MADSelectUpdateRowID(colliding, 1, 9007199254740993LL), "colliding table rowid update");
	NSDictionary *collidingRow = [colliding dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	MAD_PASS(error == nil && [collidingRow[@"ROWID"] isEqual:@"field-value"], "exact ROWID column value is preserved");
	MAD_PASS_EQUAL(collidingRow[@"other"], @"other-value", "sibling column preserved");
	NSDictionary *collidingCell = [colliding dataForRow:(NSUInteger)9007199254740993ULL column:@"ROWID" error:&error];
	MAD_PASS(error == nil && [collidingCell[@"ROWID"] isEqual:@"field-value"], "exact ROWID column cell value is preserved");
	MADSelectRemoveTempDirectory(directory);
}

#pragma mark - Exact value policy on the optimized and reference paths

@interface MADFastTestOversizedData : NSData
@end
@implementation MADFastTestOversizedData
+ (id)allocWithZone:(NSZone *)zone { return NSAllocateObject(self, 0, zone); }
- (id)init { return self; }
- (NSUInteger)length { return (NSUInteger)INT_MAX + (NSUInteger)1; }
- (const void *)bytes { return NULL; }
- (void)getBytes:(void *)buffer length:(NSUInteger)length { (void)buffer; (void)length; }
@end

static MADDataTableFast *MADExactSingleColumnTable(NSURL *directory, NSUInteger tableId,
												   MADDataType type, NSString *name) {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tableId cacheDirectory:directory];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:name];
	column.fieldName = column.identifier;
	column.type = type;
	column.primaryKey = NO;
	column.notNull = NO;
	[table addColumn:column];
	return table;
}

static NSDictionary *MADExactRawColumn(MADDataTableFast *table, NSUInteger row) {
	NSDictionary *result = @{};
	sqlite3 *database = NULL;
	if (table.rowDatabaseURL.path.UTF8String == NULL ||
		sqlite3_open(table.rowDatabaseURL.path.UTF8String, &database) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return result;
	}
	NSString *sql = [NSString stringWithFormat:@"SELECT \"%@\" FROM \"%@\" ORDER BY rowid LIMIT 1 OFFSET %lu;",
		table.columnKeys[0], table.tableName, (unsigned long)row];
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK &&
		sqlite3_step(statement) == SQLITE_ROW) {
		int storage = sqlite3_column_type(statement, 0);
		NSMutableDictionary *info = [NSMutableDictionary dictionary];
		info[@"storage"] = @(storage);
		if (storage == SQLITE_INTEGER) {
			info[@"integer"] = @(sqlite3_column_int64(statement, 0));
		} else if (storage == SQLITE_FLOAT) {
			info[@"double"] = @(sqlite3_column_double(statement, 0));
		} else if (storage == SQLITE3_TEXT) {
			const unsigned char *bytes = sqlite3_column_text(statement, 0);
			int length = sqlite3_column_bytes(statement, 0);
			info[@"bytes"] = (bytes != NULL && length > 0)
				? [NSData dataWithBytes:bytes length:(NSUInteger)length] : [NSData data];
		} else if (storage == SQLITE_BLOB) {
			const void *bytes = sqlite3_column_blob(statement, 0);
			int length = sqlite3_column_bytes(statement, 0);
			info[@"bytes"] = (bytes != NULL && length > 0)
				? [NSData dataWithBytes:bytes length:(NSUInteger)length] : [NSData data];
		}
		result = info;
	}
	if (statement != NULL) sqlite3_finalize(statement);
	sqlite3_close(database);
	return result;
}

static void testExactValueNonFiniteFloatingRefused(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSUInteger tableId = 100;
	NSArray<NSNumber *> *types = @[@(MADDataTypeDouble), @(MADDataTypeFloat), @(MADDataTypeNumber)];
	NSArray<NSNumber *> *nonFinite = @[
		[NSNumber numberWithDouble:NAN],
		[NSNumber numberWithDouble:INFINITY],
		[NSNumber numberWithDouble:-INFINITY],
	];
	for (NSNumber *boxedType in types) {
		MADDataType type = (MADDataType)boxedType.integerValue;
		for (NSNumber *bulkBox in @[@YES, @NO]) {
			BOOL bulk = bulkBox.boolValue;
			MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, type, @"value");
			if (bulk) [table beginBulkInsert];
			for (NSNumber *value in nonFinite) {
				NSError *error = nil;
				MAD_PASS(![table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
						 "non-finite floating value is refused");
				MAD_PASS(error != nil, "non-finite refusal carries an error");
				MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "non-finite error domain");
				MAD_PASS(error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "non-finite error code");
				NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
				MAD_PASS_EQUAL(underlying.domain, MADDatabaseDataBindingErrorDomain,
							   "non-finite underlying binding domain");
				MAD_PASS(underlying.code == MADDatabaseDataBindingErrorUnrepresentableFloatingValue,
						 "non-finite underlying binding code");
				MAD_PASS(table.numberOfRows == (NSUInteger)0, "refused non-finite row is not counted");
				MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type
																						fieldIndex:0 value:value];
				MAD_PASS(binding.error != nil, "reference binding refuses non-finite");
				MAD_PASS(binding.value == nil, "a rejected non-finite value is never SQL NULL");
			}
			if (bulk) [table endBulkInsert];
			MAD_PASS(table.numberOfRows == (NSUInteger)0, "non-finite table stays empty");
			MAD_PASS_EQUAL(MADExactRawColumn(table, 0), @{}, "no non-finite row reaches SQLite");
		}
	}
	MADSelectRemoveTempDirectory(directory);
}

static void testExactValueFloatingNegativeZeroRefusedAndOrdinaryFloatsPreserved(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSArray<NSNumber *> *values = @[
		[NSNumber numberWithDouble:0.0],
		[NSNumber numberWithDouble:1.25],
		[NSNumber numberWithDouble:-2.5],
	];
	NSNumber *negativeZero = [NSNumber numberWithDouble:-0.0];
	MAD_PASS(signbit(negativeZero.doubleValue), "negative-zero fixture carries its sign");
	NSUInteger tableId = 120;
	NSArray<NSNumber *> *types = @[@(MADDataTypeDouble), @(MADDataTypeFloat), @(MADDataTypeNumber)];
	for (NSNumber *boxedType in types) {
		MADDataType type = (MADDataType)boxedType.integerValue;
		for (NSNumber *bulkBox in @[@YES, @NO]) {
			BOOL bulk = bulkBox.boolValue;
			MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, type, @"value");
			if (bulk) [table beginBulkInsert];
			for (NSNumber *value in values) {
				NSError *error = nil;
				MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
						 "ordinary finite float is accepted");
			}
			NSError *error = nil;
			MAD_PASS(![table addRowWithDataForFieldKeys:@{@"value": negativeZero} error:&error],
					 "negative zero must not be normalized silently");
			MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "negative-zero error domain");
			MAD_PASS(error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "negative-zero error code");
			NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
			MAD_PASS_EQUAL(underlying.domain, MADDatabaseDataBindingErrorDomain,
						   "negative-zero underlying binding domain");
			MAD_PASS(underlying.code == MADDatabaseDataBindingErrorUnrepresentableFloatingValue,
					 "negative-zero underlying binding code");
			MAD_PASS_EQUAL(underlying.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @1,
						   "rejected row keeps column attribution");
			MAD_PASS(table.numberOfRows == values.count, "rejected row must not be counted");
			NSError *recoveryError = nil;
			MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": [NSNumber numberWithDouble:-3.5]}
												error:&recoveryError],
					 "statement recovers after refusal");
			if (bulk) [table endBulkInsert];
			MAD_PASS(table.numberOfRows == values.count + 1, "accepted rows plus recovery row are retained");
			NSArray<NSNumber *> *expected = [values arrayByAddingObject:[NSNumber numberWithDouble:-3.5]];
			for (NSUInteger index = 0; index < expected.count; index++) {
				NSNumber *read = [table objectAtRow:index column:0];
				MAD_PASS([read isKindOfClass:[NSNumber class]], "ordinary float reads back as a number");
				MAD_PASS(read.doubleValue == expected[index].doubleValue, "ordinary float value round-trips");
				if (expected[index].doubleValue == 0.0) {
					MAD_PASS(!signbit(read.doubleValue), "positive zero keeps positive sign");
				}
				NSDictionary *raw = MADExactRawColumn(table, index);
				int expectedStorage = (type == MADDataTypeNumber && expected[index].doubleValue == 0.0)
					? SQLITE_INTEGER : SQLITE_FLOAT;
				MAD_PASS_EQUAL(raw[@"storage"], @(expectedStorage), "ordinary float storage class");
				if (expectedStorage == SQLITE_FLOAT) {
					MAD_PASS([raw[@"double"] doubleValue] == expected[index].doubleValue,
							 "ordinary float stored value");
				} else {
					MAD_PASS_EQUAL(raw[@"integer"], @0, "NUMERIC zero is stored as integer zero");
				}
			}
			MAD_PASS_EQUAL(MADExactRawColumn(table, expected.count), @{},
						   "refused negative-zero row is absent");
		}
	}
	MADSelectRemoveTempDirectory(directory);
}

static void testExactValueIntegerPathsRejectFractionsLimitsAndUnsignedOverflow(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSArray *accepted = @[
		@0, @-1, @1,
		[NSNumber numberWithLongLong:LLONG_MAX],
		[NSNumber numberWithLongLong:LLONG_MIN],
		[NSNumber numberWithUnsignedLongLong:(unsigned long long)LLONG_MAX],
		[NSNumber numberWithDouble:2.0],
		[NSDecimalNumber decimalNumberWithString:@"42"],
		[NSDecimalNumber decimalNumberWithString:@"9007199254740993"],
		@"42",
		@"  -42.00 ",
	];
	NSArray<NSNumber *> *acceptedValues = @[
		@0, @-1, @1, @(LLONG_MAX), @(LLONG_MIN), @(LLONG_MAX), @2,
		@42, @9007199254740993LL, @42, @-42,
	];
	NSArray *rejected = @[
		[NSNumber numberWithDouble:1.5],
		@1.5,
		[NSNumber numberWithUnsignedLongLong:UINT64_MAX],
		[NSNumber numberWithUnsignedLongLong:(unsigned long long)LLONG_MAX + 1ULL],
		[NSNumber numberWithDouble:9223372036854775808.0],
		[NSNumber numberWithDouble:NAN],
		[NSNumber numberWithDouble:INFINITY],
		[NSDecimalNumber decimalNumberWithString:@"1.5"],
		[NSDecimalNumber decimalNumberWithString:@"9007199254740993.5"],
		@"not-a-number",
		@"42x",
	];
	NSUInteger tableId = 140;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, MADDataTypeInteger, @"value");
		if (bulk) [table beginBulkInsert];
		for (NSUInteger index = 0; index < accepted.count; index++) {
			NSError *error = nil;
			MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": accepted[index]} error:&error],
					 "accepted exact integer value is stored: %s",
					 [[error description] UTF8String] ?: "");
			MAD_PASS(error == nil, "accepted integer leaves no error");
		}
		for (id value in rejected) {
			NSError *error = nil;
			MAD_PASS(![table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
					 "rejected integer value must not convert");
			MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "integer refusal error domain");
			MAD_PASS(error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "integer refusal error code");
			NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
			MAD_PASS_EQUAL(underlying.domain, MADDatabaseDataBindingErrorDomain,
						   "integer refusal underlying domain");
			MAD_PASS(underlying.code == MADDatabaseDataBindingErrorUnrepresentableIntegerValue,
					 "integer refusal underlying code");
			MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger
																					fieldIndex:0 value:value];
			MAD_PASS(binding.error != nil, "reference binding refuses integer value");
			MAD_PASS(binding.value == nil, "reference binding returns no value for refusal");
		}
		if (bulk) [table endBulkInsert];
		MAD_PASS(table.numberOfRows == accepted.count, "accepted integer count is retained");
		for (NSUInteger index = 0; index < accepted.count; index++) {
			MAD_PASS([[table objectAtRow:index column:0] longLongValue] == acceptedValues[index].longLongValue,
					 "accepted integer round-trips at its index");
			NSDictionary *raw = MADExactRawColumn(table, index);
			MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE_INTEGER), "integer storage class");
			MAD_PASS_EQUAL(raw[@"integer"], acceptedValues[index], "integer stored value");
		}
	}
	MADSelectRemoveTempDirectory(directory);
}

static void testExactValueTextPathsPreserveEmbeddedNulUnicodeEmptyAndNull(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSArray *values = @[@"A\0B", @"café 😀 漢字", @"", [NSNull null], @"A\0B"];
	NSArray<NSData *> *expectedBytes = @[
		[@"A\0B" dataUsingEncoding:NSUTF8StringEncoding],
		[@"café 😀 漢字" dataUsingEncoding:NSUTF8StringEncoding],
		[NSData data],
		[NSData data],
		[@"A\0B" dataUsingEncoding:NSUTF8StringEncoding],
	];
	MAD_PASS(expectedBytes[0].length == (NSUInteger)3, "fixture text bytes include embedded NUL");
	NSUInteger tableId = 160;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, MADDataTypeString, @"value");
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
					 "text value is accepted: %s", [[error description] UTF8String] ?: "");
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < values.count; index++) {
			id read = [table objectAtRow:index column:0];
			MAD_PASS_EQUAL(read, values[index], "text value round-trips");
			NSDictionary *raw = MADExactRawColumn(table, index);
			if ([values[index] isKindOfClass:[NSNull class]]) {
				MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE_NULL), "NULL text storage class");
			} else {
				MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE3_TEXT), "text storage class");
				MAD_PASS_EQUAL(raw[@"bytes"], expectedBytes[index], "stored text bytes are exact");
			}
		}
	}
	MADSelectRemoveTempDirectory(directory);
}

static void testExactValueBlobPathsDistinguishEmptyZeroByteAndNull(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSData *emptyWithNullPointer = [[NSData alloc] initWithBytes:NULL length:0];
	uint8_t bytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	NSData *zeroByteBlob = [NSData dataWithBytes:bytes length:sizeof(bytes)];
	NSData *emptyWithPointer = [NSData dataWithBytes:"" length:0];
	NSArray *values = @[emptyWithNullPointer ?: [NSData data], zeroByteBlob, [NSNull null], emptyWithPointer];
	NSUInteger tableId = 180;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, MADDataTypeBlob, @"value");
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
					 "blob value is accepted: %s", [[error description] UTF8String] ?: "");
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < values.count; index++) {
			id read = [table objectAtRow:index column:0];
			MAD_PASS_EQUAL(read, values[index], "blob value round-trips");
			NSDictionary *raw = MADExactRawColumn(table, index);
			if ([values[index] isKindOfClass:[NSNull class]]) {
				MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE_NULL), "NULL blob storage class");
			} else {
				MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE_BLOB), "blob storage class");
				MAD_PASS_EQUAL(raw[@"bytes"], values[index], "stored blob bytes are exact");
			}
		}
	}
	MADDataTableFast *oversized = MADExactSingleColumnTable(directory, tableId++, MADDataTypeBlob, @"value");
	NSError *error = nil;
	MAD_PASS(![oversized addRowWithDataForFieldKeys:@{@"value": [[MADFastTestOversizedData alloc] init]} error:&error],
			 "oversized blob is refused before narrowing");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "oversized blob error domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "oversized blob error code");
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	MAD_PASS_EQUAL(underlying.domain, MADDatabaseDataBindingErrorDomain, "oversized blob underlying domain");
	MAD_PASS(underlying.code == MADDatabaseDataBindingErrorUnrepresentableBlobValue,
			 "oversized blob underlying code");
	MAD_PASS(oversized.numberOfRows == (NSUInteger)0, "oversized blob row is not counted");
	MADSelectRemoveTempDirectory(directory);
}

static void testExactValueDecimalPathsPreserveExactAndScaleSensitiveValues(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	id decimal105 = [NSDecimalNumber decimalNumberWithString:@"0.005"];
	id decimal101 = [NSDecimalNumber decimalNumberWithString:@"0.01"];
	id wide = [NSDecimalNumber decimalNumberWithString:@"12345678901234567890123456789012345678"];
	NSArray *values = @[
		decimal105,
		[NSDecimalNumber decimalNumberWithString:@"9007199254740992.01"],
		wide,
		@"-0.00000000000000000000000000000000000001",
		@"  +001158.3800 ",
		@42,
		@"0.10",
		decimal101,
		@1.5,
	];
	NSArray<NSString *> *expected = @[
		@"0.005",
		@"9007199254740992.01",
		@"12345678901234567890123456789012345678",
		@"-0.00000000000000000000000000000000000001",
		@"1158.38",
		@"42",
		@"0.1",
		@"0.01",
		@"1.5",
	];
	NSUInteger tableId = 200;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = MADExactSingleColumnTable(directory, tableId++, MADDataTypeDecimal, @"value");
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			MAD_PASS([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
					 "decimal value is accepted: %s", [[error description] UTF8String] ?: "");
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < expected.count; index++) {
			id read = [table objectAtRow:index column:0];
			MAD_PASS([read isKindOfClass:[NSDecimalNumber class]], "decimal reads back as NSDecimalNumber");
			MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)read stringValue]), expected[index],
						   "decimal canonical value is exact");
			NSDictionary *raw = MADExactRawColumn(table, index);
			MAD_PASS_EQUAL(raw[@"storage"], @(SQLITE3_TEXT), "decimal storage class");
			MAD_PASS_EQUAL(raw[@"bytes"], [expected[index] dataUsingEncoding:NSUTF8StringEncoding],
						   "stored decimal bytes are exact");
		}
	}
	MADSelectRemoveTempDirectory(directory);
}


static MADDataTableFast *MADSelectDecimalContractTable(NSURL *directory, NSUInteger tag, NSArray *rows) {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tag cacheDirectory:directory];
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	for (id row in rows) {
		id value = [row isKindOfClass:[NSString class]]
			? [NSDecimalNumber decimalNumberWithString:row] : row;
		[table addRowWithDataForFieldKeys:@{@"amount": value}];
	}
	return table;
}

static id MADSelectDecimalAggregate(MADDataTableFast *table, NSString *function, NSError **outError) {
	NSString *sql = [NSString stringWithFormat:@"SELECT %@(%@) FROM %@",
					 function, table.columnKeys[0], table.tableName];
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = sql;
	query.binaryBindings = [NSMutableArray array];
	query.resultDataType = MADDataTypeDecimal;
	return [table runSelectQuery:query error:outError];
}

static void testDecimalAggregateContractBoundaries(void) {
	NSURL *directory = MADSelectMakeTempDirectory();
	NSUInteger tag = 7001;
	MADDataTableFast *mixed = MADSelectDecimalContractTable(directory, tag++, @[@"1", @"0.2", @"0.03", @"0.004"]);
	NSError *error = nil;
	id sum = MADSelectDecimalAggregate(mixed, @"mad_decimal_sum", &error);
	MAD_PASS(error == nil, "mixed-scale sum succeeds");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"1.234", "mixed-scale sum exact");
	error = nil;
	id avg = MADSelectDecimalAggregate(mixed, @"mad_decimal_avg", &error);
	MAD_PASS(error == nil, "mixed-scale avg succeeds");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"0.3085", "mixed-scale avg exact");

	MADDataTableFast *cancel = MADSelectDecimalContractTable(directory, tag++, @[@"100.10", @"-100.10", @"-0.0000"]);
	error = nil;
	sum = MADSelectDecimalAggregate(cancel, @"mad_decimal_sum", &error);
	MAD_PASS(error == nil, "cancellation sum succeeds");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"0", "cancellation sum is zero");

	MADDataTableFast *trailing = MADSelectDecimalContractTable(directory, tag++, @[@"1.2300", @"4.5600", @"-0.0000"]);
	sum = MADSelectDecimalAggregate(trailing, @"mad_decimal_sum", nil);
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"5.79", "trailing zeros canonical");

	MADDataTableFast *allNull = MADSelectDecimalContractTable(directory, tag++, @[[NSNull null], [NSNull null]]);
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(allNull, @"mad_decimal_sum", nil), [NSNull null], "all-NULL sum is NULL");
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(allNull, @"mad_decimal_avg", nil), [NSNull null], "all-NULL avg is NULL");
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(allNull, @"mad_decimal_min", nil), [NSNull null], "all-NULL min is NULL");
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(allNull, @"mad_decimal_max", nil), [NSNull null], "all-NULL max is NULL");

	NSArray *avgCases = @[
		@[@[@"1", @"0", @"0"], @"0.333333"],
		@[@[@"2", @"0", @"0"], @"0.666667"],
		@[@[@"-1", @"0", @"0"], @"-0.333333"],
		@[@[@"-2", @"0", @"0"], @"-0.666667"],
	];
	for (NSArray *pair in avgCases) {
		MADDataTableFast *table = MADSelectDecimalContractTable(directory, tag++, pair[0]);
		id value = MADSelectDecimalAggregate(table, @"mad_decimal_avg", nil);
		MAD_PASS_EQUAL(value, [NSDecimalNumber decimalNumberWithString:pair[1]], "repeating average rounds half away from zero");
	}

	NSString *max38 = @"99999999999999999999999999999999999999";
	MADDataTableFast *nearLimit = MADSelectDecimalContractTable(directory, tag++, @[max38, @"-1"]);
	sum = MADSelectDecimalAggregate(nearLimit, @"mad_decimal_sum", nil);
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
				   @"99999999999999999999999999999999999998", "38-digit near-limit sum exact");

	MADDataTableFast *zeroCancel = MADSelectDecimalContractTable(directory, tag++, @[max38, [NSString stringWithFormat:@"-%@", max38]]);
	sum = MADSelectDecimalAggregate(zeroCancel, @"mad_decimal_sum", nil);
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"0", "38-digit cancellation is zero");

	MADDataTableFast *intermediate = MADSelectDecimalContractTable(directory, tag++, @[max38, @"1", [NSString stringWithFormat:@"-%@", max38]]);
	error = nil;
	id refused = MADSelectDecimalAggregate(intermediate, @"mad_decimal_sum", &error);
	MAD_PASS(refused == nil && error != nil, "intermediate overflow is refused before later cancellation");

	MADDataTableFast *sig39 = MADSelectDecimalContractTable(directory, tag++,
		@[@"12345678901234567890123456789012345678", @"0.1"]);
	error = nil;
	refused = MADSelectDecimalAggregate(sig39, @"mad_decimal_sum", &error);
	MAD_PASS(refused == nil && error != nil, "39 significant digits are refused");

	MADDataTableFast *nearBoundary = MADSelectDecimalContractTable(directory, tag++,
		@[@"9999999999999999999999999999999999.9999"]);
	sum = MADSelectDecimalAggregate(nearBoundary, @"mad_decimal_sum", nil);
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
				   @"9999999999999999999999999999999999.9999", "exact-boundary 38-significant-digit sum accepted");

	MADDataTableFast *roundUp = MADSelectDecimalContractTable(directory, tag++,
		@[@"9999999999999999999999999999999999.9999", @"0.0001"]);
	sum = MADSelectDecimalAggregate(roundUp, @"mad_decimal_sum", nil);
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
				   @"10000000000000000000000000000000000", "carry to power of ten remains exact");

	MADDataTableFast *minmax = MADSelectDecimalContractTable(directory, tag++,
		@[@"1.2300", @"-0.00", @"-15.2500", @"10"]);
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(minmax, @"mad_decimal_min", nil),
				   [NSDecimalNumber decimalNumberWithString:@"-15.25"], "decimal MIN exact");
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(minmax, @"mad_decimal_max", nil),
				   [NSDecimalNumber decimalNumberWithString:@"10"], "decimal MAX exact");

	// BUG-062: the exact half of ...9999.9999 and 0.0000 is ...9999.99995
	// (39 significant digits at scale six); AVG must refuse instead of returning
	// the truncated 38-digit quotient, while SUM keeps its exact result.
	MADDataTableFast *avgLimit = MADSelectDecimalContractTable(directory, tag++,
		@[@"9999999999999999999999999999999999.9999", @"0.0000"]);
	error = nil;
	id avgLimitSum = MADSelectDecimalAggregate(avgLimit, @"mad_decimal_sum", &error);
	MAD_PASS(error == nil, "BUG-062 reproducer SUM still succeeds");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)avgLimitSum stringValue]),
				   @"9999999999999999999999999999999999.9999", "BUG-062 reproducer SUM remains exact");
	error = nil;
	id avgLimitValue = MADSelectDecimalAggregate(avgLimit, @"mad_decimal_avg", &error);
	MAD_PASS(avgLimitValue == nil && error != nil, "BUG-062 reproducer AVG is refused");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "BUG-062 refusal error domain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorExecuteFailed, "BUG-062 refusal error code");

	MADDataTableFast *negativeAvgLimit = MADSelectDecimalContractTable(directory, tag++,
		@[@"-9999999999999999999999999999999999.9999", @"-0.0000"]);
	error = nil;
	avgLimitValue = MADSelectDecimalAggregate(negativeAvgLimit, @"mad_decimal_avg", &error);
	MAD_PASS(avgLimitValue == nil && error != nil, "BUG-062 negative reproducer AVG is refused");

	MADDataTableFast *avgIntermediate = MADSelectDecimalContractTable(directory, tag++,
		@[max38, @"1", [NSString stringWithFormat:@"-%@", max38]]);
	error = nil;
	MAD_PASS(MADSelectDecimalAggregate(avgIntermediate, @"mad_decimal_avg", &error) == nil && error != nil,
			 "intermediate overflow refuses AVG as well as SUM");

	NSArray *avgLimitCases = @[
		@[@[@"9999999999999999999999999999999999.9998", @"0.0000"], @"4999999999999999999999999999999999.9999", @"representable near-limit neighbor"],
		@[@[@"-9999999999999999999999999999999999.9998", @"-0.0000"], @"-4999999999999999999999999999999999.9999", @"negative representable neighbor"],
		@[@[@"99999999999999999999999999999998.246912", @"0.000000"], @"49999999999999999999999999999999.123456", @"exact 38-digit fraction"],
		@[@[@"-99999999999999999999999999999998.246912", @"0.000000"], @"-49999999999999999999999999999999.123456", @"negative exact fraction"],
		@[@[@"1.9999995"], @"2", @"positive carry"],
		@[@[@"-1.9999995"], @"-2", @"negative carry"],
		@[@[@"99999999999999999999999999999999.999999", @"0"], @"50000000000000000000000000000000", @"large carry"],
		@[@[@"-99999999999999999999999999999999.999999", @"0"], @"-50000000000000000000000000000000", @"large negative carry"],
		@[@[@"2.000001", @"0"], @"1.000001", @"positive tie rounds away"],
		@[@[@"-2.000001", @"0"], @"-1.000001", @"negative tie rounds away"],
		@[@[@"2.0000008", @"0"], @"1", @"below tie rounds down"],
		@[@[@"2.0000012", @"0"], @"1.000001", @"above tie rounds up"],
		@[@[@"-2.0000008", @"0"], @"-1", @"negative below tie"],
		@[@[@"-2.0000012", @"0"], @"-1.000001", @"negative above tie"],
		@[@[@"1.123456789"], @"1.123457", @"input scale above six rounds once"],
		@[@[@"1"], @"1", @"zero-scale input"],
		@[@[@"-0.0000009", @"0.000000"], @"0", @"tiny negative rounds to canonical zero"],
		@[@[@"0", @"-0.000000"], @"0", @"signed zeros cancel"],
		@[@[[NSNull null], @"0"], @"0", @"NULL rows are skipped"],
	];
	for (NSArray *pair in avgLimitCases) {
		MADDataTableFast *table = MADSelectDecimalContractTable(directory, tag++, pair[0]);
		error = nil;
		id value = MADSelectDecimalAggregate(table, @"mad_decimal_avg", &error);
		MAD_PASS(error == nil, "AVG %s succeeds", [pair[2] UTF8String]);
		MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), pair[1],
					   "AVG %s matches exact scale-six oracle", [pair[2] UTF8String]);
	}
	MADDataTableFast *emptyAvg = MADSelectDecimalContractTable(directory, tag++, @[]);
	MAD_PASS_EQUAL(MADSelectDecimalAggregate(emptyAvg, @"mad_decimal_avg", nil), [NSNull null],
				   "empty set AVG is NULL");
	MADSelectRemoveTempDirectory(directory);
}

MAD_TEST_MAIN("MADDataTableFastSelectTests",
	MAD_TEST(testGroupKeysProducePositionalColumnValuePairs),
	MAD_TEST(testEmptyGroupKeysProduceAnEmptyClause),
	MAD_TEST(testFewerSortDescriptorsThanGroupKeysClipsToTheDescriptors),
	MAD_TEST(testReadTransactionsWithoutASelectsDatabaseAreANoOp),
	MAD_TEST(testReadTransactionsOnADirectoryBackedTable),
	MAD_TEST(testRunSelectQueryReturnsTheFirstColumnsValue),
	MAD_TEST(testRunSelectQueryYieldsNilWhenTheQueryHasNoRow),
	MAD_TEST(testSelectLimitOffsetWithoutColumnsOrdersPlainly),
	MAD_TEST(testSelectLimitOffsetWithATextColumnOrdersWithLSASC),
	MAD_TEST(testSelectLimitOffsetWithANumericColumnOrdersPlainly),
	MAD_TEST(testEnumeratorOrdersNumericKeysNumerically),
	MAD_TEST(testEnumeratorOrdersTextKeysCaseInsensitively),
	MAD_TEST(testDecimalColumnRoundTripsExactValues),
	MAD_TEST(testDecimalColumnSortsNumerically),
	MAD_TEST(testDecimalAggregatesAreExact),
	MAD_TEST(testDecimalAggregateContractBoundaries),
	MAD_TEST(testDecimalGroupKeyEqualityUsesCanonicalValue),
	MAD_TEST(testGroupKeyLookupUsesLSASCCollationForFoldedTextKeys),
	MAD_TEST(testGroupKeyLookupCombinesFoldedTextWithHighPrecisionDecimalKeys),
	MAD_TEST(testDecimalAggregateRejectsNonFiniteValue),
	MAD_TEST(testRunSelectQueryErrorDistinguishesEmptyNullZeroAndFailures),
	MAD_TEST(testRunSelectQueryErrorReportsDecimalArithmeticAndValueFailures),
	MAD_TEST(testNonFiniteValidationFastWalkMatchesEnumerablePath),
	MAD_TEST(testExactValueNonFiniteFloatingRefused),
	MAD_TEST(testExactValueFloatingNegativeZeroRefusedAndOrdinaryFloatsPreserved),
	MAD_TEST(testExactValueIntegerPathsRejectFractionsLimitsAndUnsignedOverflow),
	MAD_TEST(testExactValueTextPathsPreserveEmbeddedNulUnicodeEmptyAndNull),
	MAD_TEST(testExactValueBlobPathsDistinguishEmptyZeroByteAndNull),
	MAD_TEST(testExactValueDecimalPathsPreserveExactAndScaleSensitiveValues),
	MAD_TEST(testRowIDReadsReturnExactSigned64BitValues),
	MAD_TEST(testRowIDReadsPreserveSignedBoundariesAndNegativeIDs),
	MAD_TEST(testRowIDReadsPreserveNullErrorAndRepeatedReadSemantics),
	MAD_TEST(testRowIDReadsDoNotConfuseRowidLikeColumnNames));
