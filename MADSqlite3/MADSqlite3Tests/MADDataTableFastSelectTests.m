//
//  MADDataTableFastSelectTests.m
//  MADSqlite3Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the MADDataTableFast surface the existing suites do not reach: the
//  group-key WHERE clause, the read-transaction pair, and -runSelectQuery: (the
//  column-0 select behind the per-page reads).  Everything runs on a real fast table
//  whose cache directory is a per-test temp directory, so the selects connection is a
//  real sqlite3 handle without touching the application's cache.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <Foundation/NSDecimalNumber.h>

#import "MADDataTableFast.h"
#import "MADDatabaseSqlite3.h"
#import "MADQueryCacheSelectLimitOffset.h"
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
- (NSString *)getSql:(NSError * __autoreleasing *)error { return self.sql; }
@end

@interface MADFastTestOversizedData : NSData
@end
@implementation MADFastTestOversizedData
- (NSUInteger)length { return (NSUInteger)INT_MAX + (NSUInteger)1; }
- (const void *)bytes { return NULL; }
- (void)getBytes:(void *)buffer length:(NSUInteger)length { (void)buffer; (void)length; }
@end

@interface MADDataTableFastSelectTests : XCTestCase

@property (nonatomic, strong) NSURL *directory;

@end

@implementation MADDataTableFastSelectTests

- (void)setUp {
	[super setUp];
	self.directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
								isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:self.directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
}

- (void)tearDown {
	[[NSFileManager defaultManager] removeItemAtURL:self.directory error:NULL];
	[super tearDown];
}

- (MADDataTableFast *)fastTable {
	return [[MADDataTableFast alloc] initWithId:7 cacheDirectory:self.directory];
}

#pragma mark - Group-key WHERE clause

- (void)testGroupKeysProducePositionalColumnValuePairs {
	MADDataTableFast *table = [self fastTable];
	table.columnKeys = [@[@"a", @"b"] mutableCopy];
	table.sortDescriptors = [@[[NSSortDescriptor sortDescriptorWithKey:@"a" ascending:YES],
							   [NSSortDescriptor sortDescriptorWithKey:@"b" ascending:YES]] mutableCopy];

	NSArray<NSDictionary *> *clause = [table whereClauseForGroupKeys:@[@"A", @"B"]];

	XCTAssertEqual(clause.count, (NSUInteger)2);
	// Each entry pairs the sort descriptor's key with the group key at the same index.
	XCTAssertEqualObjects(clause[0][MADQueryKeyPredicateColumn], @"a");
	XCTAssertEqualObjects(clause[0][MADQueryKeyPredicateValue], @"A");
	XCTAssertEqualObjects(clause[1][MADQueryKeyPredicateColumn], @"b");
	XCTAssertEqualObjects(clause[1][MADQueryKeyPredicateValue], @"B");
}

- (void)testEmptyGroupKeysProduceAnEmptyClause {
	MADDataTableFast *table = [self fastTable];

	XCTAssertEqualObjects([table whereClauseForGroupKeys:@[]], @[]);
}

- (void)testFewerSortDescriptorsThanGroupKeysClipsToTheDescriptors {
	// docs/project/registers/BUGS.md: the loop used to index sortDescriptors by the group-key index and walk
	// off the end of the array.  A group key whose position has no descriptor cannot
	// be named, so its pair is left out (and logged) rather than raised.
	MADDataTableFast *table = [self fastTable];
	table.columnKeys = [@[@"a"] mutableCopy];
	table.sortDescriptors = [@[[NSSortDescriptor sortDescriptorWithKey:@"a" ascending:YES]] mutableCopy];

	NSArray<NSDictionary *> *clause = [table whereClauseForGroupKeys:@[@"A", @"B"]];

	XCTAssertEqual(clause.count, (NSUInteger)1);
	XCTAssertEqualObjects(clause[0][MADQueryKeyPredicateColumn], @"a");
	XCTAssertEqualObjects(clause[0][MADQueryKeyPredicateValue], @"A");
}

#pragma mark - Read transactions

- (void)testReadTransactionsWithoutASelectsDatabaseAreANoOp {
	// docs/project/registers/BUGS.md: a delegate-less table has no selects database at all.  The pair used to
	// read self.databaseForSelects->_database and crash on the nil object before its
	// handle guard could run; with nothing to begin or commit, the calls are no-ops.
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:123 fromCache:YES];

	XCTAssertNil(table.databaseForSelects);
	XCTAssertNoThrow([table beginReadTransaction]);
	XCTAssertNoThrow([table commitReadTransaction]);
}

- (void)testReadTransactionsOnADirectoryBackedTable {
	MADDataTableFast *table = [self fastTable];

	XCTAssertNoThrow([table beginReadTransaction]);
	XCTAssertNoThrow([table commitReadTransaction]);
}

#pragma mark - runSelectQuery:

- (void)testRunSelectQueryReturnsTheFirstColumnsValue {
	MADDataTableFast *table = [self fastTable];
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = @"SELECT 255 AS f1";
	query.binaryBindings = [NSMutableArray array];

	NSObject *result = [table runSelectQuery:query];

	XCTAssertTrue([result isKindOfClass:[NSNumber class]]);
	XCTAssertEqualObjects(result, @255);
}

- (void)testRunSelectQueryYieldsNilWhenTheQueryHasNoRow {
	// The nullable return the header now admits: a query that steps to no row answers
	// nil, not an error object and not a crash.
	MADDataTableFast *table = [self fastTable];
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = @"SELECT 1 FROM (SELECT 1) WHERE 0";
	query.binaryBindings = [NSMutableArray array];

	XCTAssertNil([table runSelectQuery:query]);
}

#pragma mark - ORDER BY generation

// The report formatter finds group boundaries by comparing adjacent rows, so the
// cache's ORDER BY has to order a key the way the formatter compares it: text keys
// under the LSASC collation (the defined order, NSString+Comparison.h), everything
// else plainly.  See docs/project/registers/BUGS.md, "The cache's ORDER BY ignores column types".

- (void)testSelectLimitOffsetWithoutColumnsOrdersPlainly {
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
	XCTAssertTrue([sql containsString:@"ORDER BY c123 ASC"], @"%@", sql);
	XCTAssertFalse([sql containsString:@"COLLATE"], @"%@", sql);
}

- (void)testSelectLimitOffsetWithATextColumnOrdersWithLSASC {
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
	XCTAssertTrue([sql containsString:@"ORDER BY c123 COLLATE LSASC ASC"], @"%@", sql);
}

- (void)testSelectLimitOffsetWithANumericColumnOrdersPlainly {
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
	XCTAssertTrue([sql containsString:@"ORDER BY c123 ASC"], @"%@", sql);
	XCTAssertFalse([sql containsString:@"COLLATE"], @"%@", sql);
}

#pragma mark - Sorted enumerator

// One column, rows added out of order, read back through the enumerator the
// report formatter walks.  The order the enumerator yields is what group
// boundaries are detected against.

- (NSArray <NSString *> *)enumeratedValuesForColumnType:(MADDataType)type values:(NSArray <id> *)values {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"field"];
	column.fieldName = column.identifier;
	column.type = type;
	[table addColumn:column];
	for (id value in values) {
		[table addRowWithDataForFieldKeys:@{@"field": value}];
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"field" ascending:YES]]];

	NSMutableArray *ordered = [[NSMutableArray alloc] init];
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		[ordered addObject:row[@"field"]];
	}
	return ordered;
}

- (void)testEnumeratorOrdersNumericKeysNumerically {
	NSArray *values = [self enumeratedValuesForColumnType:MADDataTypeInteger values:@[@10, @1, @2]];
	XCTAssertEqualObjects(values, (@[@1, @2, @10]));
}

- (void)testEnumeratorOrdersTextKeysCaseInsensitively {
	// "Apple" and "apple" are one key under LSASC, so the two case variants must
	// be adjacent and "Armadillo" last; their relative order is unspecified.
	NSArray *values = [self enumeratedValuesForColumnType:MADDataTypeString values:@[@"Apple", @"Armadillo", @"apple"]];
	XCTAssertEqual(values.count, (NSUInteger)3);
	XCTAssertEqualObjects(values[2], @"Armadillo");
	XCTAssertEqual([values[0] caseInsensitiveCompare:@"apple"], NSOrderedSame, @"%@", values[0]);
	XCTAssertEqual([values[1] caseInsensitiveCompare:@"apple"], NSOrderedSame, @"%@", values[1]);
}

#pragma mark - Exact decimal cache storage

- (void)testDecimalColumnRoundTripsExactValues {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];

	NSArray<NSString *> *texts = @[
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
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]], @"row %lu: %@", (unsigned long)i, value);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), texts[i]);
	}
}

