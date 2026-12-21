//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDatabaseSqlite3BindingTests.m
//  Linux/Tests
//
//  Ported from MADSqlite3Tests/MADDatabaseSqlite3BindingTests.m: the cache's
//  bind path -- a value bound under a column's declared MADDataType, and the
//  storage class it lands in.  Every pair is driven through MADDatabaseDataBinding
//  and -bindStatement:withBindings: into a NONE-affinity column, so what
//  sqlite3_column_type reports is exactly the class the bind stored -- no
//  affinity conversion.  See docs/project/registers/BUGS.md, "MADReportFormatter compares untyped
//  values through id" (the canonical-class contract).
//
//  Two tranches.  "Characterization" pins the pairs whose stored form the
//  contract keeps; "Contract" pins the pairs the contract changes.
//

#import "MADTestSupport.h"

#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/sqlite3.h>
#include <string.h>
#include <math.h>

// One round trip: bind one value under its declared type into a NONE-affinity
// column, then answer what the untyped reader gives back for the stored cell,
// with the raw storage class out.
static id MADBindStoredValue(sqlite3 *database, MADDatabaseSqlite3 *sqliteDatabase,
							 MADDataType type, id value, int *outStorageClass) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:value];
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL) == SQLITE_OK,
			 "the insert prepares");
	if (statement == NULL) return nil;
	[sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
	sqlite3_step(statement);
	sqlite3_finalize(statement);

	MAD_PASS(sqlite3_prepare_v2(database, "SELECT c FROM t;", -1, &statement, NULL) == SQLITE_OK, "the select prepares");
	if (statement == NULL) return nil;
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the select has a row");
	int storage = sqlite3_column_type(statement, 0);
	id stored = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0];
	sqlite3_finalize(statement);
	sqlite3_exec(database, "DELETE FROM t;", NULL, NULL, NULL);

	if (outStorageClass != NULL) *outStorageClass = storage;
	return stored;
}

static MADDatabaseDataBinding *MADMalformedBinding(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

#pragma mark - Characterization (the pairs the contract keeps)

static void testNullValuesStoreNull(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeString, [NSNull null], &storage);
	MAD_PASS(storage == SQLITE_NULL, "a null value stores NULL");
	MAD_PASS(stored == [NSNull null], "the reader answers NSNull");

	sqlite3_close(database);
}

static void testBlobDataStoresABlob(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeBlob, data, &storage);
	MAD_PASS(storage == SQLITE_BLOB, "blob data stores a BLOB");
	MAD_PASS([stored isKindOfClass:[NSData class]], "the reader answers NSData");
	MAD_PASS_EQUAL(stored, data, "the bytes survive");

	sqlite3_close(database);
}

static void testStringTextStoresText(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeString, @"hello", &storage);
	MAD_PASS(storage == SQLITE3_TEXT, "string text stores TEXT");
	MAD_PASS_EQUAL(stored, @"hello", "the text survives");

	sqlite3_close(database);
}

static void testIntegerNumberStoresAnInteger(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeInteger, @42, &storage);
	MAD_PASS(storage == SQLITE_INTEGER, "an integer stores INTEGER");
	MAD_PASS_EQUAL(stored, @42, "the number survives");

	sqlite3_close(database);
}

static void testDoubleNumberStoresAReal(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDouble, @1.5, &storage);
	MAD_PASS(storage == SQLITE_FLOAT, "a double stores REAL");
	MAD_PASS([stored isKindOfClass:[NSNumber class]], "the reader answers NSNumber");
	MAD_PASS(((NSNumber *)stored).doubleValue > 1.49 && ((NSNumber *)stored).doubleValue < 1.51, "the double survives");

	sqlite3_close(database);
}

static void testUnknownTypeStringifiesValues(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeUnknown, @42, &storage);
	MAD_PASS(storage == SQLITE3_TEXT, "an unknown type stores TEXT");
	MAD_PASS_EQUAL(stored, @"42", "the value is stringified");

	sqlite3_close(database);
}

