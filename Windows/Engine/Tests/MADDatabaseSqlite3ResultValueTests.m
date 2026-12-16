//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDatabaseSqlite3ResultValueTests.m
//  Linux/Tests
//
//  Ported from MADSqlite3Tests/MADDatabaseSqlite3ResultValueTests.m: coverage for
//  the two result-value factories on MADDatabaseSqlite3, driven against a real
//  in-memory sqlite3 database.  The untyped factory is the hot path every fast
//  table and enumerator read goes through; the cast factory is its declared-type
//  sibling.
//
//  One case is deliberately NOT exercised: the cast factory's text-family branches
//  call free() on the pointer sqlite3_column_text hands back, which belongs to the
//  statement -- calling them would corrupt the heap rather than fail a test.  See
//  docs/project/registers/BUGS.md.
//
//  MADDatabaseResultValue (MADSqlite3/Source/MADDatabaseResultValue.m) is a dead
//  near-copy of these two methods: the file is in no target's Sources phase, so the
//  class is in no binary and cannot be linked against.  Also recorded in docs/project/registers/BUGS.md.
//
//  The XCTest setUp/tearDown pair is per-test fixture helpers here.  A fixture that
//  cannot be built fails its test and stops it there, rather than letting every
//  assertion below dereference a NULL statement.
//

#import "MADTestSupport.h"

#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/sqlite3.h>

#import <math.h>

#pragma mark - Fixture

// The Xcode suite's -setUp: an in-memory database with one row of every column
// type the factories branch on, already stepped to that row.
typedef struct {
	sqlite3 *database;
	sqlite3_stmt *statement;
} MADResultValueFixture;

static BOOL MADResultValueFixtureOpen(MADResultValueFixture *fixture) {
	fixture->database = NULL;
	fixture->statement = NULL;
	if (sqlite3_open(":memory:", &fixture->database) != SQLITE_OK) {
		return NO;
	}
	if (sqlite3_exec(fixture->database,
					 "CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT);"
					 "INSERT INTO t VALUES (42, 1.5, 'hello', x'0102', NULL);",
					 NULL, NULL, NULL) != SQLITE_OK) {
		return NO;
	}
	if (sqlite3_prepare_v2(fixture->database, "SELECT i, r, s, b, n FROM t", -1, &fixture->statement, NULL) != SQLITE_OK) {
		return NO;
	}
	return sqlite3_step(fixture->statement) == SQLITE_ROW;
}

static void MADResultValueFixtureClose(MADResultValueFixture *fixture) {
	sqlite3_finalize(fixture->statement);
	fixture->statement = NULL;
	sqlite3_close(fixture->database);
	fixture->database = NULL;
}

#pragma mark - Untyped factory (the hot path)

static void testUntypedFactoryMapsEverySqliteColumnType(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSObject *integer = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:0];
	MAD_PASS([integer isKindOfClass:[NSNumber class]], "the integer column is a number");
	MAD_PASS_EQUAL(integer, @42, "the integer column's value");

	NSObject *real = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:1];
	MAD_PASS([real isKindOfClass:[NSNumber class]], "the real column is a number");
	MAD_PASS(fabs([(NSNumber *)real doubleValue] - 1.5) < 0.0001, "the real column's value");

	NSObject *text = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:2];
	MAD_PASS([text isKindOfClass:[NSString class]], "the text column is a string");
	MAD_PASS_EQUAL(text, @"hello", "the text column's value");

	NSObject *blob = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:3];
	MAD_PASS([blob isKindOfClass:[NSData class]], "the blob column is data");
	MAD_PASS(((NSData *)blob).length == (NSUInteger)2, "the blob column's length");

	NSObject *null = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:4];
	MAD_PASS_EQUAL(null, [NSNull null], "the null column is NSNull");

	MADResultValueFixtureClose(&fixture);
}

#pragma mark - Declared-type factory, numeric and blob branches