- (void)testDecimalColumnSortsNumerically {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"field"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	NSArray<NSString *> *texts = @[@"10", @"2.5", @"-1", @"1.10"];
	for (NSString *text in texts) {
		[table addRowWithDataForFieldKeys:@{@"field": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"field" ascending:YES]]];
	NSMutableArray<NSString *> *ordered = [NSMutableArray array];
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		id value = row[@"field"];
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]]);
		[ordered addObject:MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue])];
	}
	XCTAssertEqualObjects(ordered, (@[@"-1", @"1.1", @"2.5", @"10"]));
}

- (void)testDecimalAggregatesAreExact {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	for (NSString *text in @[@"0.10", @"0.20", @"9007199254740992.01"]) {
		[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;

	MADFlatSelectQuery *(^queryFor)(NSString *) = ^MADFlatSelectQuery *(NSString *sql) {
		MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
		query.sql = sql;
		query.binaryBindings = [NSMutableArray array];
		query.resultDataType = MADDataTypeDecimal;
		return query;
	};

	id sum = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", columnKey, tableName])];
	XCTAssertTrue([sum isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"9007199254740992.31");

	id min = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_min(%@) FROM %@", columnKey, tableName])];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)min stringValue]), @"0.1");

	id max = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_max(%@) FROM %@", columnKey, tableName])];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)max stringValue]), @"9007199254740992.01");

	id avg = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@", columnKey, tableName])];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"3002399751580330.77");

	id empty = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@ WHERE rowid = -1", columnKey, tableName])];
	XCTAssertEqualObjects(empty, [NSNull null]);
}


- (void)testDecimalAverageRoundsToSixPlacesHalfAwayFromZero {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"1.23456789"]}];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"0"]}];
	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = [NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@", columnKey, tableName];
	query.binaryBindings = [NSMutableArray array];
	query.resultDataType = MADDataTypeDecimal;
	id avg = [table runSelectQuery:query];
	XCTAssertTrue([avg isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"0.617284",
						  @"AVG rounds at six decimal places independent of the operand scale");

	MADDataTableFast *tieTable = [[MADDataTableFast alloc] initWithId:8 cacheDirectory:self.directory];
	MADDataColumn *tieColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	tieColumn.fieldName = tieColumn.identifier;
	tieColumn.type = MADDataTypeDecimal;
	[tieTable addColumn:tieColumn];
	[tieTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"0"]}];
	[tieTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"0.000001"]}];
	MADFlatSelectQuery *tieQuery = [[MADFlatSelectQuery alloc] initWithObject:nil];
	tieQuery.sql = [NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@",
					tieTable.columnKeys[0], tieTable.tableName];
	tieQuery.binaryBindings = [NSMutableArray array];
	tieQuery.resultDataType = MADDataTypeDecimal;
	id tieAvg = [tieTable runSelectQuery:tieQuery];
	XCTAssertTrue([tieAvg isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)tieAvg stringValue]), @"0.000001",
						  @"a half tie rounds away from zero");
}

- (void)testDecimalGroupKeyEqualityUsesCanonicalValue {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"1158.38"]}];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"2.50"]}];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"amount" ascending:YES]]];

	NSArray<NSDictionary *> *matches = [table objectsForGroupKeys:@[[NSDecimalNumber decimalNumberWithString:@"1158.380"]]];
	XCTAssertEqual(matches.count, (NSUInteger)1);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)matches.firstObject[@"amount"] stringValue]), @"1158.38");

	NSError *error = nil;
	NSArray<NSDictionary *> *checked = [table objectsForGroupKeys:@[[NSDecimalNumber decimalNumberWithString:@"1158.380"]]
															 error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(checked.count, (NSUInteger)1);
}