static void testDateComponentsInAStringColumnStoreTheEpoch(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSCalendar *gregorian = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
	NSDateComponents *components = [[NSDateComponents alloc] init];
	components.calendar = gregorian;
	components.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	components.year = 2020; components.month = 1; components.day = 2;
	components.hour = 3; components.minute = 4; components.second = 5;
	NSDate *expected = [gregorian dateFromComponents:components];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDate, components, &storage);
	MAD_PASS(storage == SQLITE_FLOAT, "date components store REAL");
	MAD_PASS(((NSNumber *)stored).doubleValue > expected.timeIntervalSince1970 - 0.001 &&
			 ((NSNumber *)stored).doubleValue < expected.timeIntervalSince1970 + 0.001,
			 "the epoch is the components' date");

	sqlite3_close(database);
}

static void testNumberInABlobColumnStoresNull(void) {
	// Never silently another class: a number cannot be blob bytes, so the cell
	// is NULL -- silently before the contract, logged once under it.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeBlob, @1, &storage);
	MAD_PASS(storage == SQLITE_NULL, "a number in a blob column stores NULL");
	MAD_PASS(stored == [NSNull null], "the reader answers NSNull");

	sqlite3_close(database);
}

static void testTextInAnIntegerColumnParsesTheNumber(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeInteger, @"42", &storage);
	MAD_PASS(storage == SQLITE_INTEGER, "a numeric string stores INTEGER");
	MAD_PASS_EQUAL(stored, @42, "the string is parsed");

	sqlite3_close(database);
}

static void testTextInADoubleColumnCoercesTheNumber(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDouble, @"1.5", &storage);
	MAD_PASS(storage == SQLITE_FLOAT, "a numeric string stores REAL");
	MAD_PASS(((NSNumber *)stored).doubleValue > 1.49 && ((NSNumber *)stored).doubleValue < 1.51, "the string is coerced");

	sqlite3_close(database);
}

#pragma mark - Contract (the pairs the contract changes)

static void testDateInAStringColumnStoresNullWithoutRaising(void) {
	// The old bind stored nothing and the cell came back NULL.  A plain string
	// column is not a date-family type -- only Date/DateTime/TimeStamp/Time get
	// the epoch form -- so an NSDate cannot be represented here: NULL with a
	// one-time log, never a crash and never another class.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeString, date, &storage);
	MAD_PASS(storage == SQLITE_NULL, "a date in a plain string column stores NULL");
	MAD_PASS(stored == [NSNull null], "the reader answers NSNull");

	sqlite3_close(database);
}

static void testDateInADateTimeColumnStoresTheEpoch(void) {
	// docs/project/registers/BUGS.md: NSDate is not NSString, so the old bind stored nothing and the
	// cell came back NULL.  The date family's canonical class is the epoch
	// number, which is what the display path reads.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDateTime, date, &storage);
	MAD_PASS(storage == SQLITE_FLOAT, "a date stores REAL");
	MAD_PASS(((NSNumber *)stored).doubleValue > 1234567890.49 && ((NSNumber *)stored).doubleValue < 1234567890.51,
			 "the epoch is the date's");

	sqlite3_close(database);
}

static void testTextInABlobColumnStoresUtf8Data(void) {
	// docs/project/registers/BUGS.md: the old bind stored the string as TEXT -- a different storage
	// class than the column's.  The canonical blob class is NSData.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeBlob, @"abc", &storage);
	MAD_PASS(storage == SQLITE_BLOB, "text in a blob column stores BLOB");
	MAD_PASS([stored isKindOfClass:[NSData class]], "the reader answers NSData");
	MAD_PASS_EQUAL(stored, [@"abc" dataUsingEncoding:NSUTF8StringEncoding], "the UTF-8 bytes survive");

	sqlite3_close(database);
}