static void testCastFactoryMapsTheNumericFamily(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSNumber *integer = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																forColumnNumber:0
																	   withType:MADDataTypeInteger];
	MAD_PASS_EQUAL(integer, @42, "the declared integer's value");

	NSNumber *asLong = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															   forColumnNumber:0
																	  withType:MADDataTypeLong];
	MAD_PASS_EQUAL(asLong, @42, "the declared long's value");

	NSNumber *asShort = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																forColumnNumber:0
																	   withType:MADDataTypeShort];
	MAD_PASS(asShort.intValue == 42, "the declared short's value");

	NSNumber *real = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															 forColumnNumber:1
																	withType:MADDataTypeDouble];
	MAD_PASS(fabs(real.doubleValue - 1.5) < 0.0001, "the declared double's value");

	NSNumber *asDecimal = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																  forColumnNumber:1
																		 withType:MADDataTypeDecimal];
	MAD_PASS(fabs(asDecimal.doubleValue - 1.5) < 0.0001, "the declared decimal's value");

	MADResultValueFixtureClose(&fixture);
}

static void testCastFactoryReadsBlobs(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSData *blob = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
														 forColumnNumber:3
																withType:MADDataTypeBlob];
	MAD_PASS([blob isKindOfClass:[NSData class]], "the declared blob is data");
	MAD_PASS(blob.length == (NSUInteger)2, "the declared blob's length");

	NSData *asImage = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															forColumnNumber:3
																   withType:MADDataTypeImage];
	MAD_PASS(asImage.length == (NSUInteger)2, "the declared image's length");

	MADResultValueFixtureClose(&fixture);
}

static void testCastFactoryAnswersNullForUnknownAndNullTypes(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSObject *unknown = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
													forColumnNumber:2
														   withType:MADDataTypeUnknown];
	MAD_PASS_EQUAL(unknown, [NSNull null], "an unknown declared type is NSNull");

	NSObject *nullType = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
													 forColumnNumber:4
															withType:MADDataTypeNull];
	MAD_PASS_EQUAL(nullType, [NSNull null], "a null declared type is NSNull");

	MADResultValueFixtureClose(&fixture);
}

#pragma mark - Declared-type factory, exact decimal

static void testCastFactoryReadsExactDecimalTextWithoutDoubleRounding(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "the in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE d (v TEXT);"
		"INSERT INTO d VALUES ('1234567890123456789012345678.0123456789'), ('not-a-number');",
		NULL, NULL, NULL) == SQLITE_OK, "the decimal fixture inserts");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT v FROM d", -1, &statement, NULL) == SQLITE_OK, "the select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the first row is ready");
	NSObject *exact = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
															  forColumnNumber:0
																	 withType:MADDataTypeDecimal];
	MAD_PASS([exact isKindOfClass:[NSDecimalNumber class]], "exact decimal text becomes NSDecimalNumber");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)exact stringValue]),
				   @"1234567890123456789012345678.0123456789", "the exact digits survive the cast");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the second row is ready");
	NSObject *malformed = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																   forColumnNumber:0
																		  withType:MADDataTypeDecimal];
	MAD_PASS([malformed isKindOfClass:[NSString class]], "malformed decimal text must not become a number");
	MAD_PASS_EQUAL(malformed, @"not-a-number", "the malformed token is preserved");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

#pragma mark - Declared-type factory, date/time fall-through

static void testCastFactoryDateFamilyOnANonTextColumnAnswersNothing(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	// The date/time family falls to the default branch, which only answers when the
	// column actually holds text; on anything else the strong local stays nil.  The
	// header declares the return nonnull, so this documents the gap.
	NSObject *dateOnInteger = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
														  forColumnNumber:0
																 withType:MADDataTypeDate];
	MAD_PASS(dateOnInteger == nil, "the date family on a non-text column answers nothing");

	MADResultValueFixtureClose(&fixture);
}


#pragma mark - Exact text and blob boundaries