- (void)testGroupKeyLookupUsesLSASCCollationForFoldedTextKeys {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *outer = [MADDataColumn newDataColumnWithIdentifier:@"outer"];
	outer.fieldName = outer.identifier;
	outer.type = MADDataTypeString;
	MADDataColumn *inner = [MADDataColumn newDataColumnWithIdentifier:@"inner"];
	inner.fieldName = inner.identifier;
	inner.type = MADDataTypeString;
	MADDataColumn *amount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	amount.fieldName = amount.identifier;
	amount.type = MADDataTypeDecimal;
	[table addColumn:outer];
	[table addColumn:inner];
	[table addColumn:amount];

	NSArray<NSArray *> *rows = @[
		@[@"A", @"x", @"1.0000"],
		@[@"a", @"X", @"2.0000"],
		@[@"B", @"x", @"4.0000"],
		@[[NSNull null], @"x", @"6.0000"],
		@[@"", @"x", @"8.0000"],
		@[@"Á", @"x", @"10.0000"],
		@[@"á", @"X", @"20.0000"],
	];
	for (NSArray *row in rows) {
		[table addRowWithDataForFieldKeys:@{
			@"outer": row[0], @"inner": row[1],
			@"amount": [NSDecimalNumber decimalNumberWithString:row[2]],
		}];
	}
	[table sortUsingDescriptors:@[
		[NSSortDescriptor sortDescriptorWithKey:@"outer" ascending:YES],
		[NSSortDescriptor sortDescriptorWithKey:@"inner" ascending:YES],
	]];

	NSError *error = nil;
	// Case variants of the outer key fold into one group under LSASC.
	NSArray *folded = [table objectsForGroupKeys:@[@"a", @"x"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(folded.count, (NSUInteger)2, @"A/x and a/X belong to the displayed group");
	// Accent variants fold the same way.
	NSArray *accented = [table objectsForGroupKeys:@[@"Á", @"x"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(accented.count, (NSUInteger)2, @"Á/x and á/X belong to the displayed group");
	// NULL is a distinct group from the empty string even though both render blank.
	NSArray *nullGroup = [table objectsForGroupKeys:@[[NSNull null], @"x"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(nullGroup.count, (NSUInteger)1);
	XCTAssertEqualObjects(nullGroup.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"6.0000"]);
	NSArray *emptyGroup = [table objectsForGroupKeys:@[@"", @"x"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(emptyGroup.count, (NSUInteger)1);
	XCTAssertEqualObjects(emptyGroup.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"8.0000"]);
}

- (void)testGroupKeyLookupCombinesFoldedTextWithHighPrecisionDecimalKeys {
	MADDataTableFast *table = [self fastTable];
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
			@"id": row[0],
			@"outer": row[1],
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
	XCTAssertNil(error);
	XCTAssertEqual(exact.count, (NSUInteger)2, @"folded A/a at the exact decimal key; the .5679 row stays separate");
	NSArray *accented = [table objectsForGroupKeys:@[@"Á", @"12345678901234.5678"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(accented.count, (NSUInteger)2, @"folded Á/á at the exact decimal key");
	NSArray *neighbor = [table objectsForGroupKeys:@[@"a", @"12345678901234.5679"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(neighbor.count, (NSUInteger)1);
	XCTAssertEqualObjects(neighbor.firstObject[@"amount"], [NSDecimalNumber decimalNumberWithString:@"3.0000"]);
}

- (void)testDecimalAggregateRejectsNonFiniteValue {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;

	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = [NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", columnKey, tableName];
	query.binaryBindings = [NSMutableArray array];
	query.resultDataType = MADDataTypeDecimal;

	XCTAssertNil([table runSelectQuery:query], @"a non-finite decimal must fail the aggregate, not produce a result");
}


- (void)testRunSelectQueryErrorDistinguishesEmptyNullZeroAndFailures {
	MADDataTableFast *table = [self fastTable];
	MADFlatSelectQuery *(^queryWithSQL)(NSString *) = ^MADFlatSelectQuery *(NSString *sql) {
		MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
		query.sql = sql;
		query.binaryBindings = [NSMutableArray array];
		return query;
	};

	NSError *error = nil;
	id nullValue = [table runSelectQuery:queryWithSQL(@"SELECT NULL") error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(nullValue, [NSNull null]);

	error = nil;
	id zeroValue = [table runSelectQuery:queryWithSQL(@"SELECT 0") error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(zeroValue, @0);

	error = nil;
	id emptyValue = [table runSelectQuery:queryWithSQL(@"SELECT 1 WHERE 0") error:&error];
	XCTAssertNil(emptyValue);
	XCTAssertNil(error, @"no row is an empty result, not a failure");

	error = nil;
	id prepareFailure = [table runSelectQuery:queryWithSQL(@"SELECT missing_column FROM sqlite_master") error:&error];
	XCTAssertNil(prepareFailure);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	MADFlatSelectQuery *bindQuery = queryWithSQL(@"SELECT ?");
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger
																		 fieldIndex:8
																			  value:@1];
	bindQuery.binaryBindings = [NSMutableArray arrayWithObject:binding];
	error = nil;
	id bindFailure = [table runSelectQuery:bindQuery error:&error];
	XCTAssertNil(bindFailure);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	MADFlatSelectQuery *invalidDecimalBind = queryWithSQL(@"SELECT ?");
	invalidDecimalBind.binaryBindings = [NSMutableArray arrayWithObject:
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"not-a-number"]];
	error = nil;
	id invalidDecimalBindResult = [table runSelectQuery:invalidDecimalBind error:&error];
	XCTAssertNil(invalidDecimalBindResult);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertEqualObjects(((NSError *)error.userInfo[NSUnderlyingErrorKey]).domain,
						  MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(((NSError *)error.userInfo[NSUnderlyingErrorKey]).code,
				   MADDatabaseDataBindingErrorInvalidDecimal);

	MADFlatSelectQuery *decimalConversion = queryWithSQL(@"SELECT 'NaN' AS v");
	decimalConversion.resultDataType = MADDataTypeDecimal;
	error = nil;
	id invalidDecimal = [table runSelectQuery:decimalConversion error:&error];
	XCTAssertNil(invalidDecimal);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
}

- (void)testRunSelectQueryErrorReportsDecimalArithmeticAndValueFailures {
	MADDataTableFast *table = [self fastTable];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	NSString *amountKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	for (NSString *text in @[@"1", @"-15.25", @"-16.25"]) {
		[table addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:text]}];
	}
	MADFlatSelectQuery *(^queryFor)(NSString *) = ^MADFlatSelectQuery *(NSString *sql) {
		MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
		query.sql = sql;
		query.binaryBindings = [NSMutableArray array];
		query.resultDataType = MADDataTypeDecimal;
		return query;
	};
	NSError *error = nil;
	id negativeSum = [table runSelectQuery:queryFor([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", amountKey, tableName])
									 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)negativeSum stringValue]), @"-30.5");

	MADDataTableFast *overflowTable = [[MADDataTableFast alloc] initWithId:8 cacheDirectory:self.directory];
	MADDataColumn *overflowColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	overflowColumn.fieldName = overflowColumn.identifier;
	overflowColumn.type = MADDataTypeDecimal;
	[overflowTable addColumn:overflowColumn];
	NSString *hugeText = @"99999999999999999999999999999999999999";
	NSString *hugeText2 = @"99999999999999999999999999999999999998";
	[overflowTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:hugeText]}];
	[overflowTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:hugeText2]}];
	error = nil;
	MADFlatSelectQuery *overflowQuery = queryFor([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@",
												 overflowTable.columnKeys[0], overflowTable.tableName]);
	id overflow = [overflowTable runSelectQuery:overflowQuery error:&error];
	XCTAssertNil(overflow);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	MADDataTableFast *nonFiniteTable = [[MADDataTableFast alloc] initWithId:9 cacheDirectory:self.directory];
	MADDataColumn *nonFiniteColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	nonFiniteColumn.fieldName = nonFiniteColumn.identifier;
	nonFiniteColumn.type = MADDataTypeDecimal;
	[nonFiniteTable addColumn:nonFiniteColumn];
	[nonFiniteTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	error = nil;
	MADFlatSelectQuery *nonFiniteQuery = queryFor([NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@",
												  nonFiniteTable.columnKeys[0], nonFiniteTable.tableName]);
	id nonFinite = [nonFiniteTable runSelectQuery:nonFiniteQuery error:&error];
	XCTAssertNil(nonFinite);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);
}


- (void)testDecimalAggregateContractBoundaries {
	MADFlatSelectQuery *(^queryFor)(NSString *) = ^MADFlatSelectQuery *(NSString *sql) {
		MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
		query.sql = sql;
		query.binaryBindings = [NSMutableArray array];
		query.resultDataType = MADDataTypeDecimal;
		return query;
	};
	__block NSUInteger tag = 7001;
	MADDataTableFast *(^tableWithRows)(NSArray *) = ^MADDataTableFast *(NSArray *rows) {
		MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tag++ cacheDirectory:self.directory];
		MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:@"amount"];
		column.fieldName = column.identifier;
		column.type = MADDataTypeDecimal;
		[table addColumn:column];
		for (id row in rows) {
			id value = [row isKindOfClass:[NSString class]]
				? [NSDecimalNumber decimalNumberWithString:row]
				: row;
			[table addRowWithDataForFieldKeys:@{@"amount": value}];
		}
		return table;
	};
	id (^aggregate)(MADDataTableFast *, NSString *, NSError **) = ^id(MADDataTableFast *table, NSString *function, NSError **outError) {
		NSString *columnKey = table.columnKeys[0];
		NSString *sql = [NSString stringWithFormat:@"SELECT %@(%@) FROM %@",
						 function, columnKey, table.tableName];
		return [table runSelectQuery:queryFor(sql) error:outError];
	};

	// Mixed and increasing scales, signs, cancellation and trailing zeros.
	MADDataTableFast *mixed = tableWithRows(@[@"1", @"0.2", @"0.03", @"0.004"]);
	NSError *error = nil;
	id sum = aggregate(mixed, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"1.234");
	error = nil;
	id avg = aggregate(mixed, @"mad_decimal_avg", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"0.3085");

	MADDataTableFast *cancel = tableWithRows(@[@"100.10", @"-100.10", @"-0.0000"]);
	error = nil;
	sum = aggregate(cancel, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"0");
	error = nil;
	avg = aggregate(cancel, @"mad_decimal_avg", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)avg stringValue]), @"0");

	MADDataTableFast *trailing = tableWithRows(@[@"1.2300", @"4.5600", @"-0.0000"]);
	error = nil;
	sum = aggregate(trailing, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"5.79");

	// Empty and all-NULL sets answer SQL NULL, never zero.
	MADDataTableFast *allNull = tableWithRows(@[[NSNull null], [NSNull null]]);
	error = nil;
	XCTAssertEqualObjects(aggregate(allNull, @"mad_decimal_sum", &error), [NSNull null]);
	XCTAssertNil(error);
	error = nil;
	XCTAssertEqualObjects(aggregate(allNull, @"mad_decimal_avg", &error), [NSNull null]);
	XCTAssertNil(error);
	error = nil;
	XCTAssertEqualObjects(aggregate(allNull, @"mad_decimal_min", &error), [NSNull null]);
	XCTAssertNil(error);
	error = nil;
	XCTAssertEqualObjects(aggregate(allNull, @"mad_decimal_max", &error), [NSNull null]);
	XCTAssertNil(error);

	// Repeating averages round half away from zero to six decimal places.
	NSArray<NSArray *> *averages = @[
		@[@[@"1", @"0", @"0"], @"0.333333"],
		@[@[@"2", @"0", @"0"], @"0.666667"],
		@[@[@"-1", @"0", @"0"], @"-0.333333"],
		@[@[@"-2", @"0", @"0"], @"-0.666667"],
	];
	for (NSArray *pair in averages) {
		MADDataTableFast *avgTable = tableWithRows(pair[0]);
		error = nil;
		id value = aggregate(avgTable, @"mad_decimal_avg", &error);
		XCTAssertNil(error);
		XCTAssertEqualObjects(value, [NSDecimalNumber decimalNumberWithString:pair[1]],
							  @"AVG oracle for %@", pair[0]);
	}

	// Near-limit 38-digit coefficients remain exact; cancellation to zero stays
	// representable while an intermediate 39-digit sum is still refused even if a
	// later row would cancel it.
	NSString *max38 = @"99999999999999999999999999999999999999";
	MADDataTableFast *nearLimit = tableWithRows(@[max38, @"-1"]);
	error = nil;
	sum = aggregate(nearLimit, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
						  @"99999999999999999999999999999999999998");

	MADDataTableFast *zeroCancel = tableWithRows(@[max38, [NSString stringWithFormat:@"-%@", max38]]);
	error = nil;
	sum = aggregate(zeroCancel, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]), @"0");

	MADDataTableFast *intermediate = tableWithRows(@[max38, @"1", [NSString stringWithFormat:@"-%@", max38]]);
	error = nil;
	id refused = aggregate(intermediate, @"mad_decimal_sum", &error);
	XCTAssertNil(refused);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	// 38 integer digits + one fractional digit is 39 canonical significant
	// digits even though the NSDecimal handler returns the value; refuse it.
	MADDataTableFast *sig39 = tableWithRows(@[@"12345678901234567890123456789012345678", @"0.1"]);
	error = nil;
	refused = aggregate(sig39, @"mad_decimal_sum", &error);
	XCTAssertNil(refused);
	XCTAssertNotNil(error);

	// Exact-boundary valid cases that bypass the magnitude fast path.
	MADDataTableFast *nearBoundary = tableWithRows(@[@"9999999999999999999999999999999999.9999", @"0.0000"]);
	error = nil;
	sum = aggregate(nearBoundary, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
						  @"9999999999999999999999999999999999.9999");

	MADDataTableFast *roundUpToPower = tableWithRows(@[@"9999999999999999999999999999999999.9999", @"0.0001"]);
	error = nil;
	sum = aggregate(roundUpToPower, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
						  @"10000000000000000000000000000000000");

	MADDataTableFast *minmax = tableWithRows(@[@"1.2300", @"-0.00", @"-15.2500", @"10"]);
	error = nil;
	id minValue = aggregate(minmax, @"mad_decimal_min", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(minValue, [NSDecimalNumber decimalNumberWithString:@"-15.25"]);
	error = nil;
	id maxValue = aggregate(minmax, @"mad_decimal_max", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(maxValue, [NSDecimalNumber decimalNumberWithString:@"10"]);

	// BUG-062: the exact half of ...9999.9999 and 0.0000 is ...9999.99995
	// (39 significant digits at scale six); AVG must refuse instead of returning
	// the truncated 38-digit quotient, while SUM keeps its exact result.
	MADDataTableFast *avgLimit = tableWithRows(@[@"9999999999999999999999999999999999.9999", @"0.0000"]);
	error = nil;
	id avgLimitSum = aggregate(avgLimit, @"mad_decimal_sum", &error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)avgLimitSum stringValue]),
						  @"9999999999999999999999999999999999.9999");
	error = nil;
	id avgLimitValue = aggregate(avgLimit, @"mad_decimal_avg", &error);
	XCTAssertNil(avgLimitValue);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	MADDataTableFast *negativeAvgLimit = tableWithRows(@[@"-9999999999999999999999999999999999.9999", @"-0.0000"]);
	error = nil;
	avgLimitValue = aggregate(negativeAvgLimit, @"mad_decimal_avg", &error);
	XCTAssertNil(avgLimitValue);
	XCTAssertNotNil(error);

	// Intermediate SUM overflow still refuses AVG as well as SUM.
	MADDataTableFast *avgIntermediate = tableWithRows(@[max38, @"1", [NSString stringWithFormat:@"-%@", max38]]);
	error = nil;
	XCTAssertNil(aggregate(avgIntermediate, @"mad_decimal_avg", &error));
	XCTAssertNotNil(error);

	// Representable near-limit neighbors, exact large fractions, carries, ties,
	// either side of a tie, repeating values, zeros, NULL and empty sets.
	NSArray<NSArray *> *avgCases = @[
		@[@"9999999999999999999999999999999999.9998", @"0.0000", @"4999999999999999999999999999999999.9999"],
		@[@"-9999999999999999999999999999999999.9998", @"-0.0000", @"-4999999999999999999999999999999999.9999"],
		@[@"99999999999999999999999999999998.246912", @"0.000000", @"49999999999999999999999999999999.123456"],
		@[@"-99999999999999999999999999999998.246912", @"0.000000", @"-49999999999999999999999999999999.123456"],
		@[@"1.9999995", @"2"],
		@[@"-1.9999995", @"-2"],
		@[@"99999999999999999999999999999999.999999", @"0", @"50000000000000000000000000000000"],
		@[@"-99999999999999999999999999999999.999999", @"0", @"-50000000000000000000000000000000"],
		@[@"2.000001", @"0", @"1.000001"],
		@[@"-2.000001", @"0", @"-1.000001"],
		@[@"2.0000008", @"0", @"1"],
		@[@"2.0000012", @"0", @"1.000001"],
		@[@"-2.0000008", @"0", @"-1"],
		@[@"-2.0000012", @"0", @"-1.000001"],
		@[@"1.123456789", @"1.123457"],
		@[@"1", @"1"],
		@[@"-0.0000009", @"0.000000", @"0"],
		@[@"0", @"-0.000000", @"0"],
		@[[NSNull null], @"0", @"0"],
	];
	for (NSArray *pair in avgCases) {
		NSArray *rows = [pair subarrayWithRange:NSMakeRange(0, pair.count - 1)];
		NSString *expected = pair.lastObject;
		MADDataTableFast *table = tableWithRows(rows);
		error = nil;
		id value = aggregate(table, @"mad_decimal_avg", &error);
		XCTAssertNil(error);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected,
							  @"AVG oracle for %@", rows);
	}
	MADDataTableFast *emptyAvg = tableWithRows(@[]);
	error = nil;
	XCTAssertEqualObjects(aggregate(emptyAvg, @"mad_decimal_avg", &error), [NSNull null]);
	XCTAssertNil(error);
}