static void testNumberInAStringColumnStoresItsText(void) {
	// docs/project/registers/BUGS.md: the old bind stored nothing and the cell came back NULL.  The
	// canonical string class is NSString, and a number has a string form.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeString, @42, &storage);
	MAD_PASS(storage == SQLITE3_TEXT, "a number in a string column stores TEXT");
	MAD_PASS_EQUAL(stored, @"42", "the number's text survives");

	sqlite3_close(database);
}

static void testTextInADateColumnParsesTheEpoch(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDate, @"1234567890", &storage);
	MAD_PASS(storage == SQLITE_FLOAT, "an epoch string stores REAL");
	MAD_PASS(((NSNumber *)stored).doubleValue > 1234567889.0 && ((NSNumber *)stored).doubleValue < 1234567891.0,
			 "the string is parsed as the epoch");

	sqlite3_close(database);
}

static void testDataInAnIntegerColumnStoresNullWithoutRaising(void) {
	// The old bind sent -longLongValue to the NSData and raised; a value the
	// column cannot represent must be NULL with a log, never a crash.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeInteger, data, &storage);
	MAD_PASS(storage == SQLITE_NULL, "data in an integer column stores NULL");
	MAD_PASS(stored == [NSNull null], "the reader answers NSNull");

	sqlite3_close(database);
}

static void testDateInADoubleColumnStoresNullWithoutRaising(void) {
	// The old bind sent -doubleValue to the NSDate and raised.
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDouble, date, &storage);
	MAD_PASS(storage == SQLITE_NULL, "a date in a double column stores NULL");
	MAD_PASS(stored == [NSNull null], "the reader answers NSNull");

	sqlite3_close(database);
}

static void testDecimalStoresCanonicalTextAndReadsBackAsNSDecimalNumber(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:@"1158.38"];
	int storage = 0;
	id raw = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDecimal, value, &storage);
	MAD_PASS(storage == SQLITE3_TEXT, "a decimal stores canonical TEXT");
	MAD_PASS_EQUAL(raw, @"1158.38", "the untyped reader sees the canonical text");

	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:value];
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL) == SQLITE_OK,
			 "the decimal insert prepares");
	[sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
	sqlite3_step(statement);
	sqlite3_finalize(statement);

	MAD_PASS(sqlite3_prepare_v2(database, "SELECT c FROM t;", -1, &statement, NULL) == SQLITE_OK,
			 "the decimal select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the decimal select has a row");
	id typed = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeDecimal];
	MAD_PASS([typed isKindOfClass:[NSDecimalNumber class]], "the typed reader returns NSDecimalNumber");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)typed stringValue]), @"1158.38", "the decimal digits survive");
	sqlite3_finalize(statement);
	sqlite3_exec(database, "DELETE FROM t;", NULL, NULL, NULL);

	MAD_PASS(sqlite3_exec(database, "INSERT INTO t (c) VALUES (1.25);", NULL, NULL, NULL) == SQLITE_OK,
			 "the legacy REAL insert succeeds");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT c FROM t;", -1, &statement, NULL) == SQLITE_OK,
			 "the legacy REAL select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the legacy REAL select has a row");
	id legacy = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeDecimal];
	MAD_PASS([legacy isKindOfClass:[NSNumber class]], "a legacy REAL reads as NSNumber");
	MAD_PASS(![legacy isKindOfClass:[NSDecimalNumber class]], "a legacy REAL is not fabricated as an NSDecimalNumber");
	MAD_PASS([(NSNumber *)legacy doubleValue] == 1.25, "the legacy REAL value survives");
	sqlite3_finalize(statement);
	sqlite3_exec(database, "DELETE FROM t;", NULL, NULL, NULL);

	id nan = MADBindStoredValue(database, sqliteDatabase, MADDataTypeDecimal,
								[NSDecimalNumber decimalNumberWithString:@"NaN"], &storage);
	MAD_PASS(storage == SQLITE3_TEXT, "a non-finite decimal is preserved as TEXT");
	MAD_PASS_EQUAL(nan, @"NaN", "the raw reader sees NaN text for downstream rejection");

	sqlite3_close(database);
}