static void testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (s TEXT, e BLOB, b BLOB, n TEXT);", NULL, NULL, NULL) == SQLITE_OK,
		"exact-value table is created");
	MAD_PASS(sqlite3_prepare_v2(database,
		"INSERT INTO v VALUES (?, ?, ?, ?);", -1, &statement, NULL) == SQLITE_OK,
		"insert prepares");
	const char textBytes[] = {'A', '\0', 'B'};
	MAD_PASS(sqlite3_bind_text(statement, 1, textBytes, 3, SQLITE_TRANSIENT) == SQLITE_OK,
		"embedded NUL text binds");
	MAD_PASS(sqlite3_bind_blob(statement, 2, "", 0, SQLITE_TRANSIENT) == SQLITE_OK,
		"empty blob binds");
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	MAD_PASS(sqlite3_bind_blob(statement, 3, blobBytes, 5, SQLITE_TRANSIENT) == SQLITE_OK,
		"zero-byte blob binds");
	MAD_PASS(sqlite3_bind_text(statement, 4, "", 0, SQLITE_TRANSIENT) == SQLITE_OK,
		"empty text binds");
	MAD_PASS(sqlite3_step(statement) == SQLITE_DONE, "exact-value row is inserted");
	sqlite3_finalize(statement);
	statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT s, e, b, n FROM v;", -1, &statement, NULL) == SQLITE_OK,
		"select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "exact-value row is read");

	NSString *embedded = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0];
	MAD_PASS([embedded isKindOfClass:[NSString class]], "embedded-NUL value is text");
	MAD_PASS_EQUAL(embedded, @"A\0B", "embedded-NUL value keeps all three characters");
	MAD_PASS(embedded.length == (NSUInteger)3, "embedded-NUL text has length three");

	NSData *empty = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	MAD_PASS([empty isKindOfClass:[NSData class]], "a zero-length blob is not SQL NULL");
	MAD_PASS(empty.length == (NSUInteger)0, "empty blob has length zero");

	NSData *zeroBytes = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:2];
	MAD_PASS([zeroBytes isKindOfClass:[NSData class]], "zero-byte blob is data");
	MAD_PASS_EQUAL(zeroBytes, [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)],
		"zero-byte blob keeps its exact bytes");

	NSString *emptyText = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:3];
	MAD_PASS([emptyText isKindOfClass:[NSString class]], "empty text is a string");
	MAD_PASS_EQUAL(emptyText, @"", "empty text stays empty");

	NSString *castText = (NSString *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																  forColumnNumber:0
																		 withType:MADDataTypeString];
	MAD_PASS_EQUAL(castText, embedded, "cast text keeps embedded NUL");
	NSData *castEmpty = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																forColumnNumber:1
																	 withType:MADDataTypeBlob];
	MAD_PASS([castEmpty isKindOfClass:[NSData class]], "cast empty blob is data");
	MAD_PASS(castEmpty.length == (NSUInteger)0, "cast empty blob has length zero");
	NSData *castZero = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
															   forColumnNumber:2
																	withType:MADDataTypeBlob];
	MAD_PASS_EQUAL(castZero, zeroBytes, "cast zero-byte blob keeps exact bytes");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

static void testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (t TEXT, b BLOB); INSERT INTO v VALUES (NULL, NULL), ('', x'');",
		NULL, NULL, NULL) == SQLITE_OK, "NULL and empty fixture is created");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT t, b FROM v ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK,
		"select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "NULL row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], [NSNull null],
		"NULL text stays NSNull");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1], [NSNull null],
		"NULL blob stays NSNull");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "empty row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], @"",
		"empty text is not NULL");
	NSData *emptyBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	MAD_PASS([emptyBlob isKindOfClass:[NSData class]], "empty blob is not NULL");
	MAD_PASS(emptyBlob.length == (NSUInteger)0, "empty blob has zero length");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

MAD_TEST_MAIN("MADDatabaseSqlite3ResultValueTests",
	MAD_TEST(testUntypedFactoryMapsEverySqliteColumnType),
	MAD_TEST(testCastFactoryMapsTheNumericFamily),
	MAD_TEST(testCastFactoryReadsBlobs),
	MAD_TEST(testCastFactoryAnswersNullForUnknownAndNullTypes),
	MAD_TEST(testCastFactoryReadsExactDecimalTextWithoutDoubleRounding),
	MAD_TEST(testCastFactoryDateFamilyOnANonTextColumnAnswersNothing),
	MAD_TEST(testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes),
	MAD_TEST(testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob));