- (void)testRunSelectQueryErrorReportsNonFiniteFloatingAggregateAndUnrepresentableRow {
	MADDataTableFast *floatTable = [[MADDataTableFast alloc] initWithId:10 cacheDirectory:self.directory];
	MADDataColumn *valueColumn = [MADDataColumn newDataColumnWithIdentifier:@"value"];
	valueColumn.fieldName = valueColumn.identifier;
	valueColumn.type = MADDataTypeDouble;
	[floatTable addColumn:valueColumn];
	[floatTable addRowWithDataForFieldKeys:@{@"value": @1e308}];
	[floatTable addRowWithDataForFieldKeys:@{@"value": @1.1e308}];
	MADFlatSelectQuery *sumQuery = [[MADFlatSelectQuery alloc] initWithObject:nil];
	sumQuery.sql = [NSString stringWithFormat:@"SELECT SUM(%@) FROM %@", floatTable.columnKeys[0], floatTable.tableName];
	sumQuery.binaryBindings = [NSMutableArray array];
	sumQuery.resultDataType = MADDataTypeNumber;
	NSError *error = nil;
	id overflow = [floatTable runSelectQuery:sumQuery error:&error];
	XCTAssertNil(overflow, @"a non-finite floating aggregate must not be returned");
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);

	MADDataTableFast *decimalTable = [[MADDataTableFast alloc] initWithId:11 cacheDirectory:self.directory];
	MADDataColumn *amountColumn = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	amountColumn.fieldName = amountColumn.identifier;
	amountColumn.type = MADDataTypeDecimal;
	[decimalTable addColumn:amountColumn];
	[decimalTable addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"NaN"]}];
	NSNumber *rowID = nil;
	for (id candidate in [decimalTable enumeratorForAllObjectsSortedRowIdOnly]) {
		rowID = candidate;
		break;
	}
	XCTAssertNotNil(rowID);
	error = nil;
	NSDictionary *row = [decimalTable dataForRow:rowID.unsignedIntegerValue error:&error];
	XCTAssertNil(row, @"an unrepresentable decimal row is an error, not a partial row");
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
}


- (void)testAddRowErrorReportsConstraintFailureWithoutCountingTheRow {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:12 cacheDirectory:self.directory];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"id"];
	column.fieldName = column.identifier;
	column.type = MADDataTypeInteger;
	[table addColumn:column];
	NSError *error = nil;
	XCTAssertTrue([table addRow:@[@1] error:&error], @"the first key is inserted: %@", error);
	XCTAssertNil(error);
	error = nil;
	XCTAssertFalse([table addRow:@[@1] error:&error], @"a duplicate primary key fails the insert");
	XCTAssertNotNil(error);
	XCTAssertEqual(table.numberOfRows, (NSUInteger)1, @"the failed row is not counted");
}

- (MADDataColumn *)decimalColumnNamed:(NSString *)name table:(MADDataTableFast *)table {
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:name];
	column.fieldName = column.identifier;
	column.type = MADDataTypeDecimal;
	[table addColumn:column];
	return column;
}

- (MADFlatSelectQuery *)decimalAggregateQuery:(NSString *)sql {
	MADFlatSelectQuery *query = [[MADFlatSelectQuery alloc] initWithObject:nil];
	query.sql = sql;
	query.binaryBindings = [NSMutableArray array];
	query.resultDataType = MADDataTypeDecimal;
	return query;
}

- (void)testDecimalMaterializationRejectsMalformedEmptyAndOutOfRangeRows {
	NSArray<NSDictionary *> *cases = @[
		@{ @"value": @"", @"code": @(MADDatabaseDataBindingErrorEmptyDecimal) },
		@{ @"value": @"not-a-number", @"code": @(MADDatabaseDataBindingErrorInvalidDecimal) },
		@{ @"value": @"123456789012345678901234567890123456789",
		   @"code": @(MADDatabaseDataBindingErrorDecimalOutOfRange) },
		@{ @"value": [NSData data], @"code": @(MADDatabaseDataBindingErrorUnrepresentableDecimalValue) },
	];

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:13 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:table];
	for (NSDictionary *testCase in cases) {
		NSError *error = nil;
		id value = testCase[@"value"];
		XCTAssertNotNil(value);
		XCTAssertFalse([table addRowWithDataForFieldKeys:@{@"amount": value} error:&error],
					   @"invalid decimal must not be materialized: %@", value);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
		XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);
		XCTAssertTrue([error.localizedFailureReason containsString:@"amount"],
					  @"context names the column: %@", error.localizedFailureReason);
		NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
		XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(underlying.code, [testCase[@"code"] integerValue]);
		XCTAssertEqual(table.numberOfRows, (NSUInteger)0, @"the failed row is not counted");
	}

	// A valid row still materializes after the failures, and NULL is distinct
	// from zero and from the rejected empty text.
	NSError *error = nil;
	XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"amount": @"1158.38"} error:&error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"amount": [NSNull null]} error:&error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"amount": @"0"} error:&error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(table.numberOfRows, (NSUInteger)3);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)[table objectAtRow:0 column:0] stringValue]), @"1158.38");
	XCTAssertEqualObjects([table objectAtRow:1 column:0], [NSNull null]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)[table objectAtRow:2 column:0] stringValue]), @"0");

	// The bulk path used by the drivers has the same explicit failure.
	MADDataTableFast *bulk = [[MADDataTableFast alloc] initWithId:14 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:bulk];
	[bulk beginBulkInsert];
	error = nil;
	XCTAssertFalse([bulk addRowWithDataForFieldKeys:@{@"amount": @"not-a-number"} error:&error]);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertTrue([error.localizedFailureReason containsString:@"amount"], @"context names the column: %@", error.localizedFailureReason);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertEqual([bulk numberOfRows], (NSUInteger)0);
	error = nil;
	XCTAssertTrue([bulk addRowWithDataForFieldKeys:@{@"amount": @"0.005"} error:&error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([bulk numberOfRows], (NSUInteger)1);
	[bulk endBulkInsert];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)[bulk objectAtRow:0 column:0] stringValue]), @"0.005");
}