static void testBitStoresAnInteger(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeBit, @1, &storage);
	MAD_PASS(storage == SQLITE_INTEGER, "a bit stores INTEGER");
	MAD_PASS_EQUAL(stored, @1, "the bit survives");

	sqlite3_close(database);
}

static void testSetYearAndGeometryStoreText(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSArray<NSNumber *> *types = @[@(MADDataTypeSet), @(MADDataTypeYear), @(MADDataTypeGeometry)];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		int storage = 0;
		id stored = MADBindStoredValue(database, sqliteDatabase, type, @"x", &storage);
		MAD_PASS(storage == SQLITE3_TEXT, "set/year/geometry store TEXT");
		MAD_PASS_EQUAL(stored, @"x", "the text survives");
	}

	sqlite3_close(database);
}

static void testImageStoresABlob(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeImage, data, &storage);
	MAD_PASS(storage == SQLITE_BLOB, "an image stores BLOB");
	MAD_PASS([stored isKindOfClass:[NSData class]], "the reader answers NSData");
	MAD_PASS_EQUAL(stored, data, "the bytes survive");

	sqlite3_close(database);
}

static void testHandBuiltBindingOutsideTheContractFailsClosed(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSString *secret = @"SECRET_MALFORMED_PAYLOAD";
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@1];
	MAD_PASS(binding.error == nil, "the initial binding is valid");
	[binding setValue:secret forKey:@"value"];
	NSError *validationError = [binding canonicalValidationError];
	MAD_PASS(validationError != nil && [validationError.domain isEqualToString:MADDatabaseDataBindingErrorDomain] &&
			 validationError.code == MADDatabaseDataBindingErrorMalformedValuePairing,
			 "a hand-built binding reports the malformed pairing error");
	MAD_PASS_EQUAL(validationError.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @1, "the column is reported");
	MAD_PASS([validationError.localizedFailureReason containsString:@"Column 1"], "the reason names the column");
	MAD_PASS([validationError.localizedFailureReason containsString:@"Integer"], "the reason names the declared type");
	MAD_PASS([validationError.localizedFailureReason containsString:@"NSString"], "the reason names the value class");
	MAD_PASS(![validationError.localizedFailureReason containsString:secret], "the reason does not echo the value");

	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL) == SQLITE_OK,
			 "the insert prepares");
	if (statement != NULL) {
		MAD_PASS(![sqliteDatabase bindStatement:(void **)&statement withBindings:binding],
				 "malformed binding is refused in every build configuration");
		sqlite3_finalize(statement);
	}
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM t;", -1, &statement, NULL) == SQLITE_OK,
			 "the count prepares");
	if (statement != NULL) {
		MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the count has a row");
		MAD_PASS(sqlite3_column_int64(statement, 0) == 0, "the refused binding stored no row");
		sqlite3_finalize(statement);
	}

	int storage = 0;
	MADDatabaseDataBinding *genuineNull = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]];
	MAD_PASS(genuineNull.error == nil && [genuineNull canonicalValidationError] == nil, "genuine SQL NULL is valid");
	id genuineStored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeInteger, [NSNull null], &storage);
	MAD_PASS(storage == SQLITE_NULL, "a genuine SQL NULL stores SQLite NULL");
	MAD_PASS_EQUAL(genuineStored, [NSNull null], "the genuine NULL reads back as NSNull");
	id emptyStored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeString, @"", &storage);
	MAD_PASS(storage == SQLITE3_TEXT && [emptyStored isEqualToString:@""], "empty text stays empty text");
	id zeroStored = MADBindStoredValue(database, sqliteDatabase, MADDataTypeInteger, @0, &storage);
	MAD_PASS(storage == SQLITE_INTEGER && [zeroStored isEqual:@0], "zero stays integer zero");
	sqlite3_close(database);
}

static void testCanonicalValidationRejectsMalformedMatrix(void) {
	NSArray<MADDatabaseDataBinding *> *valid = @[
		[[MADDatabaseDataBinding alloc] init],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@(-42)],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDouble fieldIndex:0 value:@1.5],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@""],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDate fieldIndex:0 value:@"2026-10-28"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"1158.38"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"NaN"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:[NSData data]],
	];
	for (MADDatabaseDataBinding *binding in valid) {
		MAD_PASS(binding.error == nil && [binding canonicalValidationError] == nil, "valid canonical binding passes validation");
	}

	NSString *secret = @"SECRET_PAIRING_VALUE";
	NSArray<NSDictionary *> *cases = @[
		@{ @"datatype": @(MADDataTypeInteger), @"value": secret },
		@{ @"datatype": @(MADDataTypeInteger), @"value": @3.5 },
		@{ @"datatype": @(MADDataTypeDouble), @"value": secret },
		@{ @"datatype": @(MADDataTypeString), @"value": [NSData data] },
		@{ @"datatype": @(MADDataTypeString), @"value": @(INFINITY) },
		@{ @"datatype": @(MADDataTypeBlob), @"value": @1 },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @"not-a-number" },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @"001.0" },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @1.5 },
		@{ @"datatype": @(MADDataTypeNull), @"value": @42 },
		@{ @"datatype": @(MADDataTypeBit), @"value": @1 },
		@{ @"datatype": @((MADDataType)999), @"value": @"x" },
	];
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];
	for (NSDictionary *testCase in cases) {
		MADDataType datatype = (MADDataType)[testCase[@"datatype"] intValue];
		MADDatabaseDataBinding *binding = MADMalformedBinding(datatype, testCase[@"value"], 4);
		NSError *error = [binding canonicalValidationError];
		MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseDataBindingErrorDomain] &&
				 error.code == MADDatabaseDataBindingErrorMalformedValuePairing,
				 "malformed pairing is rejected with the canonical error code");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @5, "column number is reported");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingDataTypeErrorKey], @(datatype), "declared datatype is reported");
		MAD_PASS(![error.localizedFailureReason containsString:secret], "the malformed value is not echoed");
		sqlite3_stmt *statement = NULL;
		if (sqlite3_prepare_v2(database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL) == SQLITE_OK) {
			MAD_PASS(![sqliteDatabase bindStatement:(void **)&statement withBindings:binding],
					 "the binder refuses every malformed pairing");
			sqlite3_finalize(statement);
		}
		MADDatabaseDataBinding *copy = [binding copy];
		NSError *copyError = [copy canonicalValidationError];
		MAD_PASS(copyError != nil && copyError.code == MADDatabaseDataBindingErrorMalformedValuePairing,
				 "a copied malformed binding stays rejected");
	}
	sqlite3_stmt *count = NULL;
	if (sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM t;", -1, &count, NULL) == SQLITE_OK) {
		MAD_PASS(sqlite3_step(count) == SQLITE_ROW && sqlite3_column_int64(count, 0) == 0,
				 "no malformed binding stored a row");
		sqlite3_finalize(count);
	}
	sqlite3_close(database);
}