- (void)testBulkInsertMalformedRowPreservesExistingRowsAndDoesNotBindStaleValues {
	MADDataTableFast *bulk = [[MADDataTableFast alloc] initWithId:114 cacheDirectory:self.directory];
	MADDataColumn *label = [MADDataColumn newDataColumnWithIdentifier:@"label"];
	label.fieldName = label.identifier;
	label.type = MADDataTypeString;
	[bulk addColumn:label];
	[self decimalColumnNamed:@"amount" table:bulk];
	[bulk beginBulkInsert];
	NSError *error = nil;
	NSDictionary *firstRow = @{ @"label": @"first", @"amount": @"1.25" };
	XCTAssertTrue([bulk addRowWithDataForFieldKeys:firstRow error:&error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([bulk numberOfRows], (NSUInteger)1);
	error = nil;
	NSDictionary *badRow = @{ @"label": @"SECRET_SECOND", @"amount": @"not-a-number" };
	XCTAssertFalse([bulk addRowWithDataForFieldKeys:badRow error:&error],
				   @"the malformed middle row must not insert");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertEqualObjects(underlying.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @2);
	XCTAssertFalse([error.localizedDescription containsString:@"SECRET_SECOND"]);
	XCTAssertFalse([error.localizedFailureReason containsString:@"not-a-number"]);
	XCTAssertEqual([bulk numberOfRows], (NSUInteger)1);
	error = nil;
	NSDictionary *thirdRow = @{ @"label": @"third", @"amount": @"3.50" };
	XCTAssertTrue([bulk addRowWithDataForFieldKeys:thirdRow error:&error], @"%@", error);
	XCTAssertNil(error);
	[bulk endBulkInsert];
	XCTAssertEqual([bulk numberOfRows], (NSUInteger)2);
	XCTAssertEqualObjects([bulk objectAtRow:0 column:0], @"first");
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)[bulk objectAtRow:0 column:1] stringValue]), @"1.25");
	XCTAssertEqualObjects([bulk objectAtRow:1 column:0], @"third");
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)[bulk objectAtRow:1 column:1] stringValue]), @"3.5");
	XCTAssertFalse([bulk containsNonFiniteNumericValueWithDetail:NULL incomplete:NULL handled:NULL]);
}

- (void)testDecimalMaterializationPreservesMixedSourceExactValuesAndTotals {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:15 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:table];
	NSArray *sources = @[
		[NSDecimalNumber decimalNumberWithString:@"11111111111111111111111111111111111111"], // MySQL/PostgreSQL/SQL Server style
		@"-22222222222222222222222222222222222222",                                          // SQLite/canonical Decimal text
		[NSDecimalNumber decimalNumberWithString:@"33333333333333333333333333333333333333"],
		@42,                                                                                 // legacy numeric NSNumber
		@"0",
		[NSNull null],
	];
	for (id source in sources) {
		NSError *error = nil;
		XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"amount": source} error:&error], @"%@", error);
		XCTAssertNil(error);
	}
	NSArray<NSString *> *expected = @[
		@"11111111111111111111111111111111111111",
		@"-22222222222222222222222222222222222222",
		@"33333333333333333333333333333333333333",
		@"42",
		@"0",
	];
	for (NSUInteger i = 0; i < expected.count; i++) {
		id value = [table objectAtRow:i column:0];
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]], @"row %lu: %@", (unsigned long)i, value);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected[i]);
	}
	XCTAssertEqualObjects([table objectAtRow:5 column:0], [NSNull null], @"a genuine NULL survives materialization");

	NSString *columnKey = table.columnKeys[0];
	NSString *tableName = table.tableName;
	id sum = [table runSelectQuery:[self decimalAggregateQuery:
		[NSString stringWithFormat:@"SELECT mad_decimal_sum(%@) FROM %@", columnKey, tableName]]];
	XCTAssertTrue([sum isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)sum stringValue]),
						  @"22222222222222222222222222222222222264");
	id min = [table runSelectQuery:[self decimalAggregateQuery:
		[NSString stringWithFormat:@"SELECT mad_decimal_min(%@) FROM %@", columnKey, tableName]]];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)min stringValue]),
						  @"-22222222222222222222222222222222222222");
	id max = [table runSelectQuery:[self decimalAggregateQuery:
		[NSString stringWithFormat:@"SELECT mad_decimal_max(%@) FROM %@", columnKey, tableName]]];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)max stringValue]),
						  @"33333333333333333333333333333333333333");

	// Rounding ties: AVG uses six decimal places and rounds a half tie away from zero.
	MADDataTableFast *positiveTie = [[MADDataTableFast alloc] initWithId:16 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:positiveTie];
	[positiveTie addRowWithDataForFieldKeys:@{@"amount": @"0"}];
	[positiveTie addRowWithDataForFieldKeys:@{@"amount": @"0.000001"}];
	id positiveAverage = [positiveTie runSelectQuery:[self decimalAggregateQuery:
		[NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@", positiveTie.columnKeys[0], positiveTie.tableName]]];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)positiveAverage stringValue]), @"0.000001");

	MADDataTableFast *negativeTie = [[MADDataTableFast alloc] initWithId:17 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:negativeTie];
	[negativeTie addRowWithDataForFieldKeys:@{@"amount": @"0"}];
	[negativeTie addRowWithDataForFieldKeys:@{@"amount": @"-0.000001"}];
	id negativeAverage = [negativeTie runSelectQuery:[self decimalAggregateQuery:
		[NSString stringWithFormat:@"SELECT mad_decimal_avg(%@) FROM %@", negativeTie.columnKeys[0], negativeTie.tableName]]];
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)negativeAverage stringValue]), @"-0.000001");
}

- (void)testDecimalGroupKeyLookupRejectsMalformedDecimalExplicitly {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:18 cacheDirectory:self.directory];
	[self decimalColumnNamed:@"amount" table:table];
	[table addRowWithDataForFieldKeys:@{@"amount": @"1.00"}];
	[table addRowWithDataForFieldKeys:@{@"amount": @"2.50"}];
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"amount" ascending:YES]]];

	NSError *error = nil;
	NSArray *matches = [table objectsForGroupKeys:@[@"2.500"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(matches.count, (NSUInteger)1);

	error = nil;
	matches = [table objectsForGroupKeys:@[@"not-a-number"] error:&error];
	XCTAssertNil(matches);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorInvalidDecimal);
}

- (void)testNonFiniteValidationFastWalkMatchesEnumerablePath {
	MADDataTableFast *finite = [[MADDataTableFast alloc] initWithId:13 cacheDirectory:self.directory];
	MADDataColumn *amount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	amount.fieldName = amount.identifier;
	amount.type = MADDataTypeDecimal;
	[finite addColumn:amount];
	[finite addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"12.50"]}];
	NSString *detail = nil;
	BOOL incomplete = NO;
	BOOL handled = NO;
	BOOL found = [finite containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	XCTAssertTrue(handled);
	XCTAssertFalse(found);
	XCTAssertNil(detail);
	XCTAssertFalse(incomplete);

	MADDataTableFast *nonfinite = [[MADDataTableFast alloc] initWithId:14 cacheDirectory:self.directory];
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
	XCTAssertTrue(handled);
	XCTAssertTrue(found);
	XCTAssertNotNil(detail);
	XCTAssertNotEqual([detail rangeOfString:@"NaN"].location, NSNotFound);
	XCTAssertNotEqual([detail rangeOfString:@"amount"].location, NSNotFound);
	XCTAssertFalse(incomplete);

	MADDataTableFast *nulText = [[MADDataTableFast alloc] initWithId:15 cacheDirectory:self.directory];
	MADDataColumn *nulAmount = [MADDataColumn newDataColumnWithIdentifier:@"amount"];
	nulAmount.fieldName = nulAmount.identifier;
	nulAmount.type = MADDataTypeDecimal;
	[nulText addColumn:nulAmount];
	[nulText addRowWithDataForFieldKeys:@{@"amount": [NSDecimalNumber decimalNumberWithString:@"12.50"]}];
	XCTAssertTrue(MADSelectRawSetTextValue(nulText, "12\0NaN", 6), @"raw text row updated");
	detail = nil;
	incomplete = NO;
	handled = NO;
	found = [nulText containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	XCTAssertTrue(handled);
	XCTAssertFalse(found, @"bytes after an embedded NUL are not part of the value");
	XCTAssertNil(detail);
	XCTAssertFalse(incomplete);
}


#pragma mark - Row identifiers

// Rewrites one row's SQLite rowid through a bound statement, so the test can
// exercise ordinary, sparse, 32-bit-boundary and signed-extreme ids without
// depending on the insert path's allocation scheme.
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

- (MADDataTableFast *)rowIDTableWithId:(NSUInteger)tableId
							columnNames:(NSArray<NSString *> *)names
									 rows:(NSArray<NSArray<id> *> *)rows {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tableId cacheDirectory:self.directory];
	for (NSString *name in names) {
		MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:name];
		column.fieldName = name;
		column.type = MADDataTypeString;
		column.primaryKey = NO;
		column.notNull = NO;
		[table addColumn:column];
	}
	[table beginBulkInsert];
	for (NSArray<id> *row in rows) {
		NSMutableDictionary *values = [NSMutableDictionary dictionaryWithCapacity:names.count];
		[names enumerateObjectsUsingBlock:^(NSString *name, NSUInteger index, BOOL * __unused stop) {
			values[name] = row[index];
		}];
		XCTAssertTrue([table addRowWithDataForFieldKeys:values error:NULL]);
	}
	[table endBulkInsert];
	return table;
}

- (void)testRowIDReadsReturnExactSigned64BitValues {
	MADDataTableFast *table = [self rowIDTableWithId:301
										columnNames:@[@"name", @"note"]
											   rows:@[
		@[@"Alice", @"one"],
		@[@"Bob", @"two"],
		@[@"Cy", @"three"],
		@[@"Dee", @"four"],
	]];
	// Ordinary, above 32-bit, above 2^53 and the signed maximum.
	NSArray<NSNumber *> *rowIDs = @[
		[NSNumber numberWithLongLong:1LL],
		[NSNumber numberWithLongLong:2147483648LL],
		[NSNumber numberWithLongLong:9007199254740993LL],
		[NSNumber numberWithLongLong:9223372036854775807LL],
	];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		XCTAssertTrue(MADSelectUpdateRowID(table, (sqlite3_int64)(index + 1), rowIDs[index].longLongValue));
	}
	NSArray<NSString *> *names = @[@"Alice", @"Bob", @"Cy", @"Dee"];
	NSArray<NSString *> *notes = @[@"one", @"two", @"three", @"four"];

	for (NSUInteger pass = 0; pass < 2; pass++) {
		for (NSUInteger index = 0; index < rowIDs.count; index++) {
			NSNumber *rowID = rowIDs[index];
			NSUInteger unsignedRowID = (NSUInteger)rowID.longLongValue;
			NSError *error = nil;
			NSDictionary *cell = [table dataForRow:unsignedRowID column:@"name" error:&error];
			XCTAssertNil(error);
			XCTAssertEqualObjects(cell[@"name"], names[index]);
			XCTAssertEqualObjects(cell[MADIdentifierROWID], rowID);
			XCTAssertEqual(cell.count, (NSUInteger)2);

			error = nil;
			NSDictionary *row = [table dataForRow:unsignedRowID error:&error];
			XCTAssertNil(error);
			XCTAssertEqualObjects(row[@"name"], names[index]);
			XCTAssertEqualObjects(row[@"note"], notes[index]);
			XCTAssertEqualObjects(row[MADIdentifierROWID], rowID);
			XCTAssertEqual(row.count, (NSUInteger)3);
		}
	}

	// Enumerators and positional reads agree with the stored rowid.
	NSUInteger index = 0;
	for (NSDictionary *row in [table objectEnumerator]) {
		XCTAssertEqualObjects(row[@"name"], names[index]);
		XCTAssertEqualObjects(row[MADIdentifierROWID], rowIDs[index]);
		index++;
	}
	XCTAssertEqual(index, (NSUInteger)4);
	index = 0;
	for (NSDictionary *row in [table enumeratorForAllObjectsSorted]) {
		XCTAssertEqualObjects(row[@"name"], names[index]);
		XCTAssertEqualObjects(row[MADIdentifierROWID], rowIDs[index]);
		index++;
	}
	XCTAssertEqual(index, (NSUInteger)4);
	NSMutableSet *enumeratedRowIDs = [NSMutableSet set];
	for (NSNumber *rowID in [table enumeratorForAllObjectsSortedRowIdOnly]) {
		[enumeratedRowIDs addObject:rowID];
	}
	XCTAssertEqualObjects(enumeratedRowIDs, [NSSet setWithArray:rowIDs]);
	for (NSUInteger position = 0; position < rowIDs.count; position++) {
		NSDictionary *row = [table objectAtRow:position];
		XCTAssertEqualObjects(row[@"name"], names[position]);
		XCTAssertEqualObjects(row[MADIdentifierROWID], rowIDs[position]);
		XCTAssertEqualObjects([table objectAtRow:position column:0], names[position]);
	}

	// Reordered results keep the rowid attached to the same row.
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO]]];
	NSArray<NSString *> *reversedNames = @[@"Dee", @"Cy", @"Bob", @"Alice"];
	NSArray<NSNumber *> *reversedRowIDs = @[rowIDs[3], rowIDs[2], rowIDs[1], rowIDs[0]];
	index = 0;
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		XCTAssertEqualObjects(row[@"name"], reversedNames[index]);
		XCTAssertEqualObjects(row[MADIdentifierROWID], reversedRowIDs[index]);
		index++;
	}
	XCTAssertEqual(index, (NSUInteger)4);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @"Dee");
	XCTAssertEqualObjects([table objectAtRow:0][MADIdentifierROWID], rowIDs[3]);

	NSError *error = nil;
	NSArray<NSDictionary *> *groupRows = [table objectsForGroupKeys:@[@"Cy"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(groupRows.count, (NSUInteger)1);
	XCTAssertEqualObjects(groupRows.firstObject[@"name"], @"Cy");
	XCTAssertEqualObjects(groupRows.firstObject[@"note"], @"three");
	XCTAssertEqualObjects(groupRows.firstObject[MADIdentifierROWID], rowIDs[2]);

	// A missing row is absent, not an error, through both read shapes.
	error = nil;
	XCTAssertNil([table dataForRow:(NSUInteger)9007199254740992ULL error:&error]);
	XCTAssertNil(error);
	error = nil;
	XCTAssertNil([table dataForRow:(NSUInteger)9007199254740992ULL column:@"name" error:&error]);
	XCTAssertNil(error);
}

- (void)testRowIDReadsPreserveSignedBoundariesAndNegativeIDs {
	MADDataTableFast *table = [self rowIDTableWithId:302
										columnNames:@[@"name", @"note"]
											   rows:@[
		@[@"A", @"1"],
		@[@"B", @"2"],
		@[@"C", @"3"],
		@[@"D", @"4"],
		@[@"E", @"5"],
		@[@"F", @"6"],
	]];
	NSArray<NSNumber *> *rowIDs = @[
		[NSNumber numberWithLongLong:-2147483649LL],
		[NSNumber numberWithLongLong:-2147483648LL],
		[NSNumber numberWithLongLong:2147483647LL],
		[NSNumber numberWithLongLong:4294967295LL],
		[NSNumber numberWithLongLong:LLONG_MIN],
		[NSNumber numberWithLongLong:LLONG_MAX],
	];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		XCTAssertTrue(MADSelectUpdateRowID(table, (sqlite3_int64)(index + 1), rowIDs[index].longLongValue));
	}
	NSMutableSet *enumeratedRowIDs = [NSMutableSet set];
	for (NSNumber *rowID in [table enumeratorForAllObjectsSortedRowIdOnly]) {
		[enumeratedRowIDs addObject:rowID];
	}
	XCTAssertEqualObjects(enumeratedRowIDs, [NSSet setWithArray:rowIDs]);
	NSArray<NSString *> *names = @[@"A", @"B", @"C", @"D", @"E", @"F"];
	for (NSUInteger index = 0; index < rowIDs.count; index++) {
		NSNumber *rowID = rowIDs[index];
		NSUInteger unsignedRowID = (NSUInteger)rowID.longLongValue;
		NSError *error = nil;
		NSDictionary *cell = [table dataForRow:unsignedRowID column:@"name" error:&error];
		XCTAssertNil(error);
		XCTAssertEqualObjects(cell[@"name"], names[index]);
		XCTAssertEqualObjects(cell[MADIdentifierROWID], rowID);
		error = nil;
		NSDictionary *row = [table dataForRow:unsignedRowID error:&error];
		XCTAssertNil(error);
		XCTAssertEqualObjects(row[@"name"], names[index]);
		XCTAssertEqualObjects(row[MADIdentifierROWID], rowID);
	}
	// The last row is LLONG_MAX: negative minimum and maximum both round-trip.
	NSError *error = nil;
	NSDictionary *minimum = [table dataForRow:(NSUInteger)LLONG_MIN column:@"name" error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(minimum[@"name"], @"E");
	XCTAssertEqualObjects(minimum[MADIdentifierROWID], [NSNumber numberWithLongLong:LLONG_MIN]);
	NSDictionary *maximum = [table dataForRow:(NSUInteger)LLONG_MAX error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(maximum[@"name"], @"F");
	XCTAssertEqualObjects(maximum[MADIdentifierROWID], [NSNumber numberWithLongLong:LLONG_MAX]);

	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO]]];
	NSArray<NSDictionary *> *groupRows = [table objectsForGroupKeys:@[@"E"] error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(groupRows.count, (NSUInteger)1);
	XCTAssertEqualObjects(groupRows.firstObject[@"name"], @"E");
	XCTAssertEqualObjects(groupRows.firstObject[MADIdentifierROWID], [NSNumber numberWithLongLong:LLONG_MIN]);
}