static void testMalformedFirstMiddleAndLastParametersAndResetRetry(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE triples (a, b, c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];
	for (NSUInteger target = 0; target < 3; target++) {
		sqlite3_stmt *statement = NULL;
		MAD_PASS(sqlite3_prepare_v2(database, "INSERT INTO triples (a, b, c) VALUES (?, ?, ?);", -1, &statement, NULL) == SQLITE_OK,
				 "the triple insert prepares");
		NSString *secret = [NSString stringWithFormat:@"SECRET_PARAM_%lu", (unsigned long)target];
		for (NSUInteger index = 0; index < 3; index++) {
			MADDatabaseDataBinding *binding = index == target
				? MADMalformedBinding(MADDataTypeInteger, secret, index)
				: [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:index value:@(index + 10)];
			BOOL bound = [sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
			MAD_PASS(bound == (index != target), "only the malformed parameter is rejected");
		}
		sqlite3_finalize(statement);
	}
	sqlite3_stmt *count = NULL;
	if (sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM triples;", -1, &count, NULL) == SQLITE_OK) {
		MAD_PASS(sqlite3_step(count) == SQLITE_ROW && sqlite3_column_int64(count, 0) == 0,
				 "no partially bound insert executed");
		sqlite3_finalize(count);
	}
	// Reset/retry: a failed second parameter must not leak into the fresh values.
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT ?1 AS first, ?2 AS second;", -1, &statement, NULL) == SQLITE_OK,
			 "the select prepares");
	MADDatabaseDataBinding *first = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@11];
	MADDatabaseDataBinding *badSecond = MADMalformedBinding(MADDataTypeInteger, @"SECRET", 1);
	MAD_PASS([sqliteDatabase bindStatement:(void **)&statement withBindings:first], "first parameter binds");
	MAD_PASS(![sqliteDatabase bindStatement:(void **)&statement withBindings:badSecond], "malformed second parameter is refused");
	sqlite3_clear_bindings(statement);
	sqlite3_reset(statement);
	MADDatabaseDataBinding *freshFirst = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@21];
	MADDatabaseDataBinding *freshSecond = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@22];
	MAD_PASS([sqliteDatabase bindStatement:(void **)&statement withBindings:freshFirst], "fresh first parameter binds");
	MAD_PASS([sqliteDatabase bindStatement:(void **)&statement withBindings:freshSecond], "fresh second parameter binds");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int64(statement, 0) == 21 &&
			 sqlite3_column_int64(statement, 1) == 22,
			 "reset/retry executes with the fresh values only");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

static void testDecodedBindingArchiveValidatesCanonicalContract(void) {
	MADDatabaseDataBinding *valid = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@7];
#if __APPLE__
	NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:valid requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:archive error:NULL];
#else
	NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:valid requiringSecureCoding:NO error:NULL];
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:archive error:NULL];
#endif
	MAD_PASS(decoded != nil && [decoded canonicalValidationError] == nil, "a valid binding archive decodes and validates");
	MAD_PASS_EQUAL(decoded.value, @7, "the archived integer survives");

	NSString *secret = @"SECRET_ARCHIVE_PAYLOAD";
	NSArray<MADDatabaseDataBinding *> *malformed = @[
		MADMalformedBinding(MADDataTypeInteger, secret, 0),
		MADMalformedBinding(MADDataTypeInteger, @3.5, 0),
		MADMalformedBinding(MADDataTypeDecimal, @"not-a-number", 0),
		MADMalformedBinding(MADDataTypeNull, @42, 0),
		MADMalformedBinding((MADDataType)999, @"x", 0),
	];
	for (MADDatabaseDataBinding *bad in malformed) {
#if __APPLE__
		NSData *badArchive = [NSKeyedArchiver archivedDataWithRootObject:bad requiringSecureCoding:YES error:NULL];
		NSError *decodeError = nil;
		MADDatabaseDataBinding *badDecoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																			  fromData:badArchive
																				 error:&decodeError];
		MAD_PASS(badDecoded == nil, "a malformed archive is rejected");
		if (decodeError != nil) {
			MAD_PASS(![decodeError.localizedDescription containsString:secret], "decode error does not echo payload");
		}
#else
		NSData *badArchive = [NSKeyedArchiver archivedDataWithRootObject:bad requiringSecureCoding:NO error:NULL];
		MADDatabaseDataBinding *badDecoded = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:badArchive error:NULL];
		MAD_PASS(badDecoded == nil, "a malformed archive is rejected");
#endif
	}
}