- (void)testRowIDReadsPreserveNullErrorAndRepeatedReadSemantics {
	MADDataTableFast *table = [self rowIDTableWithId:303
										columnNames:@[@"name", @"note"]
											   rows:@[
		@[[NSNull null], @"null-name"],
		@[@"Bob", [NSNull null]],
	]];
	XCTAssertTrue(MADSelectUpdateRowID(table, 1, 9007199254740993LL));

	NSError *error = nil;
	NSDictionary *cell = [table dataForRow:(NSUInteger)9007199254740993ULL column:@"name" error:&error];
	XCTAssertNil(error);
	XCTAssertTrue(cell[@"name"] == [NSNull null]);
	XCTAssertEqualObjects(cell[MADIdentifierROWID], @(9007199254740993LL));
	XCTAssertEqual(cell.count, (NSUInteger)2);
	NSDictionary *row = [table dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	XCTAssertNil(error);
	XCTAssertTrue(row[@"name"] == [NSNull null]);
	XCTAssertEqualObjects(row[@"note"], @"null-name");
	XCTAssertEqualObjects(row[MADIdentifierROWID], @(9007199254740993LL));

	NSDictionary *secondRow = [table dataForRow:2 error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(secondRow[@"name"], @"Bob");
	XCTAssertTrue(secondRow[@"note"] == [NSNull null]);
	XCTAssertEqualObjects(secondRow[MADIdentifierROWID], @2);

	// Repeated read after another row and after a miss still answers the truth
	// through both the cached-statement and last-row paths.
	error = nil;
	XCTAssertNil([table dataForRow:77 error:&error]);
	XCTAssertNil(error);
	error = nil;
	NSDictionary *repeat = [table dataForRow:(NSUInteger)9007199254740993ULL column:@"note" error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(repeat[@"note"], @"null-name");
	XCTAssertEqualObjects(repeat[MADIdentifierROWID], @(9007199254740993LL));

	error = nil;
	XCTAssertNil([table dataForRow:1 column:@"no-such-column" error:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, (NSInteger)8927);
	error = nil;
	XCTAssertNil([table dataForRow:77 column:@"name" error:&error]);
	XCTAssertNil(error);
}

static NSString *MADSelectStringValue(NSString *name) {
	return [@"value-" stringByAppendingString:name];
}

- (void)testRowIDReadsDoNotConfuseRowidLikeColumnNames {
	// SQLite's rowid aliases (rowid, oid, _rowid_) and case variants are ordinary
	// public field names here: the cache stores them in generated c<hash> columns,
	// so neither they nor their values can shadow the projected rowid.
	NSArray<NSString *> *names = @[@"rowid", @"oid", @"_rowid_", @"RowId", @"row_id", @"rowid_value"];
	NSMutableArray *values = [NSMutableArray array];
	for (NSString *name in names) [values addObject:MADSelectStringValue(name)];
	MADDataTableFast *table = [self rowIDTableWithId:304
										columnNames:names
											   rows:@[values]];
	XCTAssertTrue(MADSelectUpdateRowID(table, 1, 9007199254740993LL));

	NSError *error = nil;
	NSDictionary *row = [table dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(row[MADIdentifierROWID], @(9007199254740993LL));
	for (NSString *name in names) {
		XCTAssertEqualObjects(row[name], MADSelectStringValue(name));
		NSError *cellError = nil;
		NSDictionary *cell = [table dataForRow:(NSUInteger)9007199254740993ULL column:name error:&cellError];
		XCTAssertNil(cellError);
		XCTAssertEqualObjects(cell[name], MADSelectStringValue(name));
		XCTAssertEqualObjects(cell[MADIdentifierROWID], @(9007199254740993LL));
	}
	NSDictionary *enumerated = [[table objectEnumerator] nextObject];
	XCTAssertEqualObjects(enumerated[MADIdentifierROWID], @(9007199254740993LL));
	for (NSString *name in names) {
		XCTAssertEqualObjects(enumerated[name], MADSelectStringValue(name));
	}
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"oid" ascending:YES]]];
	NSDictionary *groupRow = [table objectsForGroupKeys:@[MADSelectStringValue(@"oid")] error:&error].firstObject;
	XCTAssertNil(error);
	XCTAssertEqualObjects(groupRow[@"oid"], MADSelectStringValue(@"oid"));
	XCTAssertEqualObjects(groupRow[MADIdentifierROWID], @(9007199254740993LL));

	// A column whose public identifier is literally MADIdentifierROWID still
	// preserves its value in the row dictionary: the rowid key is written first
	// and the column value takes precedence, so content reads never see the id.
	MADDataTableFast *colliding = [self rowIDTableWithId:305
											columnNames:@[@"ROWID", @"other"]
												   rows:@[@[@"field-value", @"other-value"]]];
	XCTAssertTrue(MADSelectUpdateRowID(colliding, 1, 9007199254740993LL));
	NSDictionary *collidingRow = [colliding dataForRow:(NSUInteger)9007199254740993ULL error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(collidingRow[@"ROWID"], @"field-value");
	XCTAssertEqualObjects(collidingRow[@"other"], @"other-value");
	NSDictionary *collidingCell = [colliding dataForRow:(NSUInteger)9007199254740993ULL column:@"ROWID" error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(collidingCell[@"ROWID"], @"field-value");
}

#pragma mark - Exact value policy on the optimized and reference paths

- (MADDataTableFast *)singleColumnTableWithId:(NSUInteger)tableId
												type:(MADDataType)type
												name:(NSString *)name {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:tableId cacheDirectory:self.directory];
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:name];
	column.fieldName = column.identifier;
	column.type = type;
	column.primaryKey = NO;
	column.notNull = NO;
	[table addColumn:column];
	return table;
}

- (NSDictionary *)rawColumnInTable:(MADDataTableFast *)table row:(NSUInteger)row {
	NSDictionary *result = @{};
	sqlite3 *database = NULL;
	if (sqlite3_open(table.rowDatabaseURL.path.UTF8String, &database) != SQLITE_OK) {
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

- (void)testOptimizedAndReferencePathsRejectNonFiniteFloatingValues {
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
			MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:type name:@"value"];
			if (bulk) [table beginBulkInsert];
			for (NSNumber *value in nonFinite) {
				NSError *error = nil;
				XCTAssertFalse([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
					@"%@ non-finite must not be bound", NSStringFromMADDataType(type));
				XCTAssertNotNil(error);
				XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
				XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
				NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
				XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
				XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorUnrepresentableFloatingValue);
				XCTAssertEqual(table.numberOfRows, (NSUInteger)0);
				MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type
																					fieldIndex:0 value:value];
				XCTAssertNotNil(binding.error);
				XCTAssertNil(binding.value, @"a rejected non-finite value is never SQL NULL");
			}
			if (bulk) [table endBulkInsert];
			XCTAssertEqual(table.numberOfRows, (NSUInteger)0);
			XCTAssertEqualObjects([self rawColumnInTable:table row:0], @{});
		}
	}
}