static void testDecimalMalformedEmptyAndOutOfRangeFailExplicitly(void) {
	sqlite3 *database = NULL;
	sqlite3_open(":memory:", &database);
	sqlite3_exec(database, "CREATE TABLE t (c);", NULL, NULL, NULL);
	MADDatabaseSqlite3 *sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];

	NSArray<NSDictionary *> *cases = @[
		@{ @"value": @"", @"code": @(MADDatabaseDataBindingErrorEmptyDecimal) },
		@{ @"value": @"not-a-number", @"code": @(MADDatabaseDataBindingErrorInvalidDecimal) },
		@{ @"value": @"123456789012345678901234567890123456789",
		   @"code": @(MADDatabaseDataBindingErrorDecimalOutOfRange) },
		@{ @"value": [NSData data], @"code": @(MADDatabaseDataBindingErrorUnrepresentableDecimalValue) },
	];
	for (NSDictionary *testCase in cases) {
		NSError *initError = nil;
		MADDatabaseDataBinding *strict = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:0
																					 value:testCase[@"value"]
																					 error:&initError];
		MAD_PASS(strict == nil, "an invalid decimal creates no binding");
		MAD_PASS_EQUAL(initError.domain, MADDatabaseDataBindingErrorDomain, "invalid decimal uses the binding domain");
		MAD_PASS(initError.code == [testCase[@"code"] integerValue], "invalid decimal carries its category code");

		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:0
																					 value:testCase[@"value"]];
		MAD_PASS(binding != nil, "the legacy initializer still returns a binding");
		MAD_PASS(binding.value == nil, "an invalid Decimal never becomes NSNull");
		MAD_PASS(binding.error != nil, "the failed binding carries an error");

		sqlite3_stmt *statement = NULL;
		MAD_PASS(sqlite3_prepare_v2(database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL) == SQLITE_OK,
				 "the insert prepares");
		if (statement != NULL) {
			MAD_PASS(![sqliteDatabase bindStatement:(void **)&statement withBindings:binding],
					 "the binder refuses a failed binding instead of storing NULL");
			sqlite3_finalize(statement);
		}
		MAD_PASS(sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM t;", -1, &statement, NULL) == SQLITE_OK,
				 "the count prepares");
		if (statement != NULL) {
			MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the count has a row");
			MAD_PASS(sqlite3_column_int(statement, 0) == 0, "no NULL row was stored");
			sqlite3_finalize(statement);
		}
	}
	sqlite3_close(database);
}

MAD_TEST_MAIN("MADDatabaseSqlite3BindingTests",
	MAD_TEST(testNullValuesStoreNull),
	MAD_TEST(testBlobDataStoresABlob),
	MAD_TEST(testStringTextStoresText),
	MAD_TEST(testIntegerNumberStoresAnInteger),
	MAD_TEST(testDoubleNumberStoresAReal),
	MAD_TEST(testUnknownTypeStringifiesValues),
	MAD_TEST(testDateComponentsInAStringColumnStoreTheEpoch),
	MAD_TEST(testNumberInABlobColumnStoresNull),
	MAD_TEST(testTextInAnIntegerColumnParsesTheNumber),
	MAD_TEST(testTextInADoubleColumnCoercesTheNumber),
	MAD_TEST(testDateInAStringColumnStoresNullWithoutRaising),
	MAD_TEST(testDateInADateTimeColumnStoresTheEpoch),
	MAD_TEST(testTextInABlobColumnStoresUtf8Data),
	MAD_TEST(testNumberInAStringColumnStoresItsText),
	MAD_TEST(testTextInADateColumnParsesTheEpoch),
	MAD_TEST(testDataInAnIntegerColumnStoresNullWithoutRaising),
	MAD_TEST(testDecimalStoresCanonicalTextAndReadsBackAsNSDecimalNumber),
	MAD_TEST(testDateInADoubleColumnStoresNullWithoutRaising),
	MAD_TEST(testBitStoresAnInteger),
	MAD_TEST(testSetYearAndGeometryStoreText),
	MAD_TEST(testImageStoresABlob),
	MAD_TEST(testHandBuiltBindingOutsideTheContractFailsClosed),
	MAD_TEST(testCanonicalValidationRejectsMalformedMatrix),
	MAD_TEST(testMalformedFirstMiddleAndLastParametersAndResetRetry),
	MAD_TEST(testDecodedBindingArchiveValidatesCanonicalContract),
	MAD_TEST(testDecimalMalformedEmptyAndOutOfRangeFailExplicitly));