- (void)testOptimizedAndReferenceFloatingPathsRejectNegativeZeroAndPreserveOrdinaryFloats {
	NSArray<NSNumber *> *values = @[
		[NSNumber numberWithDouble:0.0],
		[NSNumber numberWithDouble:1.25],
		[NSNumber numberWithDouble:-2.5],
	];
	NSNumber *negativeZero = [NSNumber numberWithDouble:-0.0];
	XCTAssertEqual(signbit(negativeZero.doubleValue), 1);
	NSUInteger tableId = 120;
	NSArray<NSNumber *> *types = @[@(MADDataTypeDouble), @(MADDataTypeFloat), @(MADDataTypeNumber)];
	for (NSNumber *boxedType in types) {
		MADDataType type = (MADDataType)boxedType.integerValue;
		for (NSNumber *bulkBox in @[@YES, @NO]) {
			BOOL bulk = bulkBox.boolValue;
			MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:type name:@"value"];
			if (bulk) [table beginBulkInsert];
			for (NSNumber *value in values) {
				NSError *error = nil;
				XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": value} error:&error], @"%@", error);
			}
			NSError *error = nil;
			XCTAssertFalse([table addRowWithDataForFieldKeys:@{@"value": negativeZero} error:&error],
				@"negative zero must not be normalized silently");
			XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
			XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
			NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
			XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
			XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorUnrepresentableFloatingValue);
			XCTAssertEqualObjects(underlying.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @1,
				@"rejected row keeps column attribution");
			XCTAssertEqual(table.numberOfRows, values.count, @"rejected row must not be counted");
			NSError *recoveryError = nil;
			XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": @(-3.5)} error:&recoveryError],
				@"statement recovers after refusal: %@", recoveryError);
			if (bulk) [table endBulkInsert];
			XCTAssertEqual(table.numberOfRows, values.count + 1);
			NSArray<NSNumber *> *expected = [values arrayByAddingObject:@(-3.5)];
			for (NSUInteger index = 0; index < expected.count; index++) {
				NSNumber *read = [table objectAtRow:index column:0];
				XCTAssertTrue([read isKindOfClass:[NSNumber class]], @"row %lu", (unsigned long)index);
				XCTAssertEqual(read.doubleValue, expected[index].doubleValue, @"row %lu", (unsigned long)index);
				if (expected[index].doubleValue == 0.0) {
					XCTAssertEqual(signbit(read.doubleValue), 0, @"row %lu", (unsigned long)index);
				}
				NSDictionary *raw = [self rawColumnInTable:table row:index];
				int expectedStorage = (type == MADDataTypeNumber && expected[index].doubleValue == 0.0)
					? SQLITE_INTEGER : SQLITE_FLOAT;
				XCTAssertEqualObjects(raw[@"storage"], @(expectedStorage), @"row %lu", (unsigned long)index);
				if (expectedStorage == SQLITE_FLOAT) {
					XCTAssertEqual([raw[@"double"] doubleValue], expected[index].doubleValue, @"row %lu", (unsigned long)index);
				} else {
					XCTAssertEqualObjects(raw[@"integer"], @0, @"row %lu", (unsigned long)index);
				}
			}
			XCTAssertEqualObjects([self rawColumnInTable:table row:expected.count], @{});
		}
	}
}

- (void)testOptimizedAndReferenceIntegerPathsRejectFractionsLimitsAndUnsignedOverflow {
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
		MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:MADDataTypeInteger name:@"value"];
		if (bulk) [table beginBulkInsert];
		for (NSUInteger index = 0; index < accepted.count; index++) {
			NSError *error = nil;
			XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": accepted[index]} error:&error],
				@"accepted[%lu]: %@", (unsigned long)index, error);
			XCTAssertNil(error);
		}
		for (id value in rejected) {
			NSError *error = nil;
			XCTAssertFalse([table addRowWithDataForFieldKeys:@{@"value": value} error:&error],
				@"rejected value must not convert: %@", value);
			XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
			XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
			NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
			XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
			XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorUnrepresentableIntegerValue);
			MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger
																									fieldIndex:0 value:value];
			XCTAssertNotNil(binding.error, @"reference binding refuses %@", value);
			XCTAssertNil(binding.value);
		}
		if (bulk) [table endBulkInsert];
		XCTAssertEqual(table.numberOfRows, accepted.count);
		for (NSUInteger index = 0; index < accepted.count; index++) {
			XCTAssertEqual([[table objectAtRow:index column:0] longLongValue], acceptedValues[index].longLongValue,
				@"accepted[%lu]", (unsigned long)index);
			NSDictionary *raw = [self rawColumnInTable:table row:index];
			XCTAssertEqualObjects(raw[@"storage"], @(SQLITE_INTEGER), @"accepted[%lu]", (unsigned long)index);
			XCTAssertEqualObjects(raw[@"integer"], acceptedValues[index], @"accepted[%lu]", (unsigned long)index);
		}
	}
}

- (void)testOptimizedAndReferenceTextPathsPreserveEmbeddedNulUnicodeEmptyAndNull {
	NSArray *values = @[@"A\0B", @"café 😀 漢字", @"", [NSNull null], @"A\0B"];
	NSArray<NSData *> *expectedBytes = @[
		[@"A\0B" dataUsingEncoding:NSUTF8StringEncoding],
		[@"café 😀 漢字" dataUsingEncoding:NSUTF8StringEncoding],
		[NSData data],
		[NSData data],
		[@"A\0B" dataUsingEncoding:NSUTF8StringEncoding],
	];
	XCTAssertEqual(expectedBytes[0].length, (NSUInteger)3);
	NSUInteger tableId = 160;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:MADDataTypeString name:@"value"];
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": value} error:&error], @"%@", error);
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < values.count; index++) {
			id read = [table objectAtRow:index column:0];
			XCTAssertEqualObjects(read, values[index], @"row %lu", (unsigned long)index);
			NSDictionary *raw = [self rawColumnInTable:table row:index];
			if ([values[index] isKindOfClass:[NSNull class]]) {
				XCTAssertEqualObjects(raw[@"storage"], @(SQLITE_NULL));
			} else {
				XCTAssertEqualObjects(raw[@"storage"], @(SQLITE3_TEXT));
				XCTAssertEqualObjects(raw[@"bytes"], expectedBytes[index], @"row %lu stored bytes", (unsigned long)index);
			}
		}
	}
}

- (void)testOptimizedAndReferenceBlobPathsDistinguishEmptyZeroByteAndNull {
	NSData *emptyWithNullPointer = [[NSData alloc] initWithBytes:NULL length:0];
	uint8_t bytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	NSData *zeroByteBlob = [NSData dataWithBytes:bytes length:sizeof(bytes)];
	NSData *emptyWithPointer = [NSData dataWithBytes:"" length:0];
	NSArray *values = @[emptyWithNullPointer, zeroByteBlob, [NSNull null], emptyWithPointer];
	NSUInteger tableId = 180;
	for (NSNumber *bulkBox in @[@YES, @NO]) {
		BOOL bulk = bulkBox.boolValue;
		MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:MADDataTypeBlob name:@"value"];
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": value} error:&error], @"%@", error);
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < values.count; index++) {
			id read = [table objectAtRow:index column:0];
			XCTAssertEqualObjects(read, values[index], @"row %lu", (unsigned long)index);
			NSDictionary *raw = [self rawColumnInTable:table row:index];
			if ([values[index] isKindOfClass:[NSNull class]]) {
				XCTAssertEqualObjects(raw[@"storage"], @(SQLITE_NULL));
			} else {
				XCTAssertEqualObjects(raw[@"storage"], @(SQLITE_BLOB));
				XCTAssertEqualObjects(raw[@"bytes"], values[index], @"row %lu", (unsigned long)index);
			}
		}
	}
	MADDataTableFast *oversized = [self singleColumnTableWithId:tableId++ type:MADDataTypeBlob name:@"value"];
	NSError *error = nil;
	XCTAssertFalse([oversized addRowWithDataForFieldKeys:@{@"value": [MADFastTestOversizedData new]} error:&error]);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorUnrepresentableBlobValue);
	XCTAssertEqual(oversized.numberOfRows, (NSUInteger)0);
}

- (void)testOptimizedAndReferenceDecimalPathsPreserveExactAndScaleSensitiveValues {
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
		MADDataTableFast *table = [self singleColumnTableWithId:tableId++ type:MADDataTypeDecimal name:@"value"];
		if (bulk) [table beginBulkInsert];
		for (id value in values) {
			NSError *error = nil;
			XCTAssertTrue([table addRowWithDataForFieldKeys:@{@"value": value} error:&error], @"%@", error);
		}
		if (bulk) [table endBulkInsert];
		for (NSUInteger index = 0; index < expected.count; index++) {
			id read = [table objectAtRow:index column:0];
			XCTAssertTrue([read isKindOfClass:[NSDecimalNumber class]], @"row %lu: %@", (unsigned long)index, [read class]);
			XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)read stringValue]), expected[index],
				@"row %lu", (unsigned long)index);
			NSDictionary *raw = [self rawColumnInTable:table row:index];
			XCTAssertEqualObjects(raw[@"storage"], @(SQLITE3_TEXT));
			XCTAssertEqualObjects(raw[@"bytes"], [expected[index] dataUsingEncoding:NSUTF8StringEncoding],
				@"row %lu stored decimal bytes", (unsigned long)index);
		}
	}
}

@end
